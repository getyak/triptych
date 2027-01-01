import Foundation
import Testing
@testable import MediaEngine

private func withInbox(body: (URL) async throws -> Void) async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try await body(root)
}

private func populate(_ store: ImportStore, count: Int = 3) async throws -> URL {
    let directory = try await store.begin()
    for i in 0..<count {
        for suffix in ["heic", "mov"] {
            try Data([1, 2, 3]).write(to: directory.appending(path: "\(i).\(suffix)"))
        }
    }
    return directory
}

private let intake = (0..<3).map { IntakeFrame(identifier: "mock-\($0)", stillType: .heic) }

@Test func intakeIsAtomicAndLeaseIsExclusive() async throws {
    try await withInbox { root in
        let writer = ImportStore(root: root)
        let reader = ImportStore(root: root)
        let batch = try await populate(writer)
        #expect(try await reader.claim() == nil)
        try await writer.commit(batch, frames: intake)
        async let a = reader.claim()
        async let b = writer.claim()
        let results = try await [a, b].compactMap { $0 }
        #expect(results.count == 1)
        let roll = try #require(results.first)
        #expect(roll.pairs.map(\.identifier) == intake.map(\.identifier))
        try await reader.release(roll, discard: false)
        let renewed = try #require(try await reader.claim())
        await #expect(throws: IntakeError.lostLease) {
            try await reader.release(roll, discard: true)
        }
        #expect(FileManager.default.fileExists(atPath: renewed.pairs[0].movie.path))
        try await reader.release(renewed, discard: true)
        #expect(!FileManager.default.fileExists(atPath: batch.path))
        #expect(try await reader.claim() == nil)
    }
}

@Test func interruptedAppRecoversWithoutGivingTheOldWorkerOwnership() async throws {
    try await withInbox { root in
        let old = ImportStore(root: root, process: UUID())
        let new = ImportStore(root: root, process: UUID())
        let batch = try await populate(old)
        try await old.commit(batch, frames: intake)
        let previous = try #require(try await old.claim())
        let current = try #require(try await new.claim())
        await #expect(throws: IntakeError.lostLease) {
            try await old.release(previous, discard: true)
        }
        #expect(previous.pairs[0].movie == current.pairs[0].movie)
        try await new.release(current, discard: true)
    }
}

@Test func rejectIncompleteBatchAndLinks() async throws {
    try await withInbox { root in
        let store = ImportStore(root: root)
        let batch = try await populate(store, count: 2)
        await #expect(throws: IntakeError.count(2)) {
            try await store.commit(batch, frames: Array(intake.prefix(2)))
        }
        await #expect(throws: IntakeError.duplicate) {
            try await store.commit(batch, frames: intake + [intake[0]])
        }
        await #expect(throws: IntakeError.incomplete) {
            try await store.commit(batch, frames: intake)
        }
        try Data([1]).write(to: batch.appending(path: "2.heic"))
        try FileManager.default.createSymbolicLink(at: batch.appending(path: "2.mov"),
                                                  withDestinationURL: batch.appending(path: "1.mov"))
        await #expect(throws: IntakeError.incomplete) {
            try await store.commit(batch, frames: intake)
        }
        #expect(try await store.claim() == nil)
    }
}

@Test func damagedRollDoesNotBlockAnIntactSuccessor() async throws {
    try await withInbox { root in
        let store = ImportStore(root: root)
        let first = try await populate(store)
        try await store.commit(first, frames: intake)
        let second = try await populate(store)
        try await store.commit(second, frames: intake)
        try Data().write(to: first.appending(path: "0.mov"))
        await #expect(throws: IntakeError.incomplete) { try await store.claim() }
        let next = try #require(try await store.claim())
        #expect(next.pairs.first?.still.deletingLastPathComponent().lastPathComponent == second.lastPathComponent)
    }
}

@Test func abandonedAndCancelledIntakeNeverPublish() async throws {
    try await withInbox { root in
        let store = ImportStore(root: root)
        let batch = try await populate(store)
        let work = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await store.commit(batch, frames: intake)
        }
        await #expect(throws: CancellationError.self) { try await work.value }
        #expect(try await store.claim() == nil)
        try await store.abandon(batch)
        #expect(!FileManager.default.fileExists(atPath: batch.path))
        #expect(try await store.claim() == nil)
    }
}

