import AppIntents
import AppIntentsKit
import DesignSystem
import ImageIO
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
        .sheet(isPresented: $room.picker, onDismiss: room.pickerDismissed) {
            LiveImportPicker(completion: room.picked).preferredColorScheme(.dark).roomPrivacy()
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
            }
            Button("移除本地草稿", role: .destructive) { room.finish() }
            Button("继续编辑", role: .cancel) {}
        } message: {
            if room.pending {
                Text("移除后将丢失本地调整和待确认的保存记录。相册里的照片不受影响。")
            } else {
                Text("另选实况会保留这组和所有调整。移除草稿会丢失未保存的调整，不影响相册。")
            }
        }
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
                        Text("液态暗房").font(.subheadline.weight(.medium)).foregroundStyle(Darkroom.paper.opacity(0.82))
                    }.padding(.horizontal, 22).padding(.vertical, 14)
                    Spacer(minLength: 6)
                    SampleStrip()
                        .frame(height: max(252, min(proxy.size.height - 294, proxy.size.width * 1.36)))
                    Spacer(minLength: 18)
                    VStack(spacing: 7) {
                        Text("选 3–30 张实况，洗成一张会动的三联。")
                            .font(.subheadline).foregroundStyle(Darkroom.paper.opacity(0.82))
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
                        if !room.queued.isEmpty { QueueMenu(room: room) }
                    }.multilineTextAlignment(.center).padding(.horizontal, 23).padding(.bottom, 8)
                }
                .frame(minHeight: proxy.size.height)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// Bundle artwork is explicitly separate from the user's library and never enters a job.
private struct SampleStrip: View {
    @State private var frames: [CGImage]?

    var body: some View {
        GeometryReader { proxy in
            if let frames {
                let height = max(0, (proxy.size.height - 6) / 3)
                VStack(spacing: 3) {
                    ForEach(frames.indices, id: \.self) { row in
                        Image(decorative: frames[row], scale: 1)
                            .resizable()
                            .scaledToFill()
                            // Keep the portrait's eyes visible on short displays.
                            .frame(width: proxy.size.width, height: height,
                                   alignment: row == 1 ? .top : .center)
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
            } else {
                LinearGradient(colors: [Darkroom.amber.opacity(0.16), Darkroom.canvas],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay { PrintMark().fill(Darkroom.amber).frame(width: 36, height: 56) }
                    .accessibilityHidden(true)
            }
        }
        .task {
            guard frames == nil, let samples = await Self.decode(), !Task.isCancelled else { return }
            frames = samples
        }
    }

    /// Coast.jpg is a loose 2 × 3 contact sheet. Decode once, then crop in source
    /// pixels so fill scaling can never expose the frames in the right column.
    @concurrent
    private static func decode() async -> [CGImage]? {
        guard !Task.isCancelled,
              let url = Bundle.main.url(forResource: "Coast", withExtension: "jpg"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, [
                  kCGImageSourceShouldCache: true,
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary),
              sheet.width >= 4, sheet.height >= 6 else { return nil }

        var frames: [CGImage] = []
        for row in 0..<3 {
            // Round inwards where the 1,024-pixel height crosses a row boundary.
            let top = (row * sheet.height + 2) / 3
            let bottom = ((row + 1) * sheet.height) / 3
            let rect = CGRect(x: 0, y: top, width: sheet.width / 2 - 1, height: bottom - top)
            guard !Task.isCancelled, let frame = sheet.cropping(to: rect) else { return nil }
            frames.append(frame)
        }
        return frames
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
