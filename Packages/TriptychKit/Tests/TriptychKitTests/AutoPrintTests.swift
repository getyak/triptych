import Foundation
import Testing
@testable import MediaEngine

struct AutoPrintTests {
    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return calendar
    }

    private func moment(_ id: String, _ date: Date) -> AutoPrintMoment {
        AutoPrintMoment(id: id, capturedAt: date)
    }

    private func at(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int,
                    _ hour: Int, _ minute: Int = 0) throws -> Date {
        try #require(calendar.date(from: DateComponents(year: year, month: month, day: day,
                                                         hour: hour, minute: minute, second: 0)))
    }

    @Test func scopeOnlyAllowsLocalLiveTakenAfterOptInInTheLastTwoCalendarDays() throws {
        let calendar = try calendar("Asia/Shanghai")
        let now = try at(calendar, 2026, 7, 4, 20)
        let enabled = try at(calendar, 2026, 7, 3, 8)
        let settings = AutoPrintSettings(scope: .recent, enabledAt: enabled)
        let assets: [AutoPrintAsset] = [
            .init(id: "at-enable", capturedAt: enabled),
            .init(id: "before-enable", capturedAt: enabled.addingTimeInterval(-1)),
            .init(id: "yesterday", capturedAt: try at(calendar, 2026, 7, 3, 23, 30)),
            .init(id: "two-days-ago", capturedAt: try at(calendar, 2026, 7, 2, 23, 30)),
            .init(id: "today-favorite", capturedAt: try at(calendar, 2026, 7, 4, 18), isFavorite: true),
            .init(id: "today-live", capturedAt: try at(calendar, 2026, 7, 4, 19, 30)),
            .init(id: "today-live", capturedAt: try at(calendar, 2026, 7, 4, 19, 30)),
            .init(id: "future", capturedAt: now.addingTimeInterval(60)),
            .init(id: "no-date", capturedAt: nil),
            .init(id: "still", capturedAt: try at(calendar, 2026, 7, 4, 19), isLive: false),
            .init(id: "hidden", capturedAt: try at(calendar, 2026, 7, 4, 18, 30), isHidden: true)
        ]
        let eligible = AutoPrintPlanner.eligible(assets, settings: settings, now: now, calendar: calendar)
        #expect(eligible.map(\.id) == ["at-enable", "yesterday", "today-favorite", "today-live"])

        var favorites = settings
        favorites.scope = .favorites
        let onlyFavorites = AutoPrintPlanner.eligible(assets, settings: favorites, now: now, calendar: calendar)
        #expect(onlyFavorites.map(\.id) == ["today-favorite"])

        let off = AutoPrintSettings()
        #expect(AutoPrintPlanner.eligible(assets, settings: off, now: now, calendar: calendar).isEmpty)
        #expect(AutoPrintPlanner.plan(assets: assets, settings: off, now: now, calendar: calendar).segments.isEmpty)
    }

    @Test func scopeUsesLocalCalendarDaysRatherThanARollingFortyEightHours() throws {
        let calendar = try calendar("America/Los_Angeles")
        let now = try at(calendar, 2026, 3, 10, 0, 30)
        let enabled = try at(calendar, 2026, 3, 7, 12)
        let settings = AutoPrintSettings(scope: .recent, enabledAt: enabled)
        let assets: [AutoPrintAsset] = [
            .init(id: "day-before-yesterday", capturedAt: try at(calendar, 2026, 3, 8, 23, 30)),
            .init(id: "yesterday", capturedAt: try at(calendar, 2026, 3, 9, 0, 5)),
            .init(id: "today", capturedAt: try at(calendar, 2026, 3, 10, 0, 10))
        ]
        let eligible = AutoPrintPlanner.eligible(assets, settings: settings, now: now, calendar: calendar)
        #expect(eligible.map(\.id) == ["yesterday", "today"])
    }

    @Test func segmentsSplitAfterNinetyMinutesAndAtLocalMidnight() throws {
        let calendar = try calendar("Asia/Shanghai")
        let moments = [
            moment("n1", try at(calendar, 2026, 7, 3, 23, 50)),
            moment("n2", try at(calendar, 2026, 7, 3, 23, 55)),
            moment("t1", try at(calendar, 2026, 7, 4, 0, 5)),
            moment("b1", try at(calendar, 2026, 7, 4, 9)),
            moment("b2", try at(calendar, 2026, 7, 4, 9, 30)),
            moment("b3", try at(calendar, 2026, 7, 4, 10)),
            moment("b4", try at(calendar, 2026, 7, 4, 11, 30)),
            moment("c1", try at(calendar, 2026, 7, 4, 13, 2))
        ]
        let shuffled = [moments[5], moments[0], moments[7], moments[2], moments[3],
                        moments[4], moments[6], moments[1]]
        let segments = AutoPrintPlanner.segments(from: shuffled, calendar: calendar)
        #expect(segments.map { $0.moments.map(\.id) } == [
            ["c1"],
            ["b1", "b2", "b3", "b4"],
            ["t1"],
            ["n1", "n2"]
        ])
        let expectedStart = try at(calendar, 2026, 7, 4, 9)
        let expectedEnd = try at(calendar, 2026, 7, 4, 11, 30)
        #expect(segments[1].start == expectedStart)
        #expect(segments[1].end == expectedEnd)
    }

    @Test func quietPeriodWaitsFortyFiveMinutesAfterTheLastEligibleLive() throws {
        let calendar = try calendar("Asia/Shanghai")
        let enabled = try at(calendar, 2026, 7, 4, 9)
        let settings = AutoPrintSettings(scope: .recent, enabledAt: enabled)
        let last = try at(calendar, 2026, 7, 4, 16)
        let assets: [AutoPrintAsset] = [
            .init(id: "a", capturedAt: try at(calendar, 2026, 7, 4, 15, 40)),
            .init(id: "b", capturedAt: try at(calendar, 2026, 7, 4, 15, 50)),
            .init(id: "c", capturedAt: last)
        ]
        let early = try at(calendar, 2026, 7, 4, 16, 44)
        let ready = try at(calendar, 2026, 7, 4, 16, 45)
        #expect(AutoPrintPlanner.plan(assets: assets, settings: settings, now: early, calendar: calendar).quietUntil
            == ready)
        let settled = ready
        #expect(AutoPrintPlanner.plan(assets: assets, settings: settings, now: settled, calendar: calendar).quietUntil == nil)
        let later = try at(calendar, 2026, 7, 4, 17, 10)
        #expect(AutoPrintPlanner.plan(assets: assets, settings: settings, now: later, calendar: calendar).quietUntil == nil)

        var extended = assets
        extended.append(.init(id: "still", capturedAt: try at(calendar, 2026, 7, 4, 17, 15), isLive: false))
        #expect(AutoPrintPlanner.plan(assets: extended, settings: settings, now: later, calendar: calendar).quietUntil == nil)
        extended.append(.init(id: "late", capturedAt: try at(calendar, 2026, 7, 4, 17, 20)))
        let evening = try at(calendar, 2026, 7, 4, 18)
        let lateReady = try at(calendar, 2026, 7, 4, 18, 5)
        #expect(AutoPrintPlanner.plan(assets: extended, settings: settings, now: evening, calendar: calendar).quietUntil
            == lateReady)
    }

    @Test func samplingIsBoundedAndSpansTheWholeSegment() throws {
        let calendar = try calendar("Asia/Shanghai")
        let base = try at(calendar, 2026, 7, 4, 10)
        let moments = (0..<100).map { index in
            moment("m\(index)", base.addingTimeInterval(Double(index) * 60))
        }
        let sampled = AutoPrintPlanner.sample(moments)
        #expect(sampled.count == 30)
        #expect(sampled.first == moments.first)
        #expect(sampled.last == moments.last)
        #expect(Set(sampled.map(\.id)).count == 30)
        #expect(zip(sampled, sampled.dropFirst()).allSatisfy { $0.capturedAt < $1.capturedAt })
        let small = Array(moments.prefix(30))
        #expect(AutoPrintPlanner.sample(small) == small)
    }

    @Test func ignoredSegmentsDropOutAndShortSegmentsDoNotBorrowFromOthers() throws {
        let calendar = try calendar("Asia/Shanghai")
        let now = try at(calendar, 2026, 7, 4, 20)
        let settings = AutoPrintSettings(scope: .recent, enabledAt: try at(calendar, 2026, 7, 4, 8))
        let assets: [AutoPrintAsset] = [
            .init(id: "d1", capturedAt: try at(calendar, 2026, 7, 4, 18, 30)),
            .init(id: "d2", capturedAt: try at(calendar, 2026, 7, 4, 18, 40)),
            .init(id: "a1", capturedAt: try at(calendar, 2026, 7, 4, 14)),
            .init(id: "a2", capturedAt: try at(calendar, 2026, 7, 4, 14, 10)),
            .init(id: "a3", capturedAt: try at(calendar, 2026, 7, 4, 14, 20))
        ]
        let plan = AutoPrintPlanner.plan(assets: assets, settings: settings, now: now, calendar: calendar)
        #expect(plan.quietUntil == nil)
        #expect(plan.segments.map { $0.moments.map(\.id) } == [["d1", "d2"], ["a1", "a2", "a3"]])
        let dinnerIDs = Set(plan.segments[0].moments.map(\.id))
        let afternoonIDs = Set(plan.segments[1].moments.map(\.id))
        #expect(!AutoPrintPlanner.usable(plan.segments[0], verified: dinnerIDs))
        #expect(AutoPrintPlanner.usable(plan.segments[1], verified: afternoonIDs))
        #expect(!AutoPrintPlanner.usable(plan.segments[1], verified: ["a1", "a2"]))

        let ignored = AutoPrintInterval(start: try at(calendar, 2026, 7, 4, 14),
                                        end: try at(calendar, 2026, 7, 4, 14, 20))
        let filtered = AutoPrintPlanner.plan(assets: assets, settings: settings, now: now,
                                              calendar: calendar, ignored: [ignored])
        #expect(filtered.segments.map { $0.moments.map(\.id) } == [["d1", "d2"]])
        let touching = AutoPrintInterval(start: try at(calendar, 2026, 7, 4, 14, 20),
                                         end: try at(calendar, 2026, 7, 4, 14, 20))
        let after = AutoPrintInterval(start: try at(calendar, 2026, 7, 4, 14, 21),
                                      end: try at(calendar, 2026, 7, 4, 14, 30))
        #expect(touching.overlaps(ignored))
        #expect(!after.overlaps(ignored))
    }

    @Test func captureDatesGroupIntoTheSameManualSegments() throws {
        let calendar = try calendar("Asia/Shanghai")
        let dates = [
            try at(calendar, 2026, 7, 4, 14),
            try at(calendar, 2026, 7, 4, 14, 10),
            try at(calendar, 2026, 7, 4, 14, 20),
            try at(calendar, 2026, 7, 4, 18, 30),
            try at(calendar, 2026, 7, 4, 18, 40)
        ]
        let segments = AutoPrintPlanner.segments(from: dates, calendar: calendar)
        #expect(segments.count == 2)
        let afternoon = AutoPrintInterval(start: try at(calendar, 2026, 7, 4, 14),
                                          end: try at(calendar, 2026, 7, 4, 14, 20))
        #expect(segments[1].interval == afternoon)
        #expect(segments[0].moments.count == 2)
    }

    @Test func savedOutputsAreExcludedFromEligibleMaterial() throws {
        let calendar = try calendar("Asia/Shanghai")
        let now = try at(calendar, 2026, 7, 4, 20)
        let settings = AutoPrintSettings(scope: .recent, enabledAt: try at(calendar, 2026, 7, 4, 8))
        let assets: [AutoPrintAsset] = [
            .init(id: "own", capturedAt: try at(calendar, 2026, 7, 4, 18)),
            .init(id: "p1", capturedAt: try at(calendar, 2026, 7, 4, 15)),
            .init(id: "p2", capturedAt: try at(calendar, 2026, 7, 4, 15, 10)),
            .init(id: "p3", capturedAt: try at(calendar, 2026, 7, 4, 15, 20))
        ]
        let eligible = AutoPrintPlanner.eligible(assets, settings: settings, now: now,
                                                  calendar: calendar, excluding: ["own"])
        #expect(eligible.map(\.id) == ["p1", "p2", "p3"])
        let plan = AutoPrintPlanner.plan(assets: assets, settings: settings, now: now,
                                          calendar: calendar, excluding: ["own"])
        #expect(plan.segments.count == 1)
        #expect(plan.segments[0].moments.map(\.id) == ["p1", "p2", "p3"])
    }

    @Test func pruneClearsStaleCandidatesIgnoresAndOwnedOutputs() throws {
        let calendar = try calendar("Asia/Shanghai")
        let enabled = try at(calendar, 2026, 7, 2, 8)
        let settings = AutoPrintSettings(scope: .recent, enabledAt: enabled)
        let moments = [
            moment("c1", try at(calendar, 2026, 7, 3, 22, 40)),
            moment("c2", try at(calendar, 2026, 7, 3, 22, 50)),
            moment("c3", try at(calendar, 2026, 7, 3, 23))
        ]
        let candidate = AutoPrintCandidate(
            moments: moments,
            segment: AutoPrintInterval(start: moments[0].capturedAt, end: moments[2].capturedAt),
            shownAt: try at(calendar, 2026, 7, 3, 23, 50)
        )
        let ignored = AutoPrintInterval(start: try at(calendar, 2026, 7, 3, 14),
                                        end: try at(calendar, 2026, 7, 3, 14, 30))
        let state = AutoPrintState(settings: settings, candidate: candidate, ignored: [ignored],
                                   ownOutputs: [
                                    .init(id: "old", savedAt: try at(calendar, 2026, 7, 2, 12)),
                                    .init(id: "kept", savedAt: try at(calendar, 2026, 7, 3, 20)),
                                    .init(id: "today", savedAt: try at(calendar, 2026, 7, 4, 7))
                                   ])

        let first = AutoPrintPlanner.prune(state, now: try at(calendar, 2026, 7, 4, 8), calendar: calendar)
        #expect(first.candidate == candidate)
        #expect(first.ignored == [ignored])
        #expect(first.ownOutputs.map(\.id) == ["kept", "today"])

        let nextDay = AutoPrintPlanner.prune(first, now: try at(calendar, 2026, 7, 5, 8), calendar: calendar)
        #expect(nextDay.candidate == nil)
        #expect(nextDay.ignored.isEmpty)
        #expect(nextDay.ownOutputs.map(\.id) == ["today"])

        let afterRange = AutoPrintPlanner.prune(nextDay, now: try at(calendar, 2026, 7, 6, 0, 1), calendar: calendar)
        #expect(afterRange.candidate == nil)
        #expect(afterRange.ignored.isEmpty)
        #expect(afterRange.ownOutputs.isEmpty)

        var off = first
        off.settings = AutoPrintSettings(invitationSeen: true)
        let cleaned = AutoPrintPlanner.prune(off, now: try at(calendar, 2026, 7, 4, 8), calendar: calendar)
        #expect(cleaned.candidate == nil)
        #expect(cleaned.ignored.isEmpty)
        #expect(cleaned.ownOutputs.isEmpty)
        #expect(cleaned.settings.invitationSeen)
    }
}
