import CoreGraphics
import Foundation
import MediaEngine

/// Indices into one newest-first, permission-filtered fetch. Nothing from this
/// pass is persisted. A preview never stands in for the paired resource checks.
public struct QuickSelection: Sendable {
    public struct Preview: Sendable {
        let fingerprint: UInt64
        let brightness: Int
        let warmth: Int
        let quality: Int

        func resembles(_ other: Self) -> Bool {
            (fingerprint ^ other.fingerprint).nonzeroBitCount <= 8
                && abs(brightness - other.brightness) <= 24 && abs(warmth - other.warmth) <= 18
        }
    }

    // Include the newest and oldest tails, even for a very large favorites
    // collection. Never materialize the entire PhotoKit fetch to find dates.
    public static func metadataIndices(count: Int) -> [Int] {
        guard count > 480 else { return Array(0..<max(count, 0)) }
        let middle = count - 48
        let even = (0..<432).map { i in
            32 + i * (middle / 432) + (i * (middle % 432)) / 432
        }
        return Array(0..<32) + even + Array((count - 16)..<count)
    }

    private struct Position: Hashable, Sendable {
        let event: Int
        let bucket: Int
    }
    private let position: [Int: Position]
    private let ordered: [Int]
    public let probes: [Int]

    public init(dates: [Int: Date], economy: Bool = false) {
        let ordered = dates.filter { $0.value.timeIntervalSinceReferenceDate.isFinite }.sorted { a, b in
            a.value == b.value ? a.key < b.key : a.value > b.value
        }
        self.ordered = ordered.map(\.key)
        var events = [[(Int, Date)]]()
        var previous: Date?
        for (index, date) in ordered {
            if previous.map({ $0.timeIntervalSince(date) > 90 * 60 }) ?? true { events.append([]) }
            events[events.count - 1].append((index, date))
            previous = date
        }

        var positions = [Int: Position]()
        var priority: [(index: Int, round: Int, event: Int)] = []
        for (event, entries) in events.enumerated() {
            guard let latest = entries.first?.1, let earliest = entries.last?.1 else { continue }
            let span = latest.timeIntervalSince(earliest)
            var buckets = Array(repeating: [Int](), count: 10)
            for (index, date) in entries {
                let elapsed = latest.timeIntervalSince(date)
                let bucket = span > 0 && span.isFinite ? min(9, Int(10 * (elapsed / span))) : 0
                positions[index] = Position(event: event, bucket: bucket)
                buckets[bucket].append(index)
            }
            // Visit both ends, then the interior. Interleave events so a
            // long burst cannot exhaust the thumbnail budget in the first pass.
            var round = 0
            let occupied = [0, 9, 5, 2, 7, 1, 8, 4, 6, 3].map { buckets[$0] }.filter { !$0.isEmpty }
            for depth in 0..<(occupied.map(\.count).max() ?? 0) {
                for bucket in occupied where depth < bucket.count {
                    let offset = depth.isMultiple(of: 2) ? depth / 2 : bucket.count - 1 - depth / 2
                    priority.append((bucket[offset], round, event))
                    round += 1
                }
            }
        }
        self.position = positions
        probes = priority.sorted { a, b in
            a.round == b.round ? a.event < b.event : a.round < b.round
        }.prefix(economy ? 45 : 90).map(\.index)
    }

    /// First compare real, local previews. Preserve unmeasured items as a
    /// fallback, including when the local thumbnail deadline runs out.
    public func selected(previews: [Int: Preview], undated: [Int] = []) -> [Int] {
        let limit = Journey.size.upperBound
        // Favorites can contain material with no creation date. Keep it in
        // fetch order when there are spare slots, without inventing a date.
        if ordered.count <= limit {
            return Array(ordered.reversed()) + undated.prefix(limit - ordered.count)
        }
        var available = probes
        var selected = Set<Int>()
        var events = [Int: Int]()
        var used = Set<Position>()
        var repeats = [Int: Int]()
        while !available.isEmpty && selected.count < limit {
            func value(_ index: Int) -> Int {
                guard let p = position[index] else { return Int.min }
                let count = events[p.event, default: 0]
                let coverage = (count == 0 ? 200 : 0) + (used.contains(p) ? 0 : 60) - min(80, count * 8)
                let copies = repeats[index, default: 0]
                let diversity = copies == 0 ? 0 : -450 - copies * 10
                return coverage + diversity + (previews[index]?.quality ?? -1_000)
            }
            // max(by:) retains the first occurrence on ties, in probe order.
            guard let index = available.max(by: { value($0) < value($1) }),
                  let p = position[index] else { break }
            selected.insert(index)
            available.removeAll { $0 == index }
            events[p.event, default: 0] += 1
            used.insert(p)
            if let image = previews[index] {
                for other in available where previews[other]?.resembles(image) == true {
                    repeats[other, default: 0] += 1
                }
            }
        }
        return ordered.reversed().filter(selected.contains)
    }
}

extension QuickSelection.Preview {
    public init(_ image: CGImage) throws {
        let features = try FrameFeatures(image)
        self.init(fingerprint: features.fingerprint, brightness: features.brightness,
                  warmth: ColorSample(image)?.warmth ?? 0,
                  quality: (features.detail * 2 + features.exposure) / 3)
    }
}
