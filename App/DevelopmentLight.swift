import ActivityKit
import Foundation
import LiveActivityKit

@MainActor
final class DevelopmentLight {
    private var live: String?
    private var latest = Development.ContentState(phase: .preparing, percent: 0)
    private var lastUpdate: Task<Void, Never>?

    func reconcile() async {
        for old in Activity<Development>.activities where old.id != live {
            await old.end(nil, dismissalPolicy: .immediate)
        }
    }

    func start() {
        if let live, Activity<Development>.activities.contains(where: { $0.id == live }) { return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        latest = .init(phase: .preparing, percent: 0)
        live = try? Activity.request(attributes: Development(id: UUID()), content: content, pushType: nil).id
    }

    private var content: ActivityContent<Development.ContentState> {
        ActivityContent(state: latest, staleDate: Date().addingTimeInterval(90))
    }

    func advance(_ phase: Development.Phase, _ value: Int) {
        guard let live, latest.phase != phase || value >= latest.percent + 5 else { return }
        latest = .init(phase: phase, percent: value)
        let snapshot = content
        let previous = lastUpdate
        lastUpdate = Task {
            await previous?.value
            await Self.publish(live, snapshot, end: false)
        }
    }

    func pause() {
        advance(.paused, latest.percent)
    }

    func end(_ phase: Development.Phase) {
        guard let live else { return }
        self.live = nil
        latest = .init(phase: phase, percent: latest.percent)
        let snapshot = content
        let previous = lastUpdate
        lastUpdate = nil
        Task {
            await previous?.value
            await Self.publish(live, snapshot, end: true)
        }
    }

    private nonisolated static func publish(_ id: String, _ snapshot: ActivityContent<Development.ContentState>,
                                             end: Bool) async {
        guard let item = Activity<Development>.activities.first(where: { $0.id == id }) else { return }
        if end {
            let policy: ActivityUIDismissalPolicy = snapshot.state.phase == .ready
                ? .after(Date().addingTimeInterval(20)) : .immediate
            await item.end(snapshot, dismissalPolicy: policy)
        } else {
            await item.update(snapshot)
        }
    }
}
