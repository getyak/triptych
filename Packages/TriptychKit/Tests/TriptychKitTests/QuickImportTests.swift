import Foundation
import Testing
@testable import MediaEngine

struct QuickImportTests {
    @Test func datesRespectLocalMidnightAndClockChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 21)))
        let today = try #require(QuickScope.today.interval(at: now, calendar: calendar))
        let week = try #require(QuickScope.week.interval(at: now, calendar: calendar))
        #expect(today.start == calendar.startOfDay(for: now))
        #expect(week.end == today.end)
        #expect(week.duration == (7 * 24 - 1) * 3600)
        #expect(QuickScope.favorites.interval(at: now, calendar: calendar) == nil)
    }

    @Test func skipsStillBrokenAndDuplicateItemsInOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ImportStore(root: root)
        let report = try await store.collect(count: 8, layout: .hero) { _, source, slot, folder in
            if source == 1 { throw IntakeError.stillOnly }
            let ext = source == 2 ? "heic" : "jpg"
            try Data([UInt8(source)]).write(to: folder.appending(path: "\(slot).\(ext)"))
            try Data([UInt8(source)]).write(to: folder.appending(path: "\(slot).mov"))
            switch source {
            case 2: throw IntakeError.incomplete
            case 4: throw IntakeError.shortVideo(position: 5)
            case 5: throw IntakeError.unavailable
            default: return IntakeFrame(identifier: source == 6 ? "0" : "\(source)", stillType: .jpg)
            }
        }
        #expect(report.count == 3)
        #expect(report.skipped == 5)
        let roll = try #require(try await store.claim(id: report.id))
        #expect(roll.initialLayout == .hero)
        #expect(roll.pairs.map(\.identifier) == ["0", "3", "7"])
        let directory = try #require(roll.pairs.first?.movie.deletingLastPathComponent())
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 6)
        #expect(try Data(contentsOf: roll.pairs[2].movie) == Data([7]))
    }

    @Test func partialResultsCanOnlySuggestInputsForASecondAttempt() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ImportStore(root: root)
        do {
            _ = try await store.collect(count: 4) { _, i, _, _ in
                if i == 0 { throw IntakeError.stillOnly }
                if i == 2 { throw IntakeError.unreadableVideo(position: 3) }
                return IntakeFrame(identifier: "\(i)", stillType: .jpg)
            }
            Issue.record("Incomplete roll was committed")
        } catch let shortage as IntakeShortfall {
            #expect(shortage.retained == [1, 3])
            #expect(shortage.needed == 1)
        }
        #expect(try await store.pending().isEmpty)
    }

    @Test func allShortClipsLeaveNothingToSupplementOrPublish() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ImportStore(root: root)
        do {
            _ = try await store.collect(count: 3) { _, i, _, _ in
                throw IntakeError.shortVideo(position: i + 1)
            }
            Issue.record("Short clips must not publish a roll")
        } catch let shortage as IntakeShortfall {
            #expect(shortage.retained.isEmpty)
            #expect(shortage.needed == 3)
            #expect(IntakeSupplement([0, 1, 2], shortage: shortage) == nil)
        }
        #expect(try await store.pending().isEmpty)
    }

    @Test func neverSkipStorageErrorsOrCancellationEvenWithThreePairs() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ImportStore(root: root)
        for issue in [IntakeError.storage, .lostLease, .count(31)] {
            await #expect(throws: issue) {
                try await store.collect(count: 4) { _, i, _, _ in
                    if i == 3 { throw issue }
                    return IntakeFrame(identifier: "\(i)", stillType: .jpg)
                }
            }
        }
        await #expect(throws: CancellationError.self) {
            try await store.collect(count: 3) { _, _, _, _ in throw CancellationError() }
        }
        await #expect(throws: IntakeError.count(31)) {
            try await store.collect(count: 31) { _, _, _, _ in throw IntakeError.storage }
        }
        #expect(try await store.pending().isEmpty)
    }
}
