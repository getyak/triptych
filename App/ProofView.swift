import DesignSystem
import FilmRenderer
import MediaEngine
import PhotosUI
import SwiftUI

extension PrintLayout {
    var title: String {
        switch self {
        case .triptych: "电影三联"
        case .hero: "主次画报"
        case .best: "单张救片"
        case .contact: "接触印相"
        }
    }
    func neighbor(_ step: Int) -> PrintLayout {
        let all = Self.allCases
        let current = all.firstIndex(of: self) ?? 0
        return all[(current + step + all.count) % all.count]
    }
}

extension Mood {
    var title: String {
        switch self {
        case .automatic: "自动"
        case .clear: "清透日系"
        case .analog: "复古胶片"
        case .night: "暗夜映画"
        case .monochrome: "黑白纪实"
        }
    }
}

struct ProofView: View {
    @Bindable var room: Room
    let edit: PrintEdit
    @Binding var ending: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var phase
    @State private var receipt = false
    @State private var sharing = false
    @State private var visibleSave: UUID?
    @State private var receiptAction: Receipt.Action?
    @State private var touch = 1
    @State private var needsHint = true
    @State private var drag: CGFloat = 0
    @State private var entered = false
    @State private var pressing = false
    @State private var touching = false

    private var interactive: Bool { !room.saving && !room.closing && !room.pending }
    private var controls: Bool { !room.focused || voiceOver || switchControl || type.isAccessibilitySize }
    private var immersivePlayback: Bool {
        room.playing && !voiceOver && !switchControl && !type.isAccessibilitySize
    }
    private var justSaved: Bool { visibleSave != nil && visibleSave == room.saveNotice }
    private var confirmation: Bool {
        room.saved && (justSaved || voiceOver || switchControl || type.isAccessibilitySize)
    }
    private var canHide: Bool {
        interactive && !voiceOver && !switchControl && !type.isAccessibilitySize && !receipt && !sharing && !ending
            && !room.playing && room.adjusting == nil && !touching && room.failure == nil
            && room.live != nil && room.queued.isEmpty && room.draft?.session.canUndo != true && phase == .active
    }
    private var idleKey: Int { canHide && controls ? touch : 0 }

