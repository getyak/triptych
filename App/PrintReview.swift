import AgentHarness
import CoreGraphics
import FilmRenderer
import Foundation
import MediaEngine

/// A scene may request an automatic pass for new work or a deliberate remix.
/// Ordinary edits and restored proofs are evaluated without changing a pixel.
struct ReviewRequest: Sendable {
    let origin: Draft
    let alternatives: [[Int]]
}

struct ReviewedPrint: Sendable {
    let draft: Draft
    let plan: PrintComposition
    let recipe: PrintRecipe
    let preview: CGImage
    let review: ProofReview
}

extension PrintComposition {
    /// The moving region is evidence only for the automatic key frame.
    /// A person always takes precedence over a competing region of motion.
    func coverage(in edit: PrintEdit, direction: Direction) -> [Double] {
        exposures.enumerated().map { slot, exposure in
            let index = edit.indices[slot]
            let motion = edit.peaks[index] == nil ? direction.shots[index].actionArea : nil
            guard let target = exposure.protectedArea ?? motion ?? exposure.focalArea,
                  !target.isEmpty else { return 1 }
            let visible: CGRect
            if let geometry = exposure.geometry {
                visible = geometry.resolve(exposure.crop).visible
            } else if let size = direction.shots[index].uprightSize,
                      let rect = try? PrintGeometry.visibleSource(in: size, panel: frames[slot],
                                                                  protectedArea: exposure.protectedArea,
                                                                  focalArea: exposure.focalArea) {
                visible = rect
            } else { return 0 }
            let safe = target.insetBy(dx: -0.025, dy: -0.025)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            let inside = safe.intersection(visible)
            if inside.isEmpty { return 0 }
            return min(1, (inside.width * inside.height) / (safe.width * safe.height))
        }
    }

    @concurrent func assess(_ result: LivePair, edit: PrintEdit, direction: Direction) async -> ProofReview? {
        ProofReview(file: result.still, panels: frames, coverage: coverage(in: edit, direction: direction))
    }
}

extension LocalDirector {
    /// Keep at most one challenger in memory. Never change a pinned source,
    /// force a different sound setting or discard a user's manual framing.
    func challenger(request: ReviewRequest, baseline: Draft, plan: PrintComposition,
                    original: ProofReview, pairs: [LivePair], direction: Direction,
                    renderer: DarkroomRenderer) async throws -> ReviewedPrint? {
        let edit = baseline.session.current
        let lead = edit.layout == .triptych ? 1 : 0
        let hasAudio = !edit.muted && direction.shots[edit.indices[lead]].hasAudio
        let coverage = plan.coverage(in: edit, direction: direction)
        var attempts: [Draft] = []
        if let slot = coverage.indices.filter({ position in
            let source = edit.indices[position]
            return coverage[position] < 0.98 && !edit.locks.contains(position)
                && edit.crop(slot: position) == nil && edit.peaks[source] == nil
                && plan.exposures[position].geometry != nil
        }).min(by: { coverage[$0] < coverage[$1] }) {
            let exposure = plan.exposures[slot]
            if let area = exposure.protectedArea ?? direction.shots[edit.indices[slot]].actionArea ?? exposure.focalArea,
               let crop = TileCrop(x: area.midX, y: area.midY, zoom: 1) {
                var proposal = request.origin
                proposal.session.refine(edit.indices, crop: crop, slot: slot)
                attempts.append(proposal)
            }
        }
        for selection in request.alternatives.prefix(2) {
            guard edit.accepts(selection), selection != edit.indices,
                  selection.allSatisfy(direction.shots.indices.contains),
                  !hasAudio || direction.shots[selection[lead]].hasAudio else { continue }
            var proposal = request.origin
            proposal.session.remix(selection)
            if proposal.session.current.indices == selection { attempts.append(proposal) }
        }
        var best: ReviewedPrint?
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        for proposal in attempts {
            try Task.checkCancellation()
            guard .now < deadline, ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { break }
            let next = proposal.session.current
            let detected = try await reframed(direction, for: next, pairs: pairs, checkMotion: proposal.colorPlan != nil)
            try Task.checkCancellation()
            let framing = proposal.restoringFocus(in: detected, for: next)
            let (candidate, recipe) = try await compose(next, framing: framing, pairs: pairs, draft: proposal, automatic: direction)
            try Task.checkCancellation()
            guard edit.locks.allSatisfy({ candidate.frames[$0] == plan.frames[$0] }) else { continue }
            let image = try await renderer.preview(candidate, mood: next.mood)
            try Task.checkCancellation()
            let visible = candidate.coverage(in: next, direction: direction)
            guard let review = ProofReview(image: image, panels: candidate.frames, coverage: visible),
                  review.improves(original), review.score > (best?.review.score ?? -1) else { continue }
            best = ReviewedPrint(draft: proposal, plan: candidate, recipe: recipe, preview: image, review: review)
        }
        return best
    }
}

extension LocalDirector {
    func suggestions(_ direction: Direction, edit: PrintEdit, recent: [[Int]], checked: ProofReview? = nil) -> [[Int]] {
        direction.remixes(for: edit, avoiding: recent, checked: checked)
    }
}
