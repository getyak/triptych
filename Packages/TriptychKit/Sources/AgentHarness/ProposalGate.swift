import MediaEngine

public enum ProposalFailure: Error, Equatable {
    case count, unknownSlot, duplicate, unsafeCrop, unsupportedMotion
}

/// First verification pass. The presentation order of the director's sheet is
/// independent of the order of assets in Photos. A model never chooses a URL.
public struct ProposalGate: Sendable {
    public init() {}

    public func resolve(
        _ proposal: Proposal, in journey: Journey, sheet: [ShotID],
        cropIsSafe: (ShotID, PrintLayout, Int) -> Bool,
        motionIsFeasible: (Cut) -> Bool
    ) throws -> Cut {
        let layout: PrintLayout = switch proposal.layout {
        case .triptych: .triptych
        case .hero: .hero
        case .best: .best
        case .contact: .contact
        }
        let motion: Motion = switch proposal.motion {
        case .aligned: .aligned
        case .cascade: .cascade
        case .cinemagraph: .cinemagraph
        }
        let mood: Mood = switch proposal.mood {
        case .automatic: .automatic
        case .clear: .clear
        case .analog: .analog
        case .night: .night
        case .monochrome: .monochrome
        }
        guard layout.slots.contains(proposal.slots.count) else { throw ProposalFailure.count }
        let shots = try proposal.slots.map { slot -> ShotID in
            guard slot > 0, slot <= sheet.count else { throw ProposalFailure.unknownSlot }
            return sheet[slot - 1]
        }
        guard Set(shots).count == shots.count else { throw ProposalFailure.duplicate }
        guard let cut = Cut(journey: journey, layout: layout, shots: shots, mood: mood, motion: motion)
        else { throw ProposalFailure.unknownSlot }
        for (position, shot) in shots.enumerated() {
            guard cropIsSafe(shot, layout, position) else { throw ProposalFailure.unsafeCrop }
        }
        guard motionIsFeasible(cut) else { throw ProposalFailure.unsupportedMotion }
        return cut
    }
}
