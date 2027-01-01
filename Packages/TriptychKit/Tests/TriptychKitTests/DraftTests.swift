import Foundation
import MediaEngine
import Testing
@testable import AgentHarness

@Suite struct DraftTests {
    // The on-disk format before framing could outlive a Photos transaction.
    private struct PreviousDraft: Encodable {
        let session: PrintSession
        var saved: [PrintLayout: PrintRecipe] = [:]
        var pending: PrintRecipe?
    }

    private func setup() throws -> (PrintSession, Direction) {
        let scene = Moment(peak: 1.5, duration: 3, cover: nil, protectedArea: nil,
                           hasAudio: true, score: 7_000, people: false, brightness: 128, fingerprint: 0)
        let portrait = Moment(peak: 1.5, duration: 3, cover: nil, protectedArea: SubjectProtection.canvas,
                              hasAudio: true, score: 8_000, prefersPortrait: true, people: true,
                              brightness: 128, fingerprint: .max)
        let direction = try Direction(shots: [scene, portrait, scene])
        let session = try PrintSession(order: [.triptych: [0, 1, 2], .hero: [1, 0, 2],
                                               .best: [1], .contact: [0, 1, 2]], count: 3)
        return (session, direction)
    }

    @Test func returningToSameCompositionPreservesConfirmedSaveAcrossLayouts() throws {
        let (session, direction) = try setup()
        var draft = Draft(session: session)
        let confirmed = try #require(PrintRecipe(session.current, in: direction))
        draft.pending = confirmed
        draft.resolveSave(alreadySaved: true)
        draft.session.arrange([1, 2, 0])
        draft.session.arrange([0, 1, 2])
        let restored = try reopen(draft)
        let current = restored.session.current
        #expect(current.framingSources == [0, 1, 2])
        let recipe = try #require(PrintRecipe(current, in: direction))
        #expect(restored.isSaved(recipe))
        let different = try #require(PrintRecipe(current, in: direction, adjustedPanels: adjusted))
        #expect(!restored.isSaved(different))
    }

    private let adjusted = [
        CGRect(x: 0, y: 0, width: 434, height: 856),
        CGRect(x: 438, y: 0, width: 642, height: 856),
        CGRect(x: 0, y: 860, width: 1080, height: 1060)
    ]

    private func reopen(_ value: some Encodable) throws -> Draft {
        try Draft.restore(JSONEncoder().encode(value))
    }

    @Test(arguments: [Mood.clear, .night])
    func gradeIsPreservedAcrossReopenAndConfirmation(_ mood: Mood) throws {
        let (base, direction) = try setup()
        var session = base
        session.setMood(mood)
        let original = try #require(PrintRecipe(session.current, in: direction, process: .original))
        let revised = try #require(PrintRecipe(session.current, in: direction, process: .refined))
        #expect(original != revised)
        #expect(original.matchesFraming(of: revised))

        // The original wire format omitted the film process entirely.
        let previous = PreviousDraft(session: session, saved: [.triptych: original], pending: original)
        let data = try JSONEncoder().encode(previous)
        #expect(!String(decoding: data, as: UTF8.self).contains("filmProcess"))
        var old = try Draft.restore(data)
        #expect(old.filmProcess == .original && old.needsConfirmation)
        old.resolveSave(alreadySaved: true)
        old = try reopen(old)
        #expect(old.filmProcess == .original && old.isSaved(original))
        #expect(!old.isSaved(revised))

        var fresh = Draft(session: session)
        fresh.pending = revised
        fresh = try reopen(fresh)
        #expect(fresh.filmProcess == .refined && fresh.needsConfirmation)
        fresh.resolveSave(alreadySaved: true)
        fresh = try reopen(fresh)
        #expect(fresh.isSaved(revised) && !fresh.isSaved(original))
    }

    @Test func originalFilmDoesNotInvalidateUnchangedMoods() throws {
        let (base, direction) = try setup()
        for mood in [Mood.automatic, .analog, .monochrome] {
            var session = base
            session.setMood(mood)
            let original = try #require(PrintRecipe(session.current, in: direction, process: .original))
            let revised = try #require(PrintRecipe(session.current, in: direction, process: .refined))
            #expect(revised == original)
        }
        struct OldestDraft: Encodable { let session: PrintSession }
        #expect(try reopen(OldestDraft(session: base)).filmProcess == .original)
    }