    var body: some View {
        Group {
            if type.isAccessibilitySize {
                ScrollView {
                    VStack(spacing: 12) {
                        toolbar
                        artwork.aspectRatio(9 / 16, contentMode: .fit)
                        footer
                    }
                }
            } else {
                ZStack {
                    artwork.ignoresSafeArea()
                    if controls {
                        VStack {
                            toolbar
                            Spacer()
                            footer
                                .opacity(immersivePlayback ? 0 : 1)
                                .allowsHitTesting(!immersivePlayback)
                                .accessibilityHidden(immersivePlayback)
                        }
                        .background {
                            LinearGradient(stops: [
                                .init(color: .black.opacity(0.6), location: 0),
                                .init(color: .clear, location: 0.18),
                                .init(color: .clear, location: 0.62),
                                .init(color: .black.opacity(immersivePlayback ? 0 : 0.57), location: 0.84),
                                .init(color: .black.opacity(immersivePlayback ? 0 : 0.85), location: 1)
                            ], startPoint: .top, endPoint: .bottom)
                            .ignoresSafeArea().allowsHitTesting(false)
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: immersivePlayback)
                        .transition(.opacity)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: controls)
        .onAppear { withAnimation(reduceMotion ? nil : .timingCurve(0.20, 0.72, 0.25, 1, duration: 0.92)) { entered = true } }
        .onChange(of: room.live != nil) { _, available in if !available { room.focused = false } }
        .onChange(of: phase) { _, _ in room.focused = false }
        .onChange(of: edit) { _, _ in touch += 1; needsHint = false }
        .task(id: room.live != nil) {
            guard needsHint, room.live != nil else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { needsHint = false }
        }
        .onChange(of: room.saveNotice) { _, notice in
            visibleSave = notice
            if notice != nil, room.saved {
                AccessibilityNotification.Announcement("已存到照片").post()
            }
        }
        .onDisappear { visibleSave = nil }
        .task(id: visibleSave) {
            guard let notice = visibleSave else { return }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard room.saveNotice == notice, visibleSave == notice else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { visibleSave = nil }
        }
        .task(id: idleKey) {
            guard idleKey > 0 else { return }
            do { try await Task.sleep(for: .milliseconds(9500)) } catch { return }
            if canHide { room.focused = true }
        }
        .sheet(isPresented: $sharing) {
            if let photo = room.live, let cover = room.preview {
                SharePrint(photo: photo, cover: cover, title: edit.layout.title).roomPrivacy()
            }
        }
        .sheet(isPresented: $receipt, onDismiss: {
            let action = receiptAction
            receiptAction = nil
            guard interactive, room.live != nil else { return }
            switch action {
            case .share where room.saved: sharing = true
            case .save where !room.saved: room.save()
            default: break
            }
        }) {
            Receipt(room: room, edit: edit) { action in
                receiptAction = action
                receipt = false
            }
            .roomPrivacy().presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: Binding(get: { room.adjusting != nil }, set: { if !$0 { room.adjusting = nil } })) {
            if let slot = room.adjusting {
                FrameSheet(room: room, slot: slot).roomPrivacy().presentationDetents([.height(546), .large])
            }
        }
    }

    private var toolbar: some View {
        GlassEffectContainer(spacing: 6) {
            HStack(spacing: 8) {
                Button { ending = true } label: { Image(systemName: "xmark").target() }
                    .accessibilityLabel("结束这组").filmGlass()
                    .disabled(room.saving || room.closing)
                if room.live != nil {
                    Button {
                        touch += 1
                        room.playing.toggle()
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 5) {
                                Image(systemName: room.playing ? "stop.fill" : "livephoto")
                                Text("LIVE").font(.caption.bold().monospaced())
                                if !room.hasSound { Image(systemName: "speaker.slash.fill").font(.caption2) }
                            }.padding(.horizontal, 10)
                            HStack(spacing: 3) {
                                Image(systemName: room.playing ? "stop.fill" : "livephoto")
                                if !room.hasSound { Image(systemName: "speaker.slash.fill").font(.caption2) }
                            }.font(.callout).padding(.horizontal, 4)
                        }.target()
                    }.filmGlass()
                    .accessibilityLabel(room.playing ? "停止播放" : room.hasSound ? "播放有声实况" : "播放无声实况")
                } else {
                    HStack(spacing: 6) {
                        if room.busy { ProgressView().controlSize(.small).tint(.white) }
                        Text(room.busy ? "\(room.progress)%" : "预览").font(.caption.monospacedDigit())
                    }.padding(.horizontal, 10).frame(minHeight: 44)
                }
                Spacer(minLength: 0)
                if !voiceOver && !switchControl && !type.isAccessibilitySize {
                    Button { room.focused = true } label: {
                        Text("看图").font(.subheadline.weight(.medium)).fixedSize().padding(.horizontal, 8).target()
                    }
                    .filmGlass().accessibilityLabel("专注看图")
                    .disabled(!interactive || room.live == nil || room.playing)
                }
                if room.soundSlot != nil {
                    Button { room.change { $0.toggleMute() } } label: {
                        Image(systemName: room.hasSound ? "speaker.wave.2.fill" : "speaker.slash.fill").target()
                    }.filmGlass().accessibilityLabel(room.hasSound ? "关闭原声" : "保留原声").disabled(!interactive)
                }
                Button { room.playing = false; receipt = true } label: {
                    Image(systemName: "receipt").target()
                }.filmGlass().accessibilityLabel("救片小票")
            }
        }
        .font(.body.weight(.medium)).buttonStyle(.plain).padding(.horizontal, 16).padding(.top, 4)
    }

    private var panels: [CGRect] { room.displayedPanels }
    private var canEditPanels: Bool {
        room.displayedEdit == edit && panels.count == edit.indices.count
    }

    private var artwork: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / 1080, proxy.size.height / 1920)
            let width = 1080 * scale, height = 1920 * scale
            ZStack {
                if let preview = room.preview {
                    Image(decorative: preview, scale: 1).resizable()
                        .accessibilityHidden(true)
                }
                if let live = room.live {
                    LiveSurface(photo: live, muted: !room.hasSound, playing: $room.playing)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                if controls && interactive && canEditPanels {
                    ForEach(Array(panels.enumerated()), id: \.offset) { slot, rect in
                        Color.clear.contentShape(Rectangle())
                            .frame(width: scale * rect.width, height: scale * rect.height)
                            .position(x: scale * rect.midX, y: scale * rect.midY)
                            .accessibilityElement()
                            .accessibilityLabel("第 \(slot + 1) 格，导入第 \(edit.indices[slot] + 1) 张")
                            .accessibilityHint("有同组候选时换格，否则微调关键帧")
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { room.replace(slot) }
                            .accessibilityAction(named: "微调关键帧") { room.adjusting = slot }
                    }
                }
            }
            .frame(width: width, height: height)
            .clipped()
            .contentShape(Rectangle())
            .gesture(gesture(width: width, scale: scale))
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in touching = true }
                .onEnded { _ in touching = false; touch += 1; if pressing { room.playing = false; pressing = false } })
            .offset(x: reduceMotion ? 0 : drag, y: entered || reduceMotion ? 0 : -26)
            .opacity(entered ? 1 : 0.25)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func gesture(width: CGFloat, scale: CGFloat) -> some Gesture {
        let hold = LongPressGesture(minimumDuration: 0.28, maximumDistance: 12)
            .onEnded { _ in
                if room.live != nil { pressing = true; room.playing = true }
                else { room.focused = false }
            }
        let swipe = DragGesture(minimumDistance: 12)
            .onChanged { value in
                if interactive && abs(value.translation.width) > abs(value.translation.height) {
                    drag = 0.35 * value.translation.width
                }
            }
            .onEnded { value in
                withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88)) { drag = 0 }
                room.focused = false
                guard interactive, abs(value.translation.width) > abs(value.translation.height),
                      abs(value.translation.width) > width * 0.18 || abs(value.velocity.width) > 480 else { return }
                room.change { $0.select(edit.layout.neighbor(value.translation.width < 0 ? 1 : -1)) }
            }
        let tap = SpatialTapGesture().onEnded { value in
            if immersivePlayback { room.playing = false; room.focused = false; return }
            guard controls else { room.focused = false; return }
            guard interactive, scale > 0, canEditPanels else { return }
            let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
            if let slot = panels.firstIndex(where: { $0.contains(point) }) {
                room.replace(slot)
            }
        }
        return hold.exclusively(before: swipe.exclusively(before: tap))
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if needsHint && room.live != nil && !room.saved && !room.pending && !room.playing
                && room.queued.isEmpty && !type.isAccessibilitySize {
                Text("横滑换母版  ·  点画格换片或调帧  ·  长按播放")
                    .font(.footnote.weight(.medium))
                    .printCaption().allowsHitTesting(false)
            }
            if confirmation || !room.queued.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 16) { proofStatus }
                    VStack(spacing: 4) { proofStatus }
                }
            }
            if room.pending {
                Text("上次保存时中断。请先在「照片」中确认结果。")
                Button("已经存好") { room.resolveSave(alreadySaved: true) }.buttonStyle(.glass)
                Button("没有存入，回到编辑") { room.resolveSave(alreadySaved: false) }.buttonStyle(.glass)
            } else if let message = room.failure {
                Text(message).font(.callout).multilineTextAlignment(.center)
                Button("重试") { room.resume() }.buttonStyle(.glass)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    editingTools
                    save
                }
                VStack(spacing: 8) {
                    editingTools
                    save
                }
            }
            if type.isAccessibilitySize {
                rail
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        layouts
                        rail.frame(minWidth: 130)
                    }
                    VStack(spacing: 8) { layouts; rail }
                }
            }
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    @ViewBuilder private var proofStatus: some View {
        if confirmation {
            Label(justSaved ? "已存到照片" : "已保存的版本", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .printCaption()
        }
        if !room.queued.isEmpty {
            QueueMenu(room: room, compact: true).disabled(!interactive)
        }
    }

    private var editingTools: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                layoutName
                Spacer(minLength: 0)
                adjustments
            }
            VStack(spacing: 4) { layoutName; adjustments }
        }
        .buttonStyle(.plain).disabled(!interactive)
    }

    @ViewBuilder private var layoutName: some View {
        if type.isAccessibilitySize {
            Menu(edit.layout.title) { layoutChoices }.frame(minHeight: 44)
        } else {
            Text(edit.layout.title).font(.headline).fixedSize().shadow(color: .black, radius: 3)
        }
    }

    private var adjustments: some View {
        HStack(spacing: 12) {
            if let undo = room.draft?.session.undoKind {
                if room.saved {
                    Menu {
                        Section("相册里的作品会保留") {
                            Button(undo.title, systemImage: "arrow.uturn.backward") {
                                room.change { $0.undo() }
                            }
                        }
                    } label: {
                        Text("历史").padding(.horizontal, 11).target()
                    }
                    .filmGlass().accessibilityIdentifier("proof.history")
                    .accessibilityHint(undo.title)
                } else {
                    Button { room.change { $0.undo() } } label: {
                        Text("撤销").padding(.horizontal, 11).target()
                    }
                    .filmGlass().accessibilityIdentifier("proof.undo")
                    .accessibilityLabel(undo.title)
                }
            }
            Menu {
                ForEach(edit.indices.indices, id: \.self) { i in
                    Button("第 \(i + 1) 格") { room.playing = false; room.adjusting = i }
                }
            } label: {
                Text("调帧").padding(.horizontal, 11).target()
            }
            .filmGlass().accessibilityLabel("微调关键帧")
            .disabled(!canEditPanels)
        }
        .font(.subheadline.weight(.medium))
    }

    private var layoutChoices: some View {
        ForEach(PrintLayout.allCases, id: \.self) { layout in
            Button(layout.title) { room.change { $0.select(layout) } }
        }
    }

    private var layouts: some View {
        HStack(spacing: 0) {
            ForEach(PrintLayout.allCases, id: \.self) { layout in
                let chosen = layout == edit.layout
                Button { room.change { $0.select(layout) } } label: {
                    LayoutMark(layout: layout).frame(width: 17, height: 24)
                        .foregroundStyle(chosen ? Darkroom.canvas : Darkroom.paper)
                        .frame(width: 40, height: 40)
                        .background(chosen ? Darkroom.paper : .clear, in: Circle())
                        .target()
                }.accessibilityLabel(layout.title).accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }.padding(3).buttonStyle(.plain).filmGlass().disabled(!interactive)
    }

    private var rail: some View {
        MoodRail(mood: edit.mood) { value in room.change { $0.setMood(value) } }
            .disabled(!interactive)
    }

    private var save: some View {
        Button {
            if room.saved { room.playing = false; sharing = true }
            else { room.save() }
        } label: {
            if room.saving {
                ProgressView().tint(.black).frame(minWidth: 52, minHeight: 32)
            } else {
                Label(room.saved ? "分享" : "保存", systemImage: room.saved ? "square.and.arrow.up" : "square.and.arrow.down")
                    .labelStyle(.titleAndIcon).font(.subheadline.bold()).fixedSize()
                    .frame(minWidth: 52, minHeight: 32)
            }
        }
        .buttonStyle(.glassProminent).buttonBorderShape(.capsule).frame(minHeight: 44)
        .tint(room.saved ? Darkroom.paper : Darkroom.amber)
        .foregroundStyle(.black)
        .disabled(room.saving || room.live == nil || !interactive)
        .accessibilityLabel(room.saved ? "分享已保存的版本" : "保存实况到照片")
        .accessibilityIdentifier("proof.save")
    }
}

