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
