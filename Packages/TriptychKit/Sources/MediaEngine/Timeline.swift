/// All inputs are presentation timestamps in 1/60000 second ticks, after orientation
/// and edit-list normalization. End is exclusive. Never extrapolate past the source.
public struct Timeline: Sendable, Equatable {
    public static let timeScale = 60_000
    public let start: Int
    public let error: Int

    public init?(sourceDuration: Int, peak: Int, outputDuration: Int, target: Int) {
        guard outputDuration > 0, sourceDuration >= outputDuration,
              (0..<sourceDuration).contains(peak), (0..<outputDuration).contains(target)
        else { return nil }
        start = min(max(peak - target, 0), sourceDuration - outputDuration)
        error = peak - start - target
    }
}

public struct Cut: Sendable {
    public let layout: PrintLayout
    public let shots: [ShotID]
    public let mood: Mood
    public let motion: Motion

    public init?(journey: Journey, layout: PrintLayout, shots: [ShotID], mood: Mood, motion: Motion) {
        guard layout.slots.contains(shots.count), Set(shots).count == shots.count,
              Set(shots).isSubset(of: Set(journey.shots)) else { return nil }
        self.layout = layout
        self.shots = shots
        self.mood = mood
        self.motion = motion
    }
}
