import Foundation
import Testing
import MediaEngine

private func darkroom() throws -> PrintSession {
    try PrintSession(order: [.triptych: [0,1,2], .hero: [1,0,2], .best: [1], .contact: [0,1,2,3]], count: 4)
}

@Test func oneSwipeIsOneUndoEvenAfterReopening() throws {
    var session = try darkroom()
    session.setPeak(1.5, slot: 1, duration: 3)
    let origin = session
    for mood in [Mood.clear, .night, .analog, .night, .monochrome] {
        session.setMood(mood, startingAt: origin)
        #expect(session.current.mood == mood)
        #expect(session.undoKind == .mood)
    }
    session = try JSONDecoder().decode(PrintSession.self, from: JSONEncoder().encode(session))
    session.undo()
    #expect(session == origin)
    #expect(session.undoKind == .frame)
    #expect(session.undoFrameSlot == 1)
}

@Test func returningToTheStartingDetentLeavesNoHistoryEvenAtCapacity() throws {
    var session = try darkroom()
    for _ in 0..<30 { session.toggleMute() }
    let origin = session
    session.setMood(.night, startingAt: origin)
    session.setMood(.automatic, startingAt: origin)
    #expect(session == origin)
    for _ in 0..<30 { session.undo() }
    #expect(!session.canUndo)
    #expect(!session.current.muted)
}

@Test func distinctTouchesKeepSeparateStepsAndStaleSwipesCannotCrossEdits() throws {
    var session = try darkroom()
    let first = session
    session.setMood(.night, startingAt: first)
    let second = session
    session.setMood(.clear, startingAt: second)
    session.setMood(.analog, startingAt: first)
    #expect(session.current.mood == .clear)
    session.undo()
    #expect(session == second)
    session.toggleMute()
    let muted = session
    session.setMood(.analog, startingAt: second)
    #expect(session == muted)
    session.select(.hero)
    let hero = session
    session.setMood(.monochrome, startingAt: muted)
    #expect(session == hero)
    session.select(.triptych)
    session.undo()
    session.undo()
    #expect(session.current == first.current)
    #expect(!session.canUndo)
}

@Test func undoTimeBelongsOnlyToTheChangedSlot() throws {
    var session = try darkroom()
    #expect(session.undoFrameSlot == nil)
    session.setPeak(1.5, slot: 1, duration: 3)
    session.setPeak(1.6, slot: 2, duration: 3)
    #expect(session.undoFrameSlot == 2)
    session.setPeak(nil, slot: 1, duration: 3)
    #expect(session.undoFrameSlot == 1)
    session.toggleMute()
    #expect(session.undoFrameSlot == nil)
    session.undo()
    _ = session.replace(slot: 2, alternatives: [3])
    #expect(session.undoFrameSlot == nil)
    session.undo()
    session.undo()
    #expect(session.undoFrameSlot == 2)
    session.select(.hero)
    #expect(session.undoFrameSlot == nil)
}
