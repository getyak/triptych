import Foundation

/// Ephemeral, one-based slot in a normalized batch. Never a Photos identifier.
public struct ShotID: Hashable, Sendable {
    public let index: Int
    public init?(_ index: Int) {
        guard (1...30).contains(index) else { return nil }
        self.index = index
    }
}

public enum EntryPoint: String, Codable, Sendable {
    case share, today, shortcut
}

public enum ImportFailure: Error, Equatable {
    case count(Int), duplicate, missingPair, unavailable, interrupted
}

public struct Journey: Sendable {
    public static let size = 3...30
    public let id: UUID
    public let source: EntryPoint
    public let shots: [ShotID]

    public init(id: UUID = UUID(), source: EntryPoint, shots: [ShotID]) throws {
        guard Self.size.contains(shots.count) else { throw ImportFailure.count(shots.count) }
        guard Set(shots).count == shots.count else { throw ImportFailure.duplicate }
        self.id = id
        self.source = source
        self.shots = shots
    }
}

public enum PrintLayout: String, CaseIterable, Codable, Sendable {
    case triptych, hero, best, contact

    public var slots: ClosedRange<Int> {
        switch self {
        case .triptych, .hero: 3...3
        case .best: 1...1
        case .contact: 3...6
        }
    }
}

public enum Mood: String, CaseIterable, Codable, Sendable {
    case automatic, clear, analog, night, monochrome
}

/// The process is fixed when a roll is first developed, including across app upgrades.
public enum FilmProcess: Int, Codable, Sendable {
    case original = 1
    case refined = 2
}

public enum Motion: String, CaseIterable, Codable, Sendable {
    case aligned, cascade, cinemagraph
}

/// A lease on two local files. The producer keeps both alive until release.
public struct LivePair: Sendable {
    public let still: URL
    public let movie: URL
    public let identifier: String

    public init(still: URL, movie: URL, identifier: String) throws {
        guard still.isFileURL, movie.isFileURL, still.standardizedFileURL != movie.standardizedFileURL,
              !identifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw ImportFailure.missingPair }
        self.still = still
        self.movie = movie
        self.identifier = identifier
    }
}

public protocol ResourceLoading: Actor {
    func acquire(_ shot: ShotID, in journey: UUID) async throws -> LivePair
    func release(_ shot: ShotID, in journey: UUID) async
}

public protocol JourneyInbox: Actor {
    func enqueue(_ journey: Journey) async throws
    func claimNext(worker: UUID) async throws -> Journey?
    func finish(_ journey: UUID, worker: UUID) async throws
}

public protocol LibraryWriting: Actor {
    /// Verify both metadata tracks before starting one PhotoKit transaction.
    func save(_ pair: LivePair) async throws -> String
}
