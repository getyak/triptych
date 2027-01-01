import Foundation

public struct ImportedRoll: Sendable {
    public let id: UUID
    public let pairs: [LivePair]
    public let initialLayout: PrintLayout
    fileprivate let token: UUID
}

struct IntakeFrame: Codable, Sendable {
    enum StillType: String, Codable, Sendable { case heic, jpg }
    let identifier: String
    let stillType: StillType
}

private struct Manifest: Codable {
    let version: Int
    let frames: [IntakeFrame]
    let sizes: [UInt64]
    let initialLayout: PrintLayout?
}

/// SQLite is the only publication boundary. Staging folders never move, so a crash
/// leaves either a private, expiring draft or one complete, recoverable roll.
public actor ImportStore {
    private static let launch = UUID()
    private let process: UUID
    private let overrideRoot: URL?

    public init() {
        process = Self.launch
        overrideRoot = nil
    }

    init(root: URL, process: UUID = ImportStore.launch) {
        overrideRoot = root
        self.process = process
    }

    private func directory() throws -> URL {
        var root: URL
        if let overrideRoot {
            root = overrideRoot
        } else {
            guard var prefix = Bundle.main.bundleIdentifier else { throw IntakeError.storage }
            if Bundle.main.bundleURL.pathExtension == "appex", prefix.hasSuffix(".share") {
                prefix.removeLast(".share".count)
            }
            guard let group = FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: "group.\(prefix)"
            ) else { throw IntakeError.storage }
            root = group.appending(path: "Library/Application Support/Darkroom", directoryHint: .isDirectory)
        }
        try Self.protect(root)
        return root
    }

    private static func protect(_ folder: URL) throws {
        do {
            var url = folder
            let fm = FileManager.default
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
            guard try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw IntakeError.storage }
            #if os(iOS)
            try fm.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
            #endif
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
        } catch { throw IntakeError.storage }
    }

    private static func verify(_ frames: [IntakeFrame], in folder: URL) throws -> ([LivePair], [UInt64]) {
        guard Journey.size.contains(frames.count) else { throw IntakeError.count(frames.count) }
        guard Set(frames.map(\.identifier)).count == frames.count else { throw IntakeError.duplicate }
        var sizes: [UInt64] = []
        do {
            let fm = FileManager.default
            guard try fm.attributesOfItem(atPath: folder.path)[.type] as? FileAttributeType == .typeDirectory
            else { throw IntakeError.incomplete }
            let pairs = try frames.enumerated().map { i, frame in
                let still = folder.appending(path: "\(i).\(frame.stillType.rawValue)")
                let movie = folder.appending(path: "\(i).mov")
                for url in [still, movie] {
                    let attrs = try fm.attributesOfItem(atPath: url.path)
                    guard attrs[.type] as? FileAttributeType == .typeRegular,
                          let bytes = attrs[.size] as? NSNumber, bytes.uint64Value > 0
                    else { throw IntakeError.incomplete }
                    sizes.append(bytes.uint64Value)
                }
                return try LivePair(still: still, movie: movie, identifier: frame.identifier)
            }
            return (pairs, sizes)
        } catch { throw IntakeError.incomplete }
    }

    /// Copy verified files into a new staging lease. The previous roll remains
    /// independently reopenable even after a failed import or forced quit.
    func seed(_ active: ImportedRoll, into folder: URL) throws -> [IntakeFrame] {
        let root = try directory()
        let db = try ImportLedger(directory: root)
        guard let row = try db.run("""
            SELECT id, manifest FROM rolls WHERE id=? AND state='claimed' AND owner=? AND token=?
            """, [active.id.uuidString, process.uuidString, active.token.uuidString]).first
        else { throw IntakeError.lostLease }
        let checked = try Self.checkedRoll(row, token: active.token, root: root)
        for pair in checked.pairs {
            for file in [pair.still, pair.movie] {
                try Task.checkCancellation()
                do { try FileManager.default.copyItem(at: file, to: folder.appending(path: file.lastPathComponent)) }
                catch { throw IntakeError.storage }
            }
        }
        return try JSONDecoder().decode(Manifest.self, from: Data(row[1].utf8)).frames
    }

    func staged(_ frames: [IntakeFrame], in folder: URL) throws -> [LivePair] {
        try Self.verify(frames, in: folder).0
    }

    func begin() throws -> URL {
        let root = try directory()
        let db = try ImportLedger(directory: root)
        try clean(root, db)
        let id = UUID().uuidString
        let folder = root.appending(path: id, directoryHint: .isDirectory)
        try db.change("INSERT INTO rolls(id) VALUES (?)", [id])
        try Self.protect(folder)
        return folder
    }

    @discardableResult
    func commit(_ folder: URL, frames: [IntakeFrame], layout: PrintLayout = .triptych) throws -> UUID {
        guard let id = UUID(uuidString: folder.lastPathComponent), id.uuidString == folder.lastPathComponent
        else { throw IntakeError.storage }
        let (_, sizes) = try Self.verify(frames, in: folder)
        let data = try JSONEncoder().encode(Manifest(version: 1, frames: frames, sizes: sizes, initialLayout: layout))
        let db = try ImportLedger(directory: directory())
        try Task.checkCancellation()
        try db.change("""
            UPDATE rolls SET manifest=?, state='queued' WHERE id=? AND state='staging'
            """, [String(decoding: data, as: UTF8.self), id.uuidString])
        return id
    }

    func abandon(_ folder: URL) throws {
        let root = try directory()
        let db = try ImportLedger(directory: root)
        try db.change("UPDATE rolls SET state='discard' WHERE id=? AND state='staging'",
                      [folder.lastPathComponent])
        try clean(root, db)
    }

    /// Only the containing app consumes rolls. iOS runs one such process even
    /// with several scenes. A new launch may reclaim a previous process's lease.
    private static let available = "(state='queued' OR (state IN ('claimed','incomplete') AND owner<>?))"

    /// A snapshot, ordered by insertion. Claiming rechecks eligibility atomically.
    @available(iOSApplicationExtension, unavailable)
    public func pending() throws -> [UUID] {
        try Task.checkCancellation()
        let db = try ImportLedger(directory: directory())
        return try db.run("SELECT id FROM rolls WHERE \(Self.available) ORDER BY rowid", [process.uuidString])
            .compactMap { row in
                guard let id = UUID(uuidString: row[0]), id.uuidString == row[0] else { return nil }
                return id
            }
    }

    /// Resume the previous editor before picking up older saved drafts.
    /// With no interrupted claim, retain the normal FIFO intake order.
    @available(iOSApplicationExtension, unavailable)
    public func claim() throws -> ImportedRoll? {
        try claim(matching: nil)
    }

    /// Never fall back to a different draft if this selection is no longer available.
    @available(iOSApplicationExtension, unavailable)
    public func claim(id: UUID) throws -> ImportedRoll? {
        try claim(matching: id)
    }

    private func claim(matching target: UUID?) throws -> ImportedRoll? {
        let root = try directory()
        let db = try ImportLedger(directory: root)
        try clean(root, db)
        let token = UUID()
        var parameters = [process.uuidString]
        if let target { parameters.append(target.uuidString) }
        try Task.checkCancellation()
        guard let row = try db.run("""
            SELECT id, COALESCE(manifest,'') FROM rolls
            WHERE \(Self.available) \(target == nil ? "" : "AND id=?")
            ORDER BY (state='claimed') DESC, (state='incomplete'), rowid LIMIT 1
            """, parameters).first else { return nil }

        // Check the snapshot before writing. A force quit or storage error must
        // leave the previous restoration order intact. A verified missing file
        // stays on disk and can be retried next launch, behind intact drafts.
        let result = Result { try Self.checkedRoll(row, token: token, root: root) }
        let state: String
        switch result {
        case .success: state = "claimed"
        case .failure(let error as IntakeError) where error == .incomplete: state = "incomplete"
        case .failure(let error): throw error
        }
        try Task.checkCancellation()
        // Another scene may have acquired or discarded it during validation.
        // Only a successful conditional update grants access to the files.
        let changed = try db.run("""
            UPDATE rolls SET state=?, owner=?, token=?
            WHERE id=? AND COALESCE(manifest,'')=? AND \(Self.available)
            RETURNING id
            """, [state, process.uuidString, token.uuidString, row[0], row[1], process.uuidString])
        guard !changed.isEmpty else { return nil }
        return try result.get()
    }

    private static func checkedRoll(_ row: [String], token: UUID, root: URL) throws -> ImportedRoll {
        // Never silently replace, partially consume or erase a committed batch.
        guard let id = UUID(uuidString: row[0]), id.uuidString == row[0],
              let manifest = try? JSONDecoder().decode(Manifest.self, from: Data(row[1].utf8)),
              manifest.version == 1 else { throw IntakeError.incomplete }
        let (pairs, sizes) = try Self.verify(manifest.frames, in: root.appending(path: id.uuidString))
        guard sizes == manifest.sizes else { throw IntakeError.incomplete }
        return ImportedRoll(id: id, pairs: pairs, initialLayout: manifest.initialLayout ?? .triptych, token: token)
    }

    /// Keep the open draft until both the target and our current lease are
    /// verified. A concurrent share can never become the user's selection.
    @available(iOSApplicationExtension, unavailable)
    public func switchRoll(from active: ImportedRoll, to target: UUID) throws -> ImportedRoll {
        try Task.checkCancellation()
        guard active.id != target else { throw IntakeError.lostLease }
        let root = try directory()
        let db = try ImportLedger(directory: root)
        let owner = process.uuidString
        guard let row = try db.run("SELECT id, manifest FROM rolls WHERE id=? AND \(Self.available)",
                                   [target.uuidString, owner]).first else { throw IntakeError.lostLease }

        // File checks run before taking the SQLite writer lock. Match the same
        // immutable manifest again when publishing both changes together.
        let replacement = try Self.checkedRoll(row, token: UUID(), root: root)
        try Task.checkCancellation()
        try db.run("BEGIN IMMEDIATE")
        do {
            try db.change("""
                UPDATE rolls SET state='claimed', owner=?, token=?
                WHERE id=? AND manifest=? AND \(Self.available)
                """, [owner, replacement.token.uuidString, target.uuidString, row[1], owner])
            try db.change("""
                UPDATE rolls SET state='queued', owner=NULL, token=NULL
                WHERE id=? AND state='claimed' AND owner=? AND token=?
                """, [active.id.uuidString, owner, active.token.uuidString])
            try Task.checkCancellation()
            try db.run("COMMIT")
            return replacement
        } catch {
            _ = try? db.run("ROLLBACK")
            throw error
        }
    }

    @available(iOSApplicationExtension, unavailable)
    public func release(_ roll: ImportedRoll, discard: Bool) throws {
        let root = try directory()
        let db = try ImportLedger(directory: root)
        try db.change("""
            UPDATE rolls SET state=?, owner=NULL, token=NULL
            WHERE id=? AND state='claimed' AND owner=? AND token=?
            """, [discard ? "discard" : "queued", roll.id.uuidString, process.uuidString, roll.token.uuidString])
        if discard { try clean(root, db) }
    }

    private func clean(_ root: URL, _ db: ImportLedger) throws {
        // An abandoned writer cannot resurrect its row after this transition.
        try db.run("UPDATE rolls SET state='discard' WHERE state='staging' AND created < unixepoch()-86400")
        for row in try db.run("SELECT id FROM rolls WHERE state='discard'") {
            guard let id = UUID(uuidString: row[0]) else { continue }
            let folder = root.appending(path: id.uuidString)
            do { try FileManager.default.removeItem(at: folder) }
            catch CocoaError.fileNoSuchFile { }
            catch { continue } // Keep the tombstone for the next launch/unlock.
            try db.run("DELETE FROM rolls WHERE id=? AND state='discard'", row)
        }
    }
}