@Test func staleStagingIsPurgedButPublishedMediaSurvives() async throws {
    try await withInbox { root in
        let store = ImportStore(root: root)
        let first = try await populate(store)
        let second = try await populate(store)
        try await store.commit(second, frames: intake)
        try ImportLedger(directory: root).run("UPDATE rolls SET created=0")
        let next = try #require(try await store.claim())
        #expect(!FileManager.default.fileExists(atPath: first.path))
        #expect(FileManager.default.fileExists(atPath: second.path))
        try await store.release(next, discard: true)
    }
}

@Test func switchRollsWithoutDiscardingTheCurrentDraft() async throws {
    try await withInbox { root in
        let inbox = ImportStore(root: root)
        let peer = ImportStore(root: root)
        let first = try await populate(inbox)
        try await inbox.commit(first, frames: intake)
        let a = try #require(try await inbox.claim())
        let second = try await populate(inbox)
        let third = try await populate(inbox)
        let staging = try await populate(inbox)
        let bID = try #require(UUID(uuidString: second.lastPathComponent))
        let cID = try #require(UUID(uuidString: third.lastPathComponent))
        let stagingID = try #require(UUID(uuidString: staging.lastPathComponent))
        try await inbox.commit(third, frames: intake)
        try await inbox.commit(second, frames: intake)
        #expect(try await peer.pending() == [bID, cID])
        #expect(try await peer.claim(id: a.id) == nil)
        #expect(try await peer.claim(id: stagingID) == nil)
        #expect(try await peer.claim(id: UUID()) == nil)

        try await inbox.release(a, discard: false)
        #expect(try await peer.pending() == [a.id, bID, cID])
        async let one = inbox.claim(id: cID)
        async let two = peer.claim(id: cID)
        let selected = try await [one, two].compactMap { $0 }
        #expect(selected.map(\.id) == [cID])
        #expect(try await inbox.pending() == [a.id, bID])
        let restored = try #require(try await inbox.claim(id: a.id))
        #expect(restored.pairs[0].movie == a.pairs[0].movie)
        await #expect(throws: IntakeError.lostLease) {
            try await inbox.release(a, discard: true)
        }
        #expect(try await peer.claim()?.id == bID)
        #expect(try await peer.pending().isEmpty)
    }
}

@Test func targetPriorLaunchAndIgnoreMalformedIDs() async throws {
    try await withInbox { root in
        let previous = ImportStore(root: root, process: UUID())
        let batch = try await populate(previous)
        try await previous.commit(batch, frames: intake)
        let stale = try #require(try await previous.claim())
        let current = ImportStore(root: root)
        try ImportLedger(directory: root).run("""
            INSERT INTO rolls(id,state,manifest) VALUES ('../invalid','queued','{}')
            """)
        #expect(try await current.pending() == [stale.id])
        let recovered = try #require(try await current.claim(id: stale.id))
        #expect(recovered.id == stale.id)
        #expect(try await current.pending().isEmpty)
        await #expect(throws: IntakeError.lostLease) {
            try await previous.release(stale, discard: true)
        }
        try await current.release(recovered, discard: true)
        #expect(try await current.claim(id: stale.id) == nil)
        await #expect(throws: IntakeError.incomplete) { try await current.claim() }
    }
}

@Test func committedPickerRollIsSelectedEvenWhenSharesArriveAndRecoversAfterRestart() async throws {
    try await withInbox { root in
        let inbox = ImportStore(root: root)
        let share = ImportStore(root: root)
        let original = try await inbox.commit(populate(inbox), frames: intake)
        let active = try #require(try await inbox.claim(id: original))
        let queued = try await share.commit(populate(share), frames: intake)
        let chosen = try await inbox.commit(populate(inbox), frames: intake)
        let latest = try await share.commit(populate(share), frames: intake)
        let next = try await inbox.switchRoll(from: active, to: chosen)
        #expect(next.id == chosen)
        #expect(try await inbox.pending() == [original, queued, latest])
        #expect(FileManager.default.fileExists(atPath: active.pairs[0].movie.path))
        let relaunched = ImportStore(root: root, process: UUID())
        let resumed = try #require(try await relaunched.claim())
        #expect(resumed.id == chosen)
        let previous = try await relaunched.switchRoll(from: resumed, to: original)
        #expect(previous.pairs[0].movie == active.pairs[0].movie)
        #expect(try await relaunched.pending() == [queued, chosen, latest])
    }
}