private extension PrintSession.UndoKind {
    var title: String {
        switch self {
        case .replacement: "撤销上次换格"
        case .mood: "撤销上次氛围调整"
        case .frame: "撤销上次调帧"
        case .sound: "撤销上次原声调整"
        }
    }
}

private struct LayoutMark: Shape {
    let layout: PrintLayout
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let frames = PrintGeometry.frames(layout, count: layout == .contact ? 6 : layout.slots.lowerBound)
        for frame in frames {
            let box = frame.applying(CGAffineTransform(scaleX: rect.width / 1080, y: rect.height / 1920))
            path.addRoundedRect(in: box.insetBy(dx: 0.8, dy: 0.8), cornerSize: CGSize(width: 1, height: 1))
        }
        return path
    }
}

private struct MoodRail: View {
    let mood: Mood
    let select: (Mood) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var index: Int { Mood.allCases.firstIndex(of: mood) ?? 0 }

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                Text(mood.title).font(.caption.weight(.medium))
                Text("\(index + 1)/5").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }.lineLimit(1)
            GeometryReader { box in
                ZStack {
                    ForEach(0..<17) { i in
                        Capsule().fill(i % 4 == 0 ? Darkroom.paper : Darkroom.paper.opacity(0.35))
                            .frame(width: 1.2, height: i % 4 == 0 ? 11 : 5)
                            .position(x: box.size.width * CGFloat(i) / 16, y: 9)
                    }
                    Capsule().fill(Darkroom.amber).frame(width: 5, height: 17)
                        .position(x: box.size.width * CGFloat(index) / 4, y: 9)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: index)
                }
            }.frame(height: 18)
        }
        .padding(.horizontal, 16).frame(minHeight: 50).contentShape(Capsule()).filmGlass()
        .overlay {
            GeometryReader { box in
                Color.clear.contentShape(Capsule()).gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    let ratio = (value.location.x - 16) / max(1, box.size.width - 32)
                    let next = Int((4 * min(1, max(0, ratio))).rounded())
                    if next != index { select(Mood.allCases[next]) }
                })
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("氛围")
        .accessibilityValue("\(mood.title)，第 \(index + 1) 档，共五档")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1 : -1
            select(Mood.allCases[min(4, max(0, index + step))])
        }
    }
}

