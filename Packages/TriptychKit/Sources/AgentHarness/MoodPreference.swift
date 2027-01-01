import MediaEngine

/// Only confirmed saves count. No roll identifiers, capture times or image features.
public struct MoodPreference: Codable, Sendable {
    private var recent = [Mood]()

    public init() {}

    public mutating func record(_ mood: Mood) {
        recent = Array(recent.suffix(7)) + [mood]
    }

    /// Require a repeat. For ties, prefer the most recently saved choice.
    public var suggestion: Mood {
        let values = recent.suffix(8)
        var best = Mood.automatic
        var count = 1
        for mood in values.reversed() {
            let uses = values.count { $0 == mood }
            if uses > count { best = mood; count = uses }
        }
        return best
    }
}