@Test func badOrMissingSelectionDoesNotReleaseAnOpenDraft() async throws {
    try await withInbox { root in
        let inbox = ImportStore(root: root)
        let id = try await inbox.commit(populate(inbox), frames: intake)
        let active = try #require(try await inbox.claim(id: id))
        let next = try await populate(inbox)
        let other = try #require(UUID(uuidString: next.lastPathComponent))
        await #expect(throws: IntakeError.lostLease) {
            _ = try await inbox.switchRoll(from: active, to: other)
        }
        _ = try await inbox.commit(next, frames: intake)
        try Data().write(to: next.appending(path: "0.mov"))
        await #expect(throws: IntakeError.incomplete) {
            _ = try await inbox.switchRoll(from: active, to: other)
        }
        #expect(try await inbox.pending() == [other])
        try await inbox.release(active, discard: false)
        #expect(try await inbox.pending() == [id, other])
    }
}

@Test func staleOrCancelledSwitchDoesNotStealChosenRoll() async throws {
    try await withInbox { root in
        let inbox = ImportStore(root: root)
        let id = try await inbox.commit(populate(inbox), frames: intake)
        let obsolete = try #require(try await inbox.claim(id: id))
        try await inbox.release(obsolete, discard: false)
        let active = try #require(try await inbox.claim(id: id))
        let next = try await inbox.commit(populate(inbox), frames: intake)
        await #expect(throws: IntakeError.lostLease) {
            _ = try await inbox.switchRoll(from: obsolete, to: next)
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await inbox.switchRoll(from: active, to: next)
        }
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        #expect(try await inbox.pending() == [next])
        let switched = try await inbox.switchRoll(from: active, to: next)
        #expect(switched.id == next)
        #expect(try await inbox.pending() == [id])
    }
}

@Test func damagedActiveDraftDoesNotOutrankAHealthyDraftAcrossRelaunches() async throws {
    try await withInbox { root in
        let initial = ImportStore(root: root, process: UUID())
        let first = try await initial.commit(populate(initial), frames: intake)
        let work = try #require(try await initial.claim(id: first))
        let broken = try await initial.commit(populate(initial), frames: intake)
        let current = try await initial.switchRoll(from: work, to: broken)
        let missingMovie = current.pairs[0].movie
        try Data().write(to: missingMovie)
        let reopened = ImportStore(root: root, process: UUID())
        await #expect(throws: IntakeError.incomplete) { try await reopened.claim() }
        #expect(try await reopened.pending() == [first])
        let later = ImportStore(root: root, process: UUID())
        let recovered = try #require(try await later.claim())
        #expect(recovered.id == first)
        let third = try await later.commit(populate(later), frames: intake)
        _ = try await later.switchRoll(from: recovered, to: third)
        let final = ImportStore(root: root, process: UUID())
        let last = try #require(try await final.claim())
        #expect(last.id == third)
        // A resource that was temporarily unreadable may be opened explicitly.
        try Data([1, 2, 3]).write(to: missingMovie)
        #expect(try await final.switchRoll(from: last, to: broken).id == broken)
    }
}