private struct LiveSurface: UIViewRepresentable {
    let photo: PHLivePhoto
    let muted: Bool
    @Binding var playing: Bool

    func makeUIView(context: Context) -> PHLivePhotoView {
        let view = PHLivePhotoView()
        view.contentMode = .scaleAspectFit
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: PHLivePhotoView, context: Context) {
        if view.livePhoto !== photo { view.livePhoto = photo }
        view.isMuted = muted
        guard playing != context.coordinator.requested else { return }
        context.coordinator.requested = playing
        if playing { view.startPlayback(with: .full) } else { view.stopPlayback() }
    }

    static func dismantleUIView(_ view: PHLivePhotoView, coordinator: Coordinator) {
        view.delegate = nil
        view.stopPlayback()
        view.livePhoto = nil
    }

    func makeCoordinator() -> Coordinator { Coordinator(playing: $playing) }

    @MainActor final class Coordinator: NSObject, PHLivePhotoViewDelegate {
        var requested = false
        private let playing: Binding<Bool>
        init(playing: Binding<Bool>) { self.playing = playing }

        func livePhotoView(_ livePhotoView: PHLivePhotoView, didEndPlaybackWith playbackStyle: PHLivePhotoViewPlaybackStyle) {
            if requested { requested = false; playing.wrappedValue = false }
        }
    }
}

private extension View {
    func target() -> some View { frame(minWidth: 44, minHeight: 44).contentShape(Rectangle()) }
    func filmGlass() -> some View { modifier(FilmGlass()) }
    func printCaption() -> some View {
        padding(.horizontal, 12).padding(.vertical, 6)
            .background(Darkroom.canvas, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

private struct FilmGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        Group {
            if opaque { content.background(Darkroom.canvas, in: Capsule()) }
            else { content.glassEffect(.regular, in: .capsule) }
        }
        .overlay { if contrast == .increased { Capsule().stroke(.white, lineWidth: 1) } }
    }
}
