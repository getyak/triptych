import Foundation
import MediaEngine
import Testing

@Suite struct DraftSummaryTests {
    private func printSession() throws -> PrintSession {
        try PrintSession(order: [.triptych: [0, 1, 2], .hero: [3, 1, 0],
                                 .best: [2], .contact: [0, 1, 2, 3]], count: 5)
    }

    @Test func captionUsesTheActiveLayoutAndTheImportCount() throws {
        var session = try printSession()
        session.setMood(.clear)
        session.select(.best)
        session.setMood(.night)
        let data = try JSONEncoder().encode(session)
        var reopened = try JSONDecoder().decode(PrintSession.self, from: data)
        let summary = try #require(reopened.summary)
        #expect(summary.count == 5)
        #expect(summary.layout == .best)
        #expect(summary.mood == .night)
        #expect(reopened == session)
        reopened.select(.triptych)
        #expect(reopened.summary?.mood == .clear)
        #expect(reopened.summary?.layout == .triptych)
        reopened.undo()
        #expect(reopened.summary?.mood == .automatic)
    }

    @Test func noCaptionForAnInvalidStoredSelection() throws {
        let data = try JSONEncoder().encode(printSession())
        var encoded = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var current = try #require(encoded["current"] as? [String: Any])
        current["indices"] = [1, 1, 0]
        encoded["current"] = current
        let broken = try JSONDecoder().decode(PrintSession.self, from: JSONSerialization.data(withJSONObject: encoded))
        #expect(broken.summary == nil)
        #expect(!broken.isValid(durations: Array(repeating: 3, count: 5)))
    }

    @Test func metadataDoesNotReplaceDurationValidation() throws {
        var session = try printSession()
        session.setPeak(2.0, slot: 0, duration: 3.1)
        #expect(session.summary != nil)
        #expect(!session.isValid(durations: [2.0, 3, 3, 3, 3]))
        #expect(!session.isValid(durations: [3, 3, 3]))
        #expect(session.isValid(durations: [3, 3, 3, 3, 3]))
    }
}
