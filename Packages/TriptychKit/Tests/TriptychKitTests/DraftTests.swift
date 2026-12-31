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

    private let adjusted = [
        CGRect(x: 0, y: 0, width: 434, height: 856),
        CGRect(x: 438, y: 0, width: 642, height: 856),
        CGRect(x: 0, y: 860, width: 1080, height: 1060)
    ]

    private func reopen(_ value: some Encodable) throws -> Draft {
        try Draft.restore(JSONEncoder().encode(value))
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
