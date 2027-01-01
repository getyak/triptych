import Foundation
import Testing
import MediaEngine

@Test func changesAreLocalAndReversible() throws {
    var session = try PrintSession(order: [.triptych: [0,1,2], .hero: [1,0,2], .best: [1], .contact: [0,1,2,3]], count: 4)
    let original = session.current
    let invalid = session.replace(slot: 0, alternatives: [1, 2, 0, 8])
    #expect(!invalid)
    let changed = session.replace(slot: 0, alternatives: [1, 3])
    #expect(changed)
    #expect(session.current.indices == [3,1,2])
    session.setMood(.night)
    session.setPeak(1.47, slot: 1, duration: 3)
    session.setPeak(.infinity, slot: 1, duration: 3)
    session.setPeak(3, slot: 1, duration: 3)
    #expect(session.current.peaks == [1: 1.47])
    session.select(.hero)
    #expect(session.current.mood == .automatic && !session.canUndo)
    session.select(.contact)
    let swapped = session.replace(slot: 0, alternatives: [2])
    #expect(swapped)
    #expect(session.current.indices == [2,1,0,3])
    session.undo()
    #expect(session.current.indices == [0,1,2,3])
    session.select(.triptych)
    #expect(session.current.mood == .night)
    let snapshot = try JSONEncoder().encode(session)
    session = try JSONDecoder().decode(PrintSession.self, from: snapshot)
    #expect(session.isValid(durations: [3,3,3,3]))
    #expect(!session.isValid(durations: [3,3,3]))
    for _ in 0..<3 { session.undo() }
    #expect(session.current == original)
    #expect(!session.canUndo)
}

@Test func undoDescribesTheLastRealEditInThisLayoutAfterReopening() throws {
    var session = try PrintSession(order: [.triptych: [0,1,2], .hero: [1,0,2],
                                           .best: [1], .contact: [0,1,2,3]], count: 4)
    #expect(session.undoKind == nil)
    _ = session.replace(slot: 1, alternatives: [3])
    session.setMood(.night)
    session.setPeak(1.4, slot: 1, duration: 3)
    session.toggleMute()
    session = try JSONDecoder().decode(PrintSession.self, from: JSONEncoder().encode(session))
    session.select(.hero)
    #expect(session.undoKind == nil)
    session.select(.triptych)
    for step in [PrintSession.UndoKind.sound, .frame, .mood, .replacement] {
        #expect(session.undoKind == step)
        session.undo()
    }
    #expect(session.undoKind == nil)
}

@Test func cannotStartWithInvalidChoices() {
    #expect(throws: ImportFailure.self) {
        try PrintSession(order: [.triptych: [0,1,1]], count: 3)
    }
}

@Test func layoutIndicatorsUseTheLastArrangementWithoutChangingHistory() throws {
    var session = try PrintSession(order: [.triptych: [0,1,2], .hero: [1,0,2],
                                           .best: [1], .contact: [0,1,2,3]], count: 4)
    let replaced = session.replace(slot: 0, alternatives: [3])
    #expect(replaced)
    let revised = session.current
    session.select(.contact)
    let exchanged = session.replace(slot: 0, alternatives: [2])
    #expect(exchanged)
    session = try JSONDecoder().decode(PrintSession.self, from: JSONEncoder().encode(session))
    #expect(session.edit(for: .triptych) == revised)
    #expect(session.edit(for: .hero)?.indices == [1,0,2])
    #expect(session.edit(for: .contact)?.indices == [2,1,0,3])
    #expect(session.current.layout == .contact)
    #expect(session.undoKind == .replacement)
    session.undo()
    #expect(session.edit(for: .contact)?.indices == [0,1,2,3])
    #expect(session.edit(for: .triptych) == revised)
}
