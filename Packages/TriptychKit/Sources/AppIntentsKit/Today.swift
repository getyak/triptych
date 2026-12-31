import AppIntents
import Foundation
import MediaEngine

public enum Submission: Sendable, Equatable {
    case queued(UUID), insufficientMedia, needsForeground, alreadySubmitted
}

public protocol TodaySubmitting: Actor {
    func submit(day: DateInterval, source: EntryPoint) async throws -> Submission
}

/// The app owns the concrete intent and the dependency registration.
public struct DarkroomIntents: AppIntentsPackage {
    public init() {}
}
