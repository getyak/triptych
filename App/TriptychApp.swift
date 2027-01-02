import AppIntents
import AppIntentsKit
import DesignSystem
import MediaEngine
import SwiftUI

@main
struct TriptychApp: App {
    @State private var room = Room()
    var body: some Scene {
        WindowGroup { DarkroomView(room: room).preferredColorScheme(.dark) }
    }
}

struct DarkroomView: View {
    @Bindable var room: Room
    @Environment(\.scenePhase) private var phase
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ending = false

    var body: some View {
        ZStack {
            Darkroom.canvas.ignoresSafeArea()
            if room.atHome {
                StartView(room: room)
            } else if let edit = room.edit, room.preview != nil {
                ProofView(room: room, edit: edit, ending: $ending)
                    .transition(.opacity)
            } else if room.busy || room.failure != nil || room.closing || room.stopping || room.stopped {
                processing
            } else {
                StartView(room: room)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: room.preview != nil)
        .foregroundStyle(Darkroom.paper)
        .tint(Darkroom.amber)
        .task { if phase == .active { room.active() } }
        .onChange(of: phase) { _, new in
            switch new {
            case .active: room.active()
            case .background: room.background()
            default: room.playing = false
            }
        }
        .roomPrivacy()
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            room.suspend()
        }
        .sheet(item: $room.importRequest, onDismiss: room.pickerDismissed) { request in
            LiveImportPicker(request: request, completion: room.picked).preferredColorScheme(.dark).roomPrivacy()
        }
        .alert("液态暗房", isPresented: Binding(get: { room.alert != nil }, set: { if !$0 { room.alert = nil } })) {
            if room.offerSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("打开设置") { openURL(url) }
            }
            Button("好", role: .cancel) {}
        } message: { Text(room.alert ?? "") }
        .confirmationDialog("这组显影", isPresented: $ending, titleVisibility: .visible) {
            if !room.pending {
                Button("保留草稿，另选实况") { room.chooseNext() }
                Button("保留草稿，用今天的实况") { room.chooseNext(.today) }
                Button("保留草稿，回到首页") { room.returnHomeKeepingDraft() }
            }
            Button("移除本地草稿", role: .destructive) { room.finish() }
            Button("继续编辑", role: .cancel) {}
        } message: {
            if room.pending {
                Text("移除后将丢失本地调整和待确认的保存记录。相册里的照片不受影响。")
            } else {
                Text("另选或回到首页都会保留这组和所有调整。移除草稿会丢失未保存的调整，不影响相册。")
            }
        }
    }

    private var processing: some View {
        VStack(spacing: 20) {
            PrintMark().frame(width: 42, height: 64).foregroundStyle(Darkroom.amber)
            if room.stopping {
                Text("正在停止…").font(.title2.weight(.medium))
                ProgressView()
                Text("释放本轮解码与写入资源。").font(.footnote).foregroundStyle(Darkroom.paper.opacity(0.7))
            } else if room.stopped {
                if let issue = room.stopIssue {
                    Text("编辑记录尚未保存").font(.title2.weight(.medium))
                    Text(issue).font(.callout).multilineTextAlignment(.center)
                        .foregroundStyle(Darkroom.paper.opacity(0.8))
                    Text("暂离后编辑仍在内存中，请尽快回来重试；关闭 App 会丢失未保存的编辑。")
                        .font(.footnote).multilineTextAlignment(.center)
                        .foregroundStyle(Darkroom.paper.opacity(0.7))
                    if room.saving { ProgressView() }
                    Button("重试保存") { room.retrySaveStopped() }.buttonStyle(.glassProminent)
                        .foregroundStyle(.black)
                        .disabled(room.saving)
                        .accessibilityIdentifier("processing.retry-save")
                    Button("暂离首页") { room.leaveStopped(allowUnsaved: true) }.frame(minHeight: 44)
                        .disabled(room.saving)
                        .accessibilityIdentifier("processing.leave-unsaved")
                } else {
                    Text("已停止显影").font(.title2.weight(.medium))
                    Text("素材已保留。只在本机处理，原片不变；继续时会重做当前步骤。")
                        .font(.callout).multilineTextAlignment(.center)
                        .foregroundStyle(Darkroom.paper.opacity(0.8))
                    Button("继续显影") { room.resume() }.buttonStyle(.glassProminent)
                        .foregroundStyle(.black)
                        .accessibilityIdentifier("processing.resume")
                    Button("返回首页") { room.leaveStopped() }.frame(minHeight: 44)
                        .accessibilityIdentifier("processing.home")
                }
            } else if let failure = room.failure {
                Text(failure).multilineTextAlignment(.center)
                Button("重新显影") { room.resume() }.buttonStyle(.glassProminent)
                    .foregroundStyle(.black)
                if !room.pending, let undo = room.draft?.session.undoKind {
                    Button(undo.title) { room.undo() }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("recovery.undo")
                }
                if !room.queued.isEmpty {
                    QueueMenu(room: room)
                }
                Button("结束这组") { ending = true }.frame(minHeight: 44)
            } else {
                Text(room.closing ? "收起暗房" : room.progress < 10 ? "准备原片" : room.progress < 50 ? "挑选瞬间" : "正在显影")
                    .font(.title2.weight(.medium))
                if room.progress > 0 && !room.closing {
                    ProgressView(value: Double(room.progress), total: 100).frame(maxWidth: 200)
                    Text("\(room.progress)%").font(Darkroom.metadata)
                } else { ProgressView() }
                if !room.closing {
                    Button("停止显影") { room.stop() }
                        .buttonStyle(.glass)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("processing.stop")
                }
                Text("只在本机处理，原片不变").font(.footnote).foregroundStyle(Darkroom.paper.opacity(0.65))
            }
        }.padding(32)
    }
}

