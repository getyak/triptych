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
            if let edit = room.edit, room.preview != nil {
                ProofView(room: room, edit: edit, ending: $ending)
                    .transition(.opacity)
            } else if room.busy || room.failure != nil || room.closing {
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
        .sheet(isPresented: $room.picker) {
            LiveImportPicker(completion: room.picked).preferredColorScheme(.dark).roomPrivacy()
        }
        .alert("液态暗房", isPresented: Binding(get: { room.alert != nil }, set: { if !$0 { room.alert = nil } })) {
            if room.offerSettings, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("打开设置") { openURL(url) }
            }
            Button("好", role: .cancel) {}
        } message: { Text(room.alert ?? "") }
        .confirmationDialog("结束这组显影？", isPresented: $ending, titleVisibility: .visible) {
            Button("移除本地草稿", role: .destructive) { room.finish() }
            Button("继续编辑", role: .cancel) {}
        } message: { Text("未保存的调整会一并移除。相册里的原片和已存作品都会保留。") }
    }

    private var processing: some View {
        VStack(spacing: 20) {
            PrintMark().frame(width: 42, height: 64).foregroundStyle(Darkroom.amber)
            if let failure = room.failure {
                Text(failure).multilineTextAlignment(.center)
                Button("重新显影") { room.resume() }.buttonStyle(.glassProminent)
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

private struct StartView: View {
    @Bindable var room: Room
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.accessibilityReduceTransparency) private var opaque

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Triptych").font(.system(.largeTitle, design: .serif, weight: .medium)).tracking(-1.1)
                        Spacer()
                        Text("液态暗房").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    }.padding(.horizontal, 22).padding(.vertical, 14)
                    Spacer(minLength: 6)
                    SampleStrip()
                        .frame(height: max(252, min(proxy.size.height - 294, proxy.size.width * 1.36)))
                    Spacer(minLength: 18)
                    VStack(spacing: 7) {
                        Text("选 3–30 张实况，洗成一张会动的三联。")
                            .font(.subheadline).foregroundStyle(.secondary)
                            .padding(.bottom, 9)
                        Button { room.picker = true } label: {
                            Label("从相册选择", systemImage: "livephoto")
                                .font(.headline).foregroundStyle(.black)
                                .frame(maxWidth: .infinity, minHeight: 40)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(opaque ? Darkroom.paper : Darkroom.amber)
                        .controlSize(.large)
                        .accessibilityIdentifier("start.picker")
                        Button { room.today() } label: {
                            Text("用今天的照片").font(.callout.weight(.medium)).frame(minHeight: 44)
                        }.accessibilityHint("读取已允许访问的最近三十张今日实况")
                    }.multilineTextAlignment(.center).padding(.horizontal, 23).padding(.bottom, 8)
                }
                .frame(minHeight: proxy.size.height)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Bundle artwork is explicitly separate from the user's library and never enters a job.
private struct SampleStrip: View {
    var body: some View {
        GeometryReader { proxy in
            let height = (proxy.size.height - 6) / 3
            VStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { row in
                    let scale = max(proxy.size.width / 764, height / 336)
                    Image("Coast.jpg").resizable()
                        .frame(width: 1536 * scale, height: 1024 * scale)
                        .offset(x: (proxy.size.width - 768 * scale) / 2,
                                y: (height - 1024 * scale / 3) / 2 - CGFloat(row) * 1024 * scale / 3)
                        .frame(width: proxy.size.width, height: height, alignment: .topLeading)
                        .clipped()
                }
            }
            .overlay(alignment: .bottomLeading) {
                Text("样片  /  01–03").font(.caption2.monospaced().weight(.medium))
                    .padding(.vertical, 4).padding(.horizontal, 8)
                    .background(.black.opacity(0.65), in: Capsule()).padding(12)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("三联样片。驶过海岸的电车、海风里的回眸、日落时的冲浪者。")
        }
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

struct QueueMenu: View {
    let room: Room
    var body: some View {
        Menu {
            ForEach(Array(room.queued.enumerated().reversed()), id: \.element) { index, id in
                Button(index == room.queued.count - 1 ? "第 \(index + 1) 组 · 最近导入" : "第 \(index + 1) 组") {
                    room.finish(switchingTo: id)
                }
            }
        } label: {
            Label("保留草稿，切换旅程（\(room.queued.count)）", systemImage: "tray.full")
                .font(.subheadline.weight(.medium)).frame(minHeight: 44)
        }.buttonStyle(.glass)
    }
}
