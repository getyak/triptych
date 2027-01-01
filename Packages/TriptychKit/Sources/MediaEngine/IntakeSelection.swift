import Foundation

/// Capability preflight only. If any possible Live is present, validate it
/// even when the original share alone cannot fill three slots.
enum IntakeRepresentation {
    case live, image, unsupported

    static func shareIssue(in items: some Collection<IntakeRepresentation>) -> IntakeError? {
        let count = items.count
        guard (1...Journey.size.upperBound).contains(count) else { return .count(count) }
        var images = 0
        for item in items {
            switch item {
            case .live: return nil
            case .image: images += 1
            case .unsupported: break
            }
        }
        if images == count { return .sharedStills(count) }
        return .sharedMissingMotion(affected: count, total: count)
    }
}

/// Only offered after the same attempt has finished. A supplementary picker
/// appends to the successful inputs, without asking Photos for asset IDs.
public struct IntakeSupplement<Item> {
    private let kept: [Item]
    public var capacity: Int { Journey.size.upperBound - kept.count }
    public var count: Int { kept.count }

    public init?(_ items: [Item], shortage: IntakeShortfall) {
        guard !shortage.retained.isEmpty, shortage.needed > 0,
              shortage.retained.allSatisfy(items.indices.contains) else { return nil }
        kept = shortage.retained.map { items[$0] }
    }

    public func adding(_ items: [Item]) -> [Item]? {
        guard (1...capacity).contains(items.count) else { return nil }
        return kept + items
    }
}