    @Test func restoringSuggestionRecoversAutomaticFramingAndSavedStateEvenAtTheSameTime() async throws {
        let (session, direction) = try setup()
        let original = try #require(PrintRecipe(session.current, in: direction))
        var draft = Draft(session: session)
        draft.pending = original
        draft.resolveSave(alreadySaved: true)
        let time = direction.shots[0].peak
        draft.session.setPeak(time, slot: 0, duration: 3)
        draft = try reopen(draft)
        let manual = try #require(PrintRecipe(draft.session.current, in: direction))
        #expect(!draft.isSaved(manual))
        #expect(draft.session.current.peaks[0] == time)

        // A disposable preview must not consume the real undo step.
        var preview = draft.session
        preview.setPeak(nil, slot: 0, duration: 3)
        #expect(draft.session.current.peaks[0] == time)
        let refocused = direction.applyingFocus([(0, CGRect(x: 0, y: 0.1, width: 0.3, height: 0.5), nil)])
        #expect(refocused.shots[0].focalArea != nil)
        // An automatic choice restores the original shot without decoding a
        // manual frame. These synthetic pairs deliberately have no backing files.
        let pairs = try (0..<3).map { i in
            try LivePair(still: URL(fileURLWithPath: "/fixture-\(i).jpg"),
                         movie: URL(fileURLWithPath: "/fixture-\(i).mov"), identifier: "fixture-\(i)")
        }
        let framing = try await LocalDirector().reframed(refocused, for: preview.current, pairs: pairs)
        #expect(framing.shots[0].focalArea == direction.shots[0].focalArea)
        #expect(framing.shots[1].protectedArea == direction.shots[1].protectedArea)
        draft.session.setPeak(nil, slot: 0, duration: 3)
        draft = try reopen(draft)
        #expect(draft.session.current == preview.current)
        let restored = try #require(PrintRecipe(draft.session.current, in: framing))
        #expect(draft.isSaved(restored))
        #expect(draft.session.undoKind == .frame)
        draft.session.undo()
        #expect(draft.session.current.peaks[0] == time)
        #expect(!draft.isSaved(manual))
    }

    @Test func restoringSuggestionOnlyClearsThisSourceAndLayoutAndIsReversibleOnce() throws {
        let (initial, _) = try setup()
        var session = initial
        session.setPeak(1.3, slot: 1, duration: 3)
        session.select(.hero)
        session.setPeak(nil, slot: 0, duration: 3)
        #expect(!session.canUndo)
        session.setPeak(1.4, slot: 0, duration: 3)
        session.setPeak(1.6, slot: 1, duration: 3)
        let manual = session.current
        session.setPeak(nil, slot: 0, duration: 3)
        session.setPeak(nil, slot: 0, duration: 3)
        session.setPeak(nil, slot: -1, duration: 3)
        #expect(session.current.peaks == [0: 1.6])
        #expect(session.undoKind == .frame)
        session.undo()
        #expect(session.current == manual)
        session.select(.triptych)
        #expect(session.current.peaks == [1: 1.3])
    }

    @Test func returningToSavedRollRestoresTheActualCropInsteadOfIgnoringDifferences() throws {
        let (base, direction) = try setup()
        let area = CGRect(x: 0.241, y: 0.119, width: 0.497, height: 0.592)
        let shifted = area.offsetBy(dx: 0, dy: 0.0002)
        let first = direction.applyingFocus([(0, area, nil)])
        let fresh = direction.applyingFocus([(0, shifted, nil)])
        var draft = Draft(session: base)
        let saved = try #require(PrintRecipe(base.current, in: first))
        draft.pending = saved
        draft.resolveSave(alreadySaved: true)
        draft = try reopen(draft)
        // The same source and time can receive a subpixel saliency change.
        let changed = try #require(PrintRecipe(base.current, in: fresh))
        #expect(!draft.isSaved(changed))
        let restored = draft.restoringFocus(in: fresh, for: base.current)
        #expect(restored.shots[0].focalArea == area)
        #expect(fresh.shots[0].focalArea == shifted)
        let returned = try #require(PrintRecipe(base.current, in: restored))
        #expect(draft.isSaved(returned))

        // New people outrank an older crop, including in the frame sheet.
        let protected = fresh.applyingFocus([(0, nil, SubjectProtection.canvas)])
        let safe = draft.restoringFocus(in: protected, for: base.current)
        #expect(safe.shots[0].protectedArea == SubjectProtection.canvas)
        #expect(safe.shots[0].focalArea == nil)
        let changedPeople = try #require(PrintRecipe(base.current, in: safe))
        #expect(!draft.isSaved(changedPeople))

        // A manual frame, even at the same numerical time, has its own crop.
        var manual = base
        manual.setPeak(1.5, slot: 0, duration: 3)
        let edited = draft.restoringFocus(in: fresh, for: manual.current)
        #expect(edited.shots[0].focalArea == shifted)
        manual = base
        manual.setMood(.analog)
        let tinted = draft.restoringFocus(in: fresh, for: manual.current)
        #expect(tinted.shots[0].focalArea == area)
        let tintedPrint = try #require(PrintRecipe(manual.current, in: tinted))
        #expect(!draft.isSaved(tintedPrint))
    }

