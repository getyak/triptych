import Testing
@testable import MediaEngine

struct IntakeSelectionTests {
    @Test func shareChecksTheWholeBatchBeforeStarting() {
        let stills = Array(repeating: IntakeRepresentation.image, count: 7)
        #expect(IntakeRepresentation.shareIssue(in: stills) == .sharedStills(7))
        let mixed: [IntakeRepresentation] = [.live, .image, .live, .unsupported, .live]
        #expect(IntakeRepresentation.shareIssue(in: mixed) == nil)
        let unknown: [IntakeRepresentation] = [.image, .image, .unsupported]
        #expect(IntakeRepresentation.shareIssue(in: unknown) == .sharedMissingMotion(affected: 3, total: 3))
        for count in [1, 2, 3, 30] {
            let live = Array(repeating: IntakeRepresentation.live, count: count)
            #expect(IntakeRepresentation.shareIssue(in: live) == nil)
        }
    }

    @Test func shareRejectsInvalidCountsWithoutCheckingRepresentations() {
        for count in [0, 31] {
            let items = (0..<count).lazy.map { _ -> IntakeRepresentation in
                Issue.record("Out-of-range shares must not inspect any provider")
                return .image
            }
            #expect(IntakeRepresentation.shareIssue(in: items) == .count(count))
        }
    }

    @Test func keepsOnlyVerifiedInputsAndBoundsTheSupplement() throws {
        let partial = IntakeShortfall(retained: [0, 2])
        let supplement = try #require(IntakeSupplement(["A", "still", "B"], shortage: partial))
        #expect(supplement.count == 2)
        #expect(supplement.capacity == 28)
        #expect(supplement.adding(["C"]) == ["A", "B", "C"])
        #expect(supplement.adding([]) == nil)
        #expect(supplement.adding(Array(repeating: "more", count: 29)) == nil)
        #expect(IntakeSupplement(["A"], shortage: partial) == nil)
    }

    @Test func sharesWithOnlyOneLiveStillAllowSupplementing() {
        #expect(IntakeRepresentation.shareIssue(in: [.image, .live, .image]) == nil)
        #expect(IntakeRepresentation.shareIssue(in: [.image, .live]) == nil)
        #expect(IntakeRepresentation.shareIssue(in: [.image]) == .sharedStills(1))
    }
}
