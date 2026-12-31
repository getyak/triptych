import ActivityKit
import LiveActivityKit
import SwiftUI
import WidgetKit

private let amber = Color(red: 1, green: 196 / 255, blue: 123 / 255)

@main
struct TriptychActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: Development.self) { context in
            let state = visible(context)
            HStack(spacing: 16) {
                Strip(state: state).frame(width: 34, height: 50)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Triptych").font(.system(.title3, design: .serif))
                        Spacer()
                        percent(state)
                    }
                    Text(state.phase.label).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(18)
            .activityBackgroundTint(Color(white: 0.045)).activitySystemActionForegroundColor(amber)
            .foregroundStyle(.white)
        } dynamicIsland: { context in
            let state = visible(context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack {
                        Strip(state: state).frame(width: 15, height: 22)
                        Text("Triptych").font(.system(.headline, design: .serif))
                    }
                }
                DynamicIslandExpandedRegion(.trailing) { percent(state) }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(state.phase.label).font(.subheadline)
                        ProgressView(value: Double(state.percent), total: 100).tint(amber)
                    }.padding(.horizontal, 6)
                }
            } compactLeading: {
                Strip(state: state).frame(width: 13, height: 19)
            } compactTrailing: {
                percent(state)
            } minimal: {
                Strip(state: state).frame(width: 12, height: 18)
            }
            .keylineTint(amber)
        }
    }

    private func visible(_ context: ActivityViewContext<Development>) -> Development.ContentState {
        if context.isStale && context.state.phase != .ready {
            return .init(phase: .paused, percent: context.state.percent)
        }
        return context.state
    }

    private func percent(_ state: Development.ContentState) -> some View {
        Group {
            switch state.phase {
            case .ready: Image(systemName: "checkmark")
            case .paused: Image(systemName: "pause.fill")
            case .failed: Image(systemName: "exclamationmark.circle")
            default:
                Text("\(state.percent)%").font(.caption.monospacedDigit().weight(.medium))
                    .contentTransition(.numericText(value: Double(state.percent)))
            }
        }
        .foregroundStyle(amber)
        .accessibilityLabel("\(state.phase.label) \(state.percent)%")
    }
}

/// Develop from the first strip down. There are never thumbnails on the lock screen.
private struct Strip: View {
    let state: Development.ContentState
    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<3) { i in
                GeometryReader { proxy in
                    let amount = min(1, max(0, Double(state.percent) * 0.03 - Double(i)))
                    RoundedRectangle(cornerRadius: proxy.size.width * 0.08)
                        .fill(amber.opacity(0.22))
                        .overlay(alignment: .top) {
                            Rectangle().fill(amber).frame(height: proxy.size.height * 0.82 * amount)
                        }
                        .frame(height: proxy.size.height * 0.82)
                        .clipShape(RoundedRectangle(cornerRadius: proxy.size.width * 0.08))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.phase.label)
    }
}

private extension Development.Phase {
    var label: String {
        switch self {
        case .preparing: "准备原片"
        case .selecting: "挑选瞬间"
        case .aligning: "对齐动作"
        case .printing: "正在显影"
        case .ready: "作品已就绪"
        case .paused: "已暂停，打开继续"
        case .failed: "需要查看"
        }
    }
}