@Test func aNewSelectionAfterFailedRecoveryWinsTheNextColdStart() async throws {
    try await withInbox { root in
        let first = ImportStore(root: root, process: UUID())
        let healthy = try await first.commit(populate(first), frames: intake)
        let target = try await first.commit(populate(first), frames: intake)
        let broken = try #require(try await first.claim(id: target))
        try FileManager.default.removeItem(at: broken.pairs[1].still)
        let reopened = ImportStore(root: root, process: UUID())
        await #expect(throws: IntakeError.incomplete) { try await reopened.claim() }
        #expect(try await reopened.pending() == [healthy])
        let picked = try await reopened.commit(populate(reopened), frames: intake)
        #expect(try await reopened.claim(id: picked)?.id == picked)
        let last = ImportStore(root: root, process: UUID())
        #expect(try await last.claim()?.id == picked)
        #expect(try await last.pending() == [healthy, target])
    }
}

@Test func interruptedClaimKeepsTheLastHealthySelectionFirst() async throws {
    try await withInbox { root in
        let first = ImportStore(root: root, process: UUID())
        let waiting = try await first.commit(populate(first), frames: intake)
        let current = try await first.commit(populate(first), frames: intake)
        _ = try #require(try await first.claim(id: current))
        let db = try ImportLedger(directory: root)
        try db.run("""
            CREATE TRIGGER interrupt_claim BEFORE UPDATE OF state ON rolls
            WHEN NEW.state='claimed'
            BEGIN SELECT RAISE(ABORT, 'interrupted'); END
            """)
        let interrupted = ImportStore(root: root, process: UUID())
        await #expect(throws: IntakeError.storage) { try await interrupted.claim() }
        try db.run("DROP TRIGGER interrupt_claim")
        let recovered = ImportStore(root: root, process: UUID())
        #expect(try await recovered.claim()?.id == current)
        #expect(try await recovered.pending() == [waiting])
    }
}

@Test func remixAppendForksOnceAndDoesNotConsumeTheOriginalLease() async throws {
    try await withInbox { root in
        let store = ImportStore(root: root)
        let batch = try await populate(store)
        try await store.commit(batch, frames: intake)
        let previous = try #require(try await store.claim())
        let report = try await store.collect(count: 2, extending: previous, prepare: { _, pairs in
            #expect(pairs.map(\.identifier) == ["mock-0","mock-1","mock-2","fresh"])
        }) { _, source, slot, folder in
            for ext in ["jpg","mov"] {
                try Data([8]).write(to: folder.appending(path: "\(slot).\(ext)"))
            }
            return IntakeFrame(identifier: source == 0 ? "mock-1" : "fresh", stillType: .jpg)
        }
        #expect(report.skipped == 1 && report.count == 4)
        let added = try await store.switchRoll(from: previous, to: report.id)
        #expect(added.pairs.count == 4)
        await #expect(throws: IntakeError.lostLease) {
            _ = try await store.collect(count: 1, extending: previous) { _,_,_,_ in intake[0] }
        }
        await #expect(throws: IntakeError.duplicate) {
            _ = try await store.collect(count: 1, extending: added) { _,_,_,_ in intake[0] }
        }
        let prior = try await store.switchRoll(from: added, to: previous.id)
        #expect(prior.pairs.count == 3)
        #expect(try await store.pending() == [added.id])
    }
}

@Test func remixCancelledPublicationRemovesOnlyTheNewEditRecord() async throws {
    try await withInbox { root in
        let store = ImportStore(root: root)
        let batch = try await populate(store)
        try await store.commit(batch, frames: intake)
        let original = try #require(try await store.claim())
        let old = root.appending(path: original.id.uuidString + ".json")
        try Data([1]).write(to: old)
        await #expect(throws: CancellationError.self) {
            _ = try await store.collect(count: 1, extending: original, prepare: { id, _ in
                try Data([2]).write(to: root.appending(path: id.uuidString + ".json"))
                throw CancellationError()
            }, rollback: { id in
                try? FileManager.default.removeItem(at: root.appending(path: id.uuidString + ".json"))
            }) { _,_,slot,folder in
                for ext in ["mov","jpg"] {
                    try Data([3]).write(to: folder.appending(path: "\(slot).\(ext)"))
                }
                return IntakeFrame(identifier: "fourth", stillType: .jpg)
            }
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        #expect(names.filter { $0.hasSuffix(".json") } == [old.lastPathComponent])
        #expect(try await store.pending().isEmpty)
    }
}
