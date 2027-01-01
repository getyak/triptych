import Foundation

public enum QuickScope: String, CaseIterable, Sendable {
    case today, week, favorites

    /// The caller applies [start, end) and must fail closed on a missing date boundary.
    public func interval(at date: Date, calendar: Calendar) -> DateInterval? {
        guard self != .favorites, let day = calendar.dateInterval(of: .day, for: date) else { return nil }
        guard self == .week else { return day }
        guard let start = calendar.date(byAdding: .day, value: -6, to: day.start) else { return nil }
        return DateInterval(start: start, end: day.end)
    }
}

public struct IntakeReport: Sendable {
    public let id: UUID
    public let count: Int
    public let skipped: Int
}

/// Zero-based positions into this attempt only. No Photos identifiers or temporary URLs.
public struct IntakeShortfall: Error {
    public let retained: [Int]
    public var needed: Int { Journey.size.lowerBound - retained.count }
}

extension ImportStore {
    /// Only item-scoped media failures may be skipped. The database sees one
    /// complete roll or nothing. A supplement must revalidate the retained items.
    func collect(count: Int, layout: PrintLayout = .triptych,
                 extending roll: ImportedRoll? = nil,
                 prepare: (@Sendable (UUID, [LivePair]) async throws -> Void)? = nil,
                 rollback: (@Sendable (UUID) async -> Void)? = nil,
                 progress: @MainActor @Sendable (Int) -> Void = { _ in },
                 stage: @Sendable (isolated ImportStore, Int, Int, URL) async throws -> IntakeFrame
    ) async throws -> IntakeReport {
        guard count > 0, count <= Journey.size.upperBound - (roll?.pairs.count ?? 0) else { throw IntakeError.count(count) }
        try Task.checkCancellation()
        let folder = try begin()
        var preparedID: UUID?
        do {
            var frames = try roll.map { try seed($0, into: folder) } ?? []
            var duplicates = 0
            var retained: [Int] = []
            var seen = Set(frames.map(\.identifier))
            for source in 0..<count {
                try Task.checkCancellation()
                let slot = frames.count
                do {
                    let frame = try await stage(self, source, slot, folder)
                    try Task.checkCancellation()
                    if seen.insert(frame.identifier).inserted {
                        frames.append(frame)
                        retained.append(source)
                    } else { duplicates += 1 }
                } catch let issue as IntakeError {
                    switch issue {
                    case .stillOnly, .incomplete, .unavailable, .shortVideo, .unreadableVideo: break
                    default: throw issue
                    }
                }
                try Task.checkCancellation()
                if frames.count == slot {
                    // Reuse only a clean slot, even across HEIC/JPEG changes.
                    for ext in ["jpg", "heic", "mov"] {
                        do { try FileManager.default.removeItem(at: folder.appending(path: "\(slot).\(ext)")) }
                        catch CocoaError.fileNoSuchFile { }
                        catch { throw IntakeError.storage }
                    }
                }
                await progress(source + 1)
            }
            try Task.checkCancellation()
            guard Journey.size.contains(frames.count) else { throw IntakeShortfall(retained: retained) }
            if roll != nil && retained.isEmpty {
                throw duplicates == count ? IntakeError.duplicate : IntakeError.noUsableLive
            }
            if let prepare {
                guard let id = UUID(uuidString: folder.lastPathComponent) else { throw IntakeError.storage }
                preparedID = id
                try await prepare(id, staged(frames, in: folder))
            }
            let id = try commit(folder, frames: frames, layout: layout)
            return IntakeReport(id: id, count: frames.count, skipped: count - retained.count)
        } catch {
            if let preparedID { await rollback?(preparedID) }
            try? abandon(folder)
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }
}
