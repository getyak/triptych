import Testing
@testable import MediaEngine

struct IntakeSelectionTests {
    @Test func shareChecksTheWholeBatchBeforeStarting() {
        let stills = Array(repeating: IntakeRepresentation.image, count: 7)
        #expect(IntakeRepresentation.shareIssue(in: stills) == .sharedStills(7))
        let mixed: [IntakeRepresentation] = [.live, .image, .live, .unsupported, .live]
        #expect(IntakeRepresentation.shareIssue(in: mixed) == .sharedMissingMotion(affected: 2, total: 5))
        let unknown: [IntakeRepresentation] = [.image, .image, .unsupported]
        #expect(IntakeRepresentation.shareIssue(in: unknown) == .sharedMissingMotion(affected: 3, total: 3))
        for count in [3, 30] {
            let live = Array(repeating: IntakeRepresentation.live, count: count)
            #expect(IntakeRepresentation.shareIssue(in: live) == nil)
        }
    }

    @Test func shareRejectsInvalidCountsWithoutCheckingRepresentations() {
        for count in [0, 2, 31] {
            let items = (0..<count).lazy.map { _ -> IntakeRepresentation in
                Issue.record("Out-of-range shares must not inspect any provider")
                return .image
            }
            #expect(IntakeRepresentation.shareIssue(in: items) == .count(count))
        }
    }

    @Test func skippingRequiresExplicitApprovalAndPreservesOriginalOrder() throws {
        let selection = IntakeSelection(Array(1...7))
        let first = try #require(selection.problem(for: .shortVideo(position: 5)))
        #expect(first.canSkip)
        #expect(first.position == 5 && first.originalPosition == 5)
        #expect(selection.items == [1, 2, 3, 4, 5, 6, 7])
        let remaining = try #require(selection.skipping(first))
        #expect(remaining.items == [1, 2, 3, 4, 6, 7])
        #expect(remaining.skipping(first) == nil)
        #expect(IntakeSelection(Array(1...7)).skipping(first) == nil)

        let next = try #require(remaining.problem(for: .unreadableVideo(position: 5)))
        #expect(next.position == 5 && next.originalPosition == 6)
        let twice = try #require(remaining.skipping(next))
        #expect(twice.items == [1, 2, 3, 4, 7])
        let last = try #require(twice.problem(for: .shortVideo(position: 5)))
        #expect(last.originalPosition == 7)
    }

    @Test func approvalsBelongToTheExactRetry() throws {
        let selection = IntakeSelection(Array(1...7))
        let first = try #require(selection.problem(for: .shortVideo(position: 5)))
        let alternative = try #require(selection.problem(for: .shortVideo(position: 6)))
        let droppingFive = try #require(selection.skipping(first))
        let droppingSix = try #require(selection.skipping(alternative))
        let stale = try #require(droppingFive.problem(for: .unreadableVideo(position: 2)))
        #expect(droppingSix.skipping(stale) == nil)
    }

    @Test func threeAreRequiredEvenAfterSeveralFailures() throws {
        let four = IntakeSelection(["A", "B", "C", "D"])
        let first = try #require(four.problem(for: .unreadableVideo(position: 1)))
        let three = try #require(four.skipping(first))
        #expect(three.items == ["B", "C", "D"])
        let second = try #require(three.problem(for: .shortVideo(position: 1)))
        #expect(second.originalPosition == 2)
        #expect(!second.canSkip)
        #expect(three.skipping(second) == nil)
    }

    @Test func noOmissionForUnattributedOrInvalidErrors() {
        let selection = IntakeSelection(Array(1...7))
        let issues: [IntakeError] = [
            .storage, .unavailable, .stillOnly, .incomplete, .duplicate, .lostLease, .count(2),
            .sharedStills(7), .sharedMissingMotion(affected: 1, total: 7),
            .shortVideo(position: 0), .unreadableVideo(position: 8), .shortVideo(position: .min)
        ]
        for issue in issues {
            #expect(selection.problem(for: issue) == nil)
        }
        #expect(IntakeSelection(Array(1...31)).problem(for: .shortVideo(position: 1)) == nil)
    }
}
