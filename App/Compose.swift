import AgentHarness
import FilmRenderer
import Foundation
import MediaEngine

/// Freeze the roll's modest corrections on first opening. A changed cover, a
/// replacement, or a later app version must not rebalance untouched panels.
@concurrent func matchRoll(pairs: [LivePair], direction: Direction, reference: Int) async throws -> [TileGrade] {
    let exposures = pairs.indices.map { i in
        let shot = direction.shots[i]
        return Exposure(pair: pairs[i], peak: shot.peak, protectedArea: shot.protectedArea)
    }
    do {
        return try await ColorMatcher().grades(for: exposures, reference: reference)
    } catch is CancellationError { throw CancellationError() }
    catch FilmError.coolingDown { throw FilmError.coolingDown }
    catch {
        // An optional meter cannot make an otherwise printable roll unusable.
        try Task.checkCancellation()
        return Array(repeating: .identity, count: pairs.count)
    }
}

@concurrent func compose(_ edit: PrintEdit, framing: Direction, pairs: [LivePair], draft: Draft,
                         automatic: Direction) async throws -> (PrintComposition, PrintRecipe) {
    try Task.checkCancellation()
    let curated = draft.colorPlan != nil
    let colors = curated ? edit.indices.map { draft.grade(for: $0, layout: edit.layout) } : nil
    guard pairs.count == framing.shots.count, automatic.shots.count == pairs.count,
          let original = PrintRecipe(edit, in: framing, process: draft.filmProcess, grades: colors) else {
        throw FilmError.invalidPlan
    }

    // Frame geometry comes from the initial set, even when one candidate or
    // frame has been changed. Older drafts retain their previous split rules.
    let locked = edit.framingSources
    let sources = locked ?? edit.indices
    let shots = locked == nil ? framing.shots : automatic.shots
    guard sources.count == edit.indices.count, sources.allSatisfy(shots.indices.contains) else {
        throw FilmError.invalidPlan
    }
    let basis = sources.map { i in
        let shot = shots[i]
        let area = curated && locked != nil ? shot.layoutProtection : shot.protectedArea
        return Exposure(pair: pairs[i], peak: shot.peak, protectedArea: area,
                        prefersPortrait: shot.prefersPortrait, focalArea: shot.focalArea)
    }
    let sizes = draft.keepsOriginalFraming(original) ? [] : sources.compactMap { shots[$0].uprightSize }
    let guide = PrintComposition(layout: edit.layout, exposures: basis, sizes: sizes, optimize: curated)
    guard guide.frames.count == edit.indices.count else { throw FilmError.invalidPlan }
    let exposures = try edit.indices.enumerated().map { slot, i in
        let shot = framing.shots[i]
        let geometry = try shot.uprightSize.map {
            try CropGeometry(source: $0, panel: guide.frames[slot], people: shot.protectedArea,
                             focus: shot.focalArea, compose: curated)
        }
        return Exposure(pair: pairs[i], peak: edit.peaks[i] ?? shot.peak, protectedArea: shot.protectedArea,
                        prefersPortrait: shot.prefersPortrait, focalArea: shot.focalArea,
                        grade: colors?[slot] ?? .identity, crop: edit.crop(slot: slot),
                        geometry: curated || edit.crop(slot: slot) != nil ? geometry : nil)
    }
    let plan = PrintComposition(layout: edit.layout, exposures: exposures, process: draft.filmProcess, keeping: guide)
    guard let panels = plan.adjustedPanels else { return (plan, original) }
    guard let recipe = PrintRecipe(edit, in: framing, adjustedPanels: panels, process: draft.filmProcess,
                                   grades: colors) else { throw FilmError.invalidPlan }
    return (plan, recipe)
}
