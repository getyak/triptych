import ActivityKit
import LiveActivityKit
import SwiftUI
import WidgetKit

@main
struct TriptychActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: Development.self) { context in
            VStack(alignment: .leading) {
                Text(context.state.phase.label)
                ProgressView(value: Double(context.state.percent), total: 100)
            }.padding().activityBackgroundTint(.black).foregroundStyle(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Image(systemName: "livephoto") }
                DynamicIslandExpandedRegion(.trailing) { percent(context.state) }
                DynamicIslandExpandedRegion(.bottom) {
                    ProgressView(value: Double(context.state.percent), total: 100) {
                        Text(context.state.phase.label)
                    }
                }
            } compactLeading: {
                Image(systemName: "livephoto")
            } compactTrailing: {
                percent(context.state)
            } minimal: {
                Image(systemName: context.state.phase == .ready ? "checkmark" : "livephoto")
            }
        }
    }

    private func percent(_ state: Development.ContentState) -> some View {
        Text("\(state.percent)%").monospacedDigit().accessibilityLabel("\(state.phase.label) \(state.percent)%")
    }
}

private extension Development.Phase {
    var label: String {
        switch self {
        case .preparing: "准备原片"
        case .selecting: "选片中"
        case .aligning: "对齐动作"
        case .printing: "显影中"
        case .ready: "作品已就绪"
        case .paused: "已暂停"
        case .failed: "需要查看"
        }
    }
}
