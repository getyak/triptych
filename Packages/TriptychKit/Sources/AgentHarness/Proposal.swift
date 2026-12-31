import FoundationModels

/// Model-facing data only. Resolve slot numbers through this request's allowlist.
@Generable
public enum Board { case triptych, hero, best, contact }

@Generable
public enum Rhythm { case aligned, cascade, cinemagraph }

@Generable
public enum Look { case automatic, clear, analog, night, monochrome }

@Generable
public struct Proposal {
    public var layout: Board
    @Guide(description: "Distinct slot numbers in display order, from the supplied set only.",
           .count(1...6))
    public var slots: [Int]
    public var motion: Rhythm
    public var mood: Look

    public init(layout: Board, slots: [Int], motion: Rhythm, mood: Look) {
        self.layout = layout
        self.slots = slots
        self.motion = motion
        self.mood = mood
    }
}
