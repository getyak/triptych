/// Shared by motion inspection and encoding. All input times and source
/// starts are track-relative Timeline ticks. Count and cover are 30 fps frames.
public struct MovieWindow: Sendable {
    public static let ticks = Timeline.timeScale / 30
    public let count: Int
    public let cover: Int
    public let starts: [Int]

    public init?(lengths: [Int], peaks: [Int]) {
        guard !peaks.isEmpty, peaks.count == lengths.count,
              zip(lengths, peaks).allSatisfy({ $0 > 0 && (0..<$0).contains($1) }) else { return nil }
        let before = (peaks.min() ?? 0) / Self.ticks
        let after = (zip(lengths, peaks).map(-).min() ?? 0) / Self.ticks
        let count = min(72, before + after)
        guard count >= 54, after > 0 else { return nil }
        let cover = min(before, max(count / 2, count - after))
        self.count = count
        self.cover = cover
        starts = peaks.map { $0 - cover * Self.ticks }
    }
}
