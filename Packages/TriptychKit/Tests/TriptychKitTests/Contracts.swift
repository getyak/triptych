import Foundation
import Testing
import AgentHarness
import FilmRenderer
import LiveActivityKit
import MediaEngine

private let ids = (1...30).compactMap(ShotID.init)

@Test func batchBoundaries() throws {
    #expect(ShotID(0) == nil)
    #expect(ShotID(31) == nil)
    #expect(throws: ImportFailure.count(2)) {
        try Journey(source: .today, shots: Array(ids.prefix(2)))
    }
    #expect(throws: ImportFailure.count(31)) {
        try Journey(source: .today, shots: ids + [ids[0]])
    }
    #expect(throws: ImportFailure.duplicate) {
        try Journey(source: .share, shots: [ids[0], ids[1], ids[0]])
    }
    let journey = try Journey(source: .shortcut, shots: ids)
    #expect(journey.shots.count == 30)
}

@Test func directorCannotInventSlots() throws {
    let batch = try Journey(source: .share, shots: Array(ids.prefix(3)))
    func cut(_ slots: [ShotID], _ layout: PrintLayout) -> Cut? {
        Cut(journey: batch, layout: layout, shots: slots, mood: .clear, motion: .cascade)
    }
    #expect(cut([ids[3]], .best) == nil)
    #expect(cut([ids[0], ids[0], ids[1]], .hero) == nil)
    #expect(cut(batch.shots, .best) == nil)
    #expect(cut(batch.shots, .triptych) != nil)
    #expect(cut(batch.shots, .contact) != nil)
    #expect(cut([ids[1]], .best) != nil)
}

@Test func rankingIsStable() throws {
    func evidence(_ slot: ShotID, _ detail: Int) -> Evidence? {
        Evidence(shot: slot, detail: detail, expression: nil, composition: 80,
                 exposure: 70, motion: nil, aesthetics: 90)
    }
    let a = try #require(evidence(ids[0], 100))
    let b = try #require(evidence(ids[1], 100))
    #expect(evidence(ids[2], -1) == nil)
    #expect(evidence(ids[2], 101) == nil)
    #expect(a.score == 7500)
    #expect([b, a].sorted(by: Evidence.preferred).first?.shot == a.shot)
}

@Test func peakClampsAndReportsResidual() throws {
    func trim(_ peak: Int, duration: Int = 180_000) -> Timeline? {
        Timeline(sourceDuration: duration, peak: peak, outputDuration: 144_000, target: 72_000)
    }
    #expect(trim(90_000)?.start == 18_000)
    #expect(trim(90_000)?.error == 0)
    #expect(trim(0)?.error == -72_000)
    #expect(trim(168_000)?.error == 60_000)
    #expect(trim(80_000, duration: 143_999) == nil)
    #expect(trim(180_000) == nil)
}

@Test func planRejectsUnrelatedAudioOrIncompleteTimelines() throws {
    let batch = try Journey(source: .today, shots: ids)
    let cut = try #require(Cut(journey: batch, layout: .best, shots: [ids[0]], mood: .night, motion: .aligned))
    let track = try #require(Timeline(sourceDuration: 3, peak: 1, outputDuration: 2, target: 1))
    #expect(RenderPlan(cut: cut, stock: .mist, audio: ids[1], tracks: [ids[0]: track]) == nil)
    #expect(RenderPlan(cut: cut, stock: .mist, audio: nil, tracks: [:]) == nil)
    #expect(RenderPlan(cut: cut, stock: .mist, audio: nil, tracks: [ids[0]: track]) != nil)
}

@Test func externalBudgetIsExclusive() {
    func permitted(consent: Bool = true, auto: Bool = false, size: Int = 512, bytes: Int = 163_840,
                   cost: Int = 19_999, used: Bool = false) -> Bool {
        SheetPermit().allows(explicitConsent: consent, automated: auto, longestSide: size,
                            bytes: bytes, estimatedMicrosCNY: cost, used: used)
    }
    #expect(permitted())
    #expect(!permitted(consent: false))
    #expect(!permitted(auto: true))
    #expect(!permitted(size: 513))
    #expect(!permitted(bytes: 163_841))
    #expect(!permitted(cost: 20_000))
    #expect(!permitted(cost: 0))
    #expect(!permitted(used: true))
}

@Test func printingNeverClaimsCompletion() {
    #expect(Development.ContentState(phase: .selecting, percent: -5).percent == 0)
    #expect(Development.ContentState(phase: .printing, percent: 100).percent == 99)
    #expect(Development.ContentState(phase: .ready, percent: 0).percent == 100)
}

@Test func modelSlotsAreSheetRelativeAndFailClosed() throws {
    let batch = try Journey(source: .share, shots: Array(ids.prefix(3)))
    let sheet = [ids[2], ids[0], ids[1]]
    func resolve(_ slots: [Int], safe: Bool = true, motion: Bool = true) throws -> Cut {
        let plan = Proposal(layout: .hero, slots: slots, motion: .cascade, mood: .analog)
        return try ProposalGate().resolve(
            plan, in: batch, sheet: sheet,
            cropIsSafe: { _, _, position in safe || position != 1 },
            motionIsFeasible: { _ in motion }
        )
    }
    let cut = try resolve([2, 3, 1])
    #expect(cut.shots == batch.shots)
    #expect(cut.layout == .hero && cut.motion == .cascade && cut.mood == .analog)
    #expect(throws: ProposalFailure.count) { try resolve([1]) }
    #expect(throws: ProposalFailure.unknownSlot) { try resolve([1, 2, Int.min]) }
    #expect(throws: ProposalFailure.unknownSlot) { try resolve([2, 3, 4]) }
    #expect(throws: ProposalFailure.duplicate) { try resolve([1, 2, 2]) }
    #expect(throws: ProposalFailure.unsafeCrop) { try resolve([1, 2, 3], safe: false) }
    #expect(throws: ProposalFailure.unsupportedMotion) { try resolve([1, 2, 3], motion: false) }
}

@Test func decodedProgressObeysPhaseBounds() throws {
    func decode(_ json: String) throws -> Int {
        try JSONDecoder().decode(Development.ContentState.self, from: Data(json.utf8)).percent
    }
    #expect(try decode(#"{"phase":"printing","percent":101}"#) == 99)
    #expect(try decode(#"{"phase":"paused","percent":-1}"#) == 0)
    #expect(try decode(#"{"phase":"ready","percent":22}"#) == 100)
}
