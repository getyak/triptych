import Foundation

/// Capabilities only. Even a fully supported share still needs pair validation.
enum IntakeRepresentation {
    case live, image, unsupported

    static func shareIssue(in items: some Collection<IntakeRepresentation>) -> IntakeError? {
        let count = items.count
        guard Journey.size.contains(count) else { return .count(count) }
        var live = 0, images = 0
        for item in items {
            switch item {
            case .live: live += 1
            case .image: images += 1
            case .unsupported: break
            }
        }
        if live == count { return nil }
        if images == count { return .sharedStills(count) }
        return .sharedMissingMotion(affected: count - live, total: count)
    }
}

/// Ordered inputs for a single picker or share handoff. An omission proposal
/// never owns media files or leases and has no effect until explicitly applied.
public struct IntakeSelection<Item> {
    private var id = UUID()
    private var entries: [(original: Int, item: Item)]

    public init(_ items: [Item]) {
        entries = items.enumerated().map { ($0.offset + 1, $0.element) }
    }

    public var count: Int { entries.count }
    public var items: [Item] { entries.map(\.item) }

    public struct VideoProblem: Equatable, Sendable {
        public let position: Int
        public let originalPosition: Int
        fileprivate let selectionID: UUID
        fileprivate let count: Int
        fileprivate let cause: IntakeError

        public var canSkip: Bool { Journey.size.contains(count - 1) }
    }

    public func problem(for issue: IntakeError) -> VideoProblem? {
        let position: Int
        switch issue {
        case .shortVideo(let number), .unreadableVideo(let number): position = number
        default: return nil
        }
        guard Journey.size.contains(count), position > 0, position <= count else { return nil }
        return VideoProblem(position: position, originalPosition: entries[position - 1].original,
                            selectionID: id, count: count, cause: issue)
    }

    /// An old tap must not remove the photo that moved into the previous slot,
    /// even if a fresh picker selection has exactly the same number of images.
    public func skipping(_ approved: VideoProblem) -> Self? {
        guard approved.canSkip, problem(for: approved.cause) == approved else { return nil }
        var remaining = self
        remaining.id = UUID()
        remaining.entries.remove(at: approved.position - 1)
        return remaining
    }
}
