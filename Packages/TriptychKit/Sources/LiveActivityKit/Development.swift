import Foundation
#if os(iOS)
import ActivityKit
#endif

public struct Development: Sendable {
    public let id: UUID
    public init(id: UUID) { self.id = id }

    public enum Phase: String, Codable, Hashable, Sendable {
        case preparing, selecting, aligning, printing, ready, paused, failed
    }

    public struct ContentState: Codable, Hashable, Sendable {
        public let phase: Phase
        public let percent: Int

        public init(phase: Phase, percent: Int) {
            self.phase = phase
            self.percent = phase == .ready ? 100 : min(99, max(0, percent))
        }
    }
}

#if os(iOS)
extension Development: ActivityAttributes {}
#endif

public protocol ProgressPublishing: Actor {
    func start(_ job: Development) async throws
    func publish(_ state: Development.ContentState, id: UUID) async
    func end(_ state: Development.ContentState, id: UUID) async
}