struct PrintMark: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let h = rect.height * 0.28
        for i in 0..<3 {
            path.addRoundedRect(in: CGRect(x: 0, y: CGFloat(i) * rect.height * 0.36,
                                          width: rect.width, height: h), cornerSize: CGSize(width: 1.2, height: 1.2))
        }
        return path
    }
}

struct OpenToday: AppIntent {
    static let title: LocalizedStringResource = "打开今日旅程"
    static var supportedModes: IntentModes { .foreground }

    func perform() async throws -> some IntentResult { .result() }
}

struct TriptychShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenToday(), phrases: ["打开 \(.applicationName) 的今日旅程"],
                    shortTitle: "今日旅程", systemImageName: "livephoto")
    }
}

extension View {
    func roomPrivacy() -> some View { modifier(PrivateSurface()) }
}

/// Each presented sheet has its own host above the root view's privacy cover.
private struct PrivateSurface: ViewModifier {
    @Environment(\.scenePhase) private var phase
    func body(content: Content) -> some View {
        content.overlay {
            if phase != .active {
                Darkroom.canvas.ignoresSafeArea()
                    .overlay { Image(systemName: "livephoto").font(.title).foregroundStyle(Darkroom.paper) }
                    .transition(.identity)
            }
        }
    }
}

private extension Room.RecentRoll {
    var state: String? { wasSaved.map { $0 ? "已保存" : "草稿" } }
    var title: String { "上一组 · \(count) 张" + (state.map { " · \($0)" } ?? "") }
    var spokenValue: String { "\(count) 张实况" + (state.map { "，\($0)" } ?? "") }
}

struct QueueMenu: View {
    let room: Room
    var compact = false
    @State private var choosing = false
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    private var useSheet: Bool { type.isAccessibilitySize || voiceOver || switchControl }
    private var title: String {
        if room.count == 0 { return "继续已有旅程（\(room.queued.count)）" }
        if compact { return "切换旅程 · \(room.queued.count)" }
        return "保留草稿，切换旅程（\(room.queued.count)）"
    }

    var body: some View {
        if let previous = room.recentRolls.first, previous.id == room.previousRoll, room.queued == [previous.id] {
            Button {
                room.openQueued(previous.id)
            } label: {
                Label(previous.title, systemImage: "arrow.uturn.backward")
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).frame(minHeight: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain).filmGlass()
            .accessibilityLabel("回到上一组")
            .accessibilityValue(previous.spokenValue)
            .accessibilityHint("保留当前草稿，回到刚才的旅程")
        } else {
            Button {
                choosing = true
            } label: {
                Label(title, systemImage: "tray.full")
                    .font(.subheadline.weight(.medium))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).frame(minHeight: 48).contentShape(Rectangle())
            }
            .buttonStyle(.plain).filmGlass()
            .accessibilityLabel(room.count == 0 ? title : "保留草稿，切换旅程，另有 \(room.queued.count) 组")
            .popover(isPresented: $choosing) {
                VStack(spacing: 0) {
                    if useSheet {
                        Button(role: .cancel) { choosing = false } label: {
                            Text("取消").font(.body.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, 8)
                        Divider()
                    }
                    choices
                }
                .roomPrivacy()
                .presentationCompactAdaptation(useSheet ? .sheet : .popover)
                .preferredColorScheme(.dark)
            }
        }
    }

    private var choices: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(room.queued.enumerated().reversed()), id: \.element) { index, id in
                    let info = room.recentRolls.first { $0.id == id }
                    let name = room.previousRoll == id ? "上一组" : "第 \(index + 1) 组"
                    Button {
                        choosing = false
                        room.openQueued(id)
                    } label: {
                        HStack(spacing: 12) {
                            if let thumbnail = info?.thumbnail {
                                Image(decorative: thumbnail, scale: 3)
                                    .clipShape(.rect(cornerRadius: 4))
                            } else {
                                Image(systemName: "photo.stack")
                                    .frame(width: 27, height: 48).accessibilityHidden(true)
                            }
                            RollCaption(room: room, id: id, name: name, recent: info)
                        }
                        .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, type.isAccessibilitySize ? 8 : 0)
                }
            }
            .padding(.horizontal, 18).padding(.vertical, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(idealWidth: 250, idealHeight: CGFloat(min(room.queued.count, 5)) * 64 + 16)
    }
}

/// Keep the lookup inside the lazy row. A fresh session can describe the
/// stored edit, but only a rendered preview can label the saved version.
private struct RollCaption: View {
    let room: Room
    let id: UUID
    let name: String
    let recent: Room.RecentRoll?
    @State private var stored: PrintSession.Summary?

    private var detail: String? {
        if let recent {
            return recent.state.map { [recent.mood?.title, $0].compactMap { $0 }.joined(separator: " · ") }
        }
        guard let stored else { return nil }
        return "\(stored.mood.title) · \(stored.layout.title)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            let count = recent?.count ?? stored?.count
            Text(count.map { "\(name) · \($0) 张" } ?? name)
                .font(.body.weight(.medium))
            if let detail {
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: id) {
            guard recent == nil else { return }
            let caption = await room.queuedSummary(id)
            if !Task.isCancelled { stored = caption }
        }
    }
}