    @Test func undoAfterSavingRetimedV8RestoresV7FramingWithoutClaimingASave() throws {
        let (session, direction) = try setup()
        let old = try #require(PrintRecipe(session.current, in: direction))
        var draft = try reopen(PreviousDraft(session: session, saved: [.triptych: old]))
        #expect(draft.isSaved(old))
        draft.session.setPeak(1.7, slot: 1, duration: 3)
        let retimed = try #require(PrintRecipe(draft.session.current, in: direction))
        #expect(!draft.keepsOriginalFraming(retimed))
        let adjustedPrint = try #require(PrintRecipe(draft.session.current, in: direction, adjustedPanels: adjusted))
        draft.pending = adjustedPrint
        draft.resolveSave(alreadySaved: true)
        draft = try reopen(draft)
        #expect(draft.isSaved(adjustedPrint))
        #expect(!draft.isSaved(retimed))
        #expect(!draft.keepsOriginalFraming(retimed))

        draft.session.undo()
        draft = try reopen(draft)
        let undone = try #require(PrintRecipe(draft.session.current, in: direction))
        #expect(undone == old)
        #expect(draft.keepsOriginalFraming(undone))
        #expect(!draft.isSaved(undone))

        draft.session.setPeak(1.7, slot: 1, duration: 3)
        let returned = try #require(PrintRecipe(draft.session.current, in: direction, adjustedPanels: adjusted))
        #expect(draft.isSaved(returned))
    }

    @Test func declinedInterruptedV7SaveKeepsItsFramingThroughGrading() throws {
        let (session, direction) = try setup()
        let old = try #require(PrintRecipe(session.current, in: direction))
        var draft = try reopen(PreviousDraft(session: session, pending: old))
        #expect(draft.needsConfirmation)
        #expect(!draft.isSaved(old))
        draft.resolveSave(alreadySaved: false)
        draft = try reopen(draft)
        #expect(!draft.needsConfirmation)
        #expect(!draft.isSaved(old))
        #expect(draft.keepsOriginalFraming(old))
        draft.session.setMood(.analog)
        draft.session.toggleMute()
        draft = try reopen(draft)
        let graded = try #require(PrintRecipe(draft.session.current, in: direction))
        #expect(graded != old)
        #expect(draft.keepsOriginalFraming(graded))
        #expect(!draft.isSaved(graded))
    }

    @Test func migrationKeepsBothDistinctV7FramingsButDoesNotCollectNewBasePrints() throws {
        let (initial, direction) = try setup()
        var session = initial
        let first = try #require(PrintRecipe(session.current, in: direction))
        session.setPeak(1.6, slot: 1, duration: 3)
        let second = try #require(PrintRecipe(session.current, in: direction))
        var draft = try reopen(PreviousDraft(session: session, saved: [.triptych: first], pending: second))
        draft.resolveSave(alreadySaved: true)
        #expect(draft.isSaved(second))
        var newer: [PrintRecipe] = []
        for step in 1...5 {
            draft.session.setPeak(1.6 + Double(step) / 20, slot: 1, duration: 3)
            let proof = try #require(PrintRecipe(draft.session.current, in: direction))
            newer.append(proof)
            draft.pending = proof
            draft.resolveSave(alreadySaved: true)
            draft = try reopen(draft)
        }
        #expect(draft.keepsOriginalFraming(first))
        #expect(draft.keepsOriginalFraming(second))
        #expect(!newer.dropLast().contains(where: draft.keepsOriginalFraming))
    }

    @Test func interruptedWriteWithoutACompleteRecipeCannotMarkARecomputedPrintSaved() throws {
        struct EarlyDraft: Encodable {
            let session: PrintSession
            let pending: [String: Int] = [:]
        }
        let (session, direction) = try setup()
        var draft = try reopen(EarlyDraft(session: session))
        #expect(draft.needsConfirmation)
        draft.resolveSave(alreadySaved: true)
        draft = try reopen(draft)
        let recomputed = try #require(PrintRecipe(session.current, in: direction))
        #expect(!draft.needsConfirmation)
        #expect(!draft.isSaved(recomputed))
        #expect(!draft.keepsOriginalFraming(recomputed))
    }

    @Test func freshDraftDoesNotMigrateItsOwnUnadjustedPrintsOnRestart() throws {
        let (session, direction) = try setup()
        var draft = Draft(session: session)
        let first = try #require(PrintRecipe(session.current, in: direction))
        draft.pending = first
        draft.resolveSave(alreadySaved: true)
        draft = try reopen(draft)
        #expect(draft.isSaved(first))
        draft.session.setPeak(1.7, slot: 1, duration: 3)
        let next = try #require(PrintRecipe(draft.session.current, in: direction))
        draft.pending = next
        draft.resolveSave(alreadySaved: true)
        draft = try reopen(draft)
        #expect(draft.isSaved(next))
        #expect(!draft.keepsOriginalFraming(first))
    }
}
