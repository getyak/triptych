import AgentHarness
import Foundation
import MediaEngine

/// Local draft preferences and disposable render folders are kept separate.
actor ProofFiles {
    private let fm = FileManager.default

    private var directory: URL {
        URL.applicationSupportDirectory.appending(path: "Prints", directoryHint: .isDirectory)
    }

    private func root() throws -> URL {
        var root = directory
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return root
    }

    func begin() throws {
        let directory = try root()
        for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where file.pathExtension == "proof" {
            try fm.removeItem(at: file)
        }
        let temporary = FileManager.default.temporaryDirectory
        if let leftovers = try? fm.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil) {
            for item in leftovers where item.lastPathComponent.hasPrefix("TriptychAuto-") {
                try? fm.removeItem(at: item)
            }
        }
    }

    private var preference: URL { directory.appending(path: "mood.json") }

    private var autoState: URL { directory.appending(path: "auto.json") }

    /// Settings and the frozen suggestion live beside local preferences, not in
    /// Photos or the draft queue. Callers prune stale records against the date.
    func loadAuto() -> AutoPrintState {
        guard let data = try? Data(contentsOf: autoState), data.count <= 1_048_576,
              let state = try? JSONDecoder().decode(AutoPrintState.self, from: data)
        else { return AutoPrintState() }
        return state
    }

    func setAuto(_ state: AutoPrintState) throws {
        _ = try root()
        try JSONEncoder().encode(state).write(to: autoState, options: [.atomic, .completeFileProtection])
    }

    func loadPreference() -> MoodPreference? {
        guard let data = try? Data(contentsOf: preference) else { return nil }
        return try? JSONDecoder().decode(MoodPreference.self, from: data)
    }

    func setPreference(_ value: MoodPreference?) throws {
        if let value {
            _ = try root()
            try JSONEncoder().encode(value).write(to: preference, options: [.atomic, .completeFileProtection])
        } else {
            do { try fm.removeItem(at: preference) }
            catch CocoaError.fileNoSuchFile {}
        }
    }

    func folder() throws -> URL {
        let url = try root().appending(path: UUID().uuidString + ".proof", directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: false,
                               attributes: [.protectionKey: FileProtectionType.complete])
        return url
    }

    func discard(_ pair: LivePair, in folder: URL) {
        guard folder.pathExtension == "proof", folder.deletingLastPathComponent().path == directory.path else { return }
        for url in [pair.still, pair.movie] where url.deletingLastPathComponent().path == folder.path {
            try? fm.removeItem(at: url)
        }
    }

    func retire(_ folder: URL?) {
        if let folder, folder.pathExtension == "proof" { try? fm.removeItem(at: folder) }
    }

    /// Read only a visible row's existing edit record. Never claim the roll,
    /// create a directory, open media or infer that a version was saved.
    func summary(_ id: UUID) -> PrintSession.Summary? {
        let file = directory.appending(path: id.uuidString + ".json")
        guard !Task.isCancelled,
              let attributes = try? fm.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber, size.uint64Value <= 1024 * 1024,
              let data = try? Data(contentsOf: file), !Task.isCancelled,
              let draft = try? Draft.restore(data) else { return nil }
        return draft.session.summary
    }

    func restore(_ id: UUID, durations: [Double]) throws -> Draft? {
        let file = try root().appending(path: id.uuidString + ".json")
        guard fm.fileExists(atPath: file.path) else { return nil }
        let draft = try Draft.restore(Data(contentsOf: file))
        guard draft.session.isValid(durations: durations) else { throw PhotoIssue.invalid }
        return draft
    }

    func record(_ draft: Draft, id: UUID) throws {
        let file = try root().appending(path: id.uuidString + ".json")
        try JSONEncoder().encode(draft).write(to: file, options: [.atomic, .completeFileProtection])
    }

    func forget(_ id: UUID) {
        try? fm.removeItem(at: root().appending(path: id.uuidString + ".json"))
    }
}
