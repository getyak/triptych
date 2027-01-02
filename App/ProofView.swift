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
    @Environment(\.legibilityWeight) private var legibility
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var phase
    @ScaledMetric(relativeTo: .body) private var toolbarSymbolSize: CGFloat = 17
    @State private var receipt = false
    @State private var receiptInspect: Int?
    @State private var sharing = false
    @State private var visibleSave: UUID?
    @State private var restoreCaption: String?
    @GestureState private var railActive = false
    @State private var receiptAction: Receipt.Action?
    @State private var touch = 1
    @State private var needsHint = true
    @State private var choosingLayout = false
    @State private var panel: Int?
    @State private var fullWidthPrint = false
    @State private var printScroll = ScrollPosition(edge: .top)
    @State private var drag: CGFloat = 0
    @State private var entered = false
    @State private var pressing = false
    @GestureState private var touching = false

    private var interactive: Bool { !room.remixPending && !room.saving && !room.closing && !room.pending && !room.stopping && !room.stopped }
    private var controls: Bool { !room.focused || voiceOver || switchControl || type.isAccessibilitySize }
    private var immersivePlayback: Bool {
        room.playing && !voiceOver && !switchControl && !type.isAccessibilitySize
    }
    private var justSaved: Bool { visibleSave != nil && visibleSave == room.saveNotice }
    private var confirmation: Bool {
        room.saved && (justSaved || voiceOver || switchControl || type.isAccessibilitySize)
    }
    private var canHide: Bool {
        interactive && !voiceOver && !switchControl && !type.isAccessibilitySize && !receipt && !sharing && !ending && !choosingLayout && !room.picker
            && !room.playing && room.adjusting == nil && panel == nil && !touching && !pressing && !railActive && room.failure == nil
            && room.live != nil && room.queued.isEmpty && room.draft?.session.canUndo != true && phase == .active
    }
    private var idleKey: Int { canHide && controls ? touch : 0 }

    var body: some View {
        Group {
            if let panel, edit.indices.indices.contains(panel), interactive, room.failure == nil {
                PanelEditor(room: room, edit: edit, slot: panel, select: selectPanel)
            } else if type.isAccessibilitySize {
                largeTypeEditor
            } else {
                GeometryReader { viewport in
                    let wide = viewport.size.width >= 390 && viewport.size.height > viewport.size.width
                    let regular = type <= .large && legibility != .bold && !voiceOver && !switchControl
                    if !wide && !type.isAccessibilitySize {
                        narrowEditor
                    } else {
                        editor(singleRow: wide && regular)
                    }
                }
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: controls)
        .onAppear { withAnimation(reduceMotion ? nil : .timingCurve(0.20, 0.72, 0.25, 1, duration: 0.92)) { entered = true } }
        .onChange(of: room.live != nil) { _, available in if !available { room.focused = false } }
        .onChange(of: phase) { _, _ in room.focused = false; endPress() }
        .onChange(of: edit) { old, new in
            touch += 1
            needsHint = false
            if old.layout != new.layout { panel = nil }
        }
        .onChange(of: room.failure) { _, value in if value != nil { panel = nil } }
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
        .onChange(of: room.frameNotice) { _, message in
            restoreCaption = message
            if let message { AccessibilityNotification.Announcement(message).post() }
        }
        .onDisappear { visibleSave = nil; restoreCaption = nil }
        .task(id: restoreCaption) {
            guard let caption = restoreCaption else { return }
            do { try await Task.sleep(for: .milliseconds(1650)) } catch { return }
            guard caption == restoreCaption else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { restoreCaption = nil }
        }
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
            if let slot = receiptInspect {
                receiptInspect = nil
                guard interactive, room.live != nil else { return }
                panel = slot
                return
            }
            let action = receiptAction
            receiptAction = nil
            guard interactive, room.live != nil else { return }
            switch action {
            case .share where room.saved: sharing = true
            case .save where !room.saved: room.save()
            default: break
            }
        }) {
            Receipt(room: room, edit: edit, request: { action in
                receiptAction = action
                receipt = false
            }, inspect: { slot in
                receiptInspect = slot
                receipt = false
            })
            .roomPrivacy().presentationDetents([.large]).presentationDragIndicator(.visible)
        }
        .sheet(isPresented: Binding(get: { room.adjusting != nil }, set: { if !$0 { room.adjusting = nil } })) {
            if let slot = room.adjusting {
                FrameSheet(room: room, slot: slot).roomPrivacy().presentationDetents([.height(546), .large])
            }
        }
    }

    // On narrow screens keep the full composition between the top bar and the
    // tools so no panel is hidden behind floating controls; 看图 still expands.
    @ViewBuilder private var narrowEditor: some View {
        if controls && !immersivePlayback {
            VStack(spacing: 0) {
                toolbar(compact: false)
                GeometryReader { area in
                    ScrollView {
                        VStack(spacing: 4) {
                            artwork.frame(height: max(260, area.size.height - 164))
                            footer(singleRow: false).fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(minHeight: area.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .clipped()
                }
            }
        } else {
            ZStack {
                if let image = room.preview {
                    EdgeLight(image: image).ignoresSafeArea()
                }
                artwork.ignoresSafeArea()
                if controls {
                    VStack {
                        toolbar(compact: false)
                        Spacer()
                    }
                }
            }
        }
    }

    // Keep the same PHLivePhotoView, gestures and focus order when changing size.
    // Spare height belongs to the whole print. On short screens the controls
    // can scroll without losing the way back to the full composition.
    private var largeTypeEditor: some View {
        VStack(spacing: 8) {
            toolbar(compact: false)
            GeometryReader { viewport in
                let paperHeight = viewport.size.width * 16 / 9
                ScrollView {
                    VStack(spacing: 8) {
                        artwork.frame(minHeight: fullWidthPrint ? paperHeight : min(304, paperHeight))
                        footer(singleRow: false).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(minHeight: viewport.size.height)
                }
                .scrollPosition($printScroll)
                .onChange(of: fullWidthPrint) { _, expanded in
                    if !expanded { printScroll.scrollTo(edge: .top) }
                }
                .scrollBounceBehavior(.basedOnSize)
                .clipped()
            }
        }
    }

    private func editor(singleRow: Bool) -> some View {
        ZStack {
            if let image = room.preview {
                EdgeLight(image: image).ignoresSafeArea()
            }
            artwork.ignoresSafeArea()
            if controls {
                VStack {
                    toolbar(compact: singleRow)
                    Spacer()
                    footer(singleRow: singleRow)
                        .opacity(immersivePlayback ? 0 : 1)
                        .allowsHitTesting(!immersivePlayback)
                        .accessibilityHidden(immersivePlayback)
                }
                .background {
                    LinearGradient(stops: [
                        .init(color: .black.opacity(0.41), location: 0),
                        .init(color: .clear, location: 0.18),
                        .init(color: .clear, location: singleRow ? 0.82 : 0.64),
                        .init(color: .black.opacity(immersivePlayback ? 0 : singleRow ? 0.42 : 0.73), location: 1)
                    ], startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea().allowsHitTesting(false)
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: immersivePlayback)
                .transition(.opacity)
            }
        }
    }

    private func toolbar(compact: Bool) -> some View {
        let spacing: CGFloat = type.isAccessibilitySize ? 4 : 0
        return GlassEffectContainer(spacing: 5) {
            HStack(spacing: 8) {
                HStack(spacing: spacing) {
                    Button { ending = true } label: { Image(systemName: "xmark").target() }
                        .accessibilityLabel("管理这组显影")
                        .accessibilityHint(room.pending ? "移除本地草稿或继续编辑" : "保留草稿另选实况、回到首页，或移除本地草稿")
                        .disabled(room.saving || room.closing)
                    if room.live != nil {
                        Button {
                            touch += 1
                            room.playing.toggle()
                        } label: {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 4) {
                                    Image(systemName: room.playing ? "stop.fill" : room.hasSound ? "livephoto" : "speaker.slash.fill")
                                        .font(.callout)
                                    Text("LIVE").font(.caption.bold().monospaced())
                                }.padding(.horizontal, compact ? 3 : 7)
                                HStack(spacing: 3) {
                                    Image(systemName: room.playing ? "stop.fill" : "livephoto")
                                    if !room.hasSound {
                                        Image(systemName: "speaker.slash.fill")
                                            .font(type.isAccessibilitySize ? .system(size: 17) : .caption2)
                                    }
                                }
                                .font(type.isAccessibilitySize ? .system(size: 24) : .callout)
                                .padding(.horizontal, 4)
                            }.target().frame(width: compact ? 66 : nil).contentShape(Rectangle())
                        }
                        .accessibilityLabel(room.playing ? "停止播放" : room.hasSound ? "播放有声实况" : "播放无声实况")
                    } else {
                        let progress = room.busy ? "\(room.progress)%" : "预览"
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 5) {
                                if room.busy { ProgressView().controlSize(.small).tint(.white) }
                                Text(progress).font(.caption.monospacedDigit())
                            }
                            if room.busy {
                                ProgressView().tint(.white).accessibilityLabel(progress)
                            } else {
                                Image(systemName: "photo").accessibilityLabel(progress)
                            }
                        }.padding(.horizontal, 7).frame(width: compact ? 66 : nil).frame(minHeight: 44)
                    }
                }
                .padding(.horizontal, spacing)
                .filmGlass()
                if compact { layoutPicker }
                else { Spacer(minLength: 0) }
                HStack(spacing: spacing) {
                    if type.isAccessibilitySize {
                        Button { fullWidthPrint.toggle() } label: {
                            Image(systemName: fullWidthPrint ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                .target()
                        }
                        .accessibilityLabel(fullWidthPrint ? "查看完整构图" : "放大到屏幕宽度")
                        .accessibilityHint(fullWidthPrint ? "同时查看成片和编辑工具" : "上下滚动查看细节和编辑工具")
                    } else if !voiceOver && !switchControl {
                        Button { room.focused = true } label: {
                            Text("看图").font(.subheadline.weight(.medium)).fixedSize().padding(.horizontal, 9).target()
                        }
                        .accessibilityLabel("专注看图")
                        .disabled(!interactive || room.live == nil || room.playing)
                    }
                    if room.soundSlot != nil {
                        Button { room.change { $0.toggleMute() } } label: {
                            Image(systemName: room.hasSound ? "speaker.wave.2.fill" : "speaker.slash.fill").target()
                        }.accessibilityLabel(room.hasSound ? "关闭原声" : "保留原声").disabled(!interactive)
                    }
                    Button { room.playing = false; receipt = true } label: {
                        Image(systemName: "receipt").target()
                    }.accessibilityLabel("救片小票")
                }
                .padding(.horizontal, spacing)
                .filmGlass()
            }
        }
        // Keep symbols distinct inside 44 pt targets. Text, including LIVE,
        // continues to follow Dynamic Type at every accessibility size.
        .font(type.isAccessibilitySize ? .system(size: min(32, toolbarSymbolSize), weight: .medium) : .body.weight(.medium))
        .buttonStyle(.plain).padding(.horizontal, compact ? 12 : 16).padding(.top, 4)
    }

    private var panels: [CGRect] { room.displayedPanels }
    private var canEditPanels: Bool {
        room.displayedEdit == edit && panels.count == edit.indices.count
    }

    private var artwork: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / 1080, proxy.size.height / 1920)
            let width = 1080 * scale, height = 1920 * scale
            let paper = ZStack {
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
                            .overlay(alignment: .topLeading) {
                                if edit.locks.contains(slot) && !room.playing {
                                    Image(systemName: "lock.fill")
                                        .font(.caption).foregroundStyle(Darkroom.amber)
                                        .padding(7).background(.black.opacity(0.68), in: Circle())
                                        .padding(.leading, 8).padding(.top, rect.minY == 0 ? 42 : 8)
                                        .allowsHitTesting(false).accessibilityHidden(true)
                                }
                            }
                            .position(x: scale * rect.midX, y: scale * rect.midY)
                            .accessibilityElement()
                            .accessibilityLabel("第 \(slot + 1) 格，导入第 \(edit.indices[slot] + 1) 张")
                            .accessibilityValue(edit.locks.contains(slot) ? "已锁定" : "")
                            .accessibilityHint("换照片、锁定、取景或调帧")
                            .accessibilityAction(named: edit.locks.contains(slot) ? "解锁" : "锁定") { room.toggleLock(slot) }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { selectPanel(slot) }
                            .accessibilityAction(named: "换推荐照片") { room.replace(slot) }
                            .accessibilityAction(named: "微调关键帧") { room.adjusting = slot }
                    }
                }
            }
            .frame(width: width, height: height)
            .clipped()
            .contentShape(Rectangle())
            Group {
                if type.isAccessibilitySize {
                    paper.gesture(panelTap(scale: scale))
                        .gesture(ProofSwipe(direction: .left) { turn(1) })
                        .gesture(ProofSwipe(direction: .right) { turn(-1) })
                } else {
                    paper.gesture(gesture(width: width, scale: scale))
                }
            }
            .gesture(ProofHold { active in
                if active, room.live != nil {
                    pressing = true
                    room.playing = true
                } else { endPress() }
            })
            .offset(x: reduceMotion ? 0 : drag, y: entered || reduceMotion ? 0 : -26)
            .opacity(entered ? 1 : 0.25)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func selectPanel(_ slot: Int?) {
        guard interactive, slot == nil || canEditPanels else { return }
        endPress()
        room.playing = false
        room.focused = false
        needsHint = false
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { panel = slot }
    }

    private func turn(_ step: Int) {
        guard interactive, !pressing else { return }
        room.change { $0.select(edit.layout.neighbor(step)) }
    }

    private func endPress() {
        if pressing { room.playing = false; pressing = false }
    }

    private func gesture(width: CGFloat, scale: CGFloat) -> some Gesture {
        let swipe = DragGesture(minimumDistance: 12)
            .updating($touching) { _, down, _ in down = true }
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
                turn(value.translation.width < 0 ? 1 : -1)
            }
        return swipe.simultaneously(with: panelTap(scale: scale))
    }

    private func panelTap(scale: CGFloat) -> some Gesture {
        SpatialTapGesture().onEnded { value in
            touch += 1
            if immersivePlayback { room.playing = false; room.focused = false; return }
            guard controls else { room.focused = false; return }
            guard interactive, scale > 0, canEditPanels else { return }
            let point = CGPoint(x: value.location.x / scale, y: value.location.y / scale)
            if let slot = panels.firstIndex(where: { $0.contains(point) }) {
                selectPanel(slot)
            }
        }
    }

    private func footer(singleRow: Bool) -> some View {
        VStack(spacing: 8) {
            if room.stopping {
                Text("正在停止…").font(.callout.weight(.medium))
                ProgressView().controlSize(.small)
            } else if room.stopped {
                stoppedPanel
            } else {
                if needsHint && room.live != nil && !room.saved && !room.pending && !room.playing
                    && room.queued.isEmpty && !type.isAccessibilitySize {
                    Text("轻点一格调整取景 · 长按播放")
                        .font(.footnote.weight(.medium))
                        .printCaption().allowsHitTesting(false)
                }
                if visibleRestore != nil || confirmation || showsDraftState || !room.queued.isEmpty {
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
                    Button("重试") { room.resume() }.buttonStyle(.glass).frame(minHeight: 44)
                } else if room.busy && room.retrying {
                    Text("正在分段重试，保留原画质与声音设置")
                        .font(.callout).multilineTextAlignment(.center)
                }
                if room.busy && !room.closing {
                    Button("停止显影") { room.stop() }
                        .font(.footnote.weight(.medium))
                        .buttonStyle(.glass)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("proof.stop")
                }
                if singleRow {
                    HStack(spacing: 8) {
                        rail
                        adjustments(compact: true).frame(width: 113).disabled(!interactive)
                        save
                    }
                } else {
                    if type.isAccessibilitySize {
                        editingTools
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 14) {
                                rail.frame(minWidth: 220)
                                save
                            }
                            VStack(spacing: 8) { save; rail }
                        }
                    } else {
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
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                layouts
                                rail.frame(minWidth: 130)
                            }
                            VStack(spacing: 8) { layouts; rail }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, singleRow ? 10 : 16).padding(.bottom, 10)
    }

    @ViewBuilder private var stoppedPanel: some View {
        if let issue = room.stopIssue {
            VStack(spacing: 8) {
                Text("编辑记录尚未保存").font(.headline)
                Text(issue).font(.footnote).multilineTextAlignment(.center)
                    .foregroundStyle(Darkroom.paper.opacity(0.78))
                Text("暂离后编辑仍在内存中，请尽快回来重试；关闭 App 会丢失未保存的编辑。")
                    .font(.footnote).multilineTextAlignment(.center)
                    .foregroundStyle(Darkroom.paper.opacity(0.7))
                if room.saving { ProgressView().controlSize(.small) }
                Button("重试保存") { room.retrySaveStopped() }.buttonStyle(.glassProminent)
                    .foregroundStyle(.black)
                    .disabled(room.saving)
                    .accessibilityIdentifier("proof.retry-save")
                Button("暂离首页") { room.leaveStopped(allowUnsaved: true) }.buttonStyle(.glass)
                    .disabled(room.saving)
                    .accessibilityIdentifier("proof.leave-unsaved")
            }.controlSize(.large)
        } else {
            VStack(spacing: 8) {
                Text("已停止显影，素材已保留").font(.headline)
                Text("只在本机处理，原片不变。继续时会重做当前步骤。")
                    .font(.footnote).multilineTextAlignment(.center)
                    .foregroundStyle(Darkroom.paper.opacity(0.78))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Button("继续显影") { room.resume() }.buttonStyle(.glassProminent)
                            .foregroundStyle(.black)
                            .accessibilityIdentifier("proof.resume")
                        Button("返回首页") { room.leaveStopped() }.buttonStyle(.glass)
                            .accessibilityIdentifier("proof.home")
                    }
                    VStack(spacing: 8) {
                        Button("继续显影") { room.resume() }.buttonStyle(.glassProminent)
                            .foregroundStyle(.black)
                            .accessibilityIdentifier("proof.resume")
                        Button("返回首页") { room.leaveStopped() }.buttonStyle(.glass)
                            .accessibilityIdentifier("proof.home")
                    }
                }.controlSize(.large)
            }
        }
    }

    // A new line inserted above the controls can push the rail below the
    // scroll viewport. Keep the same status row throughout a large-type edit.
    private var showsDraftState: Bool {
        type.isAccessibilitySize && !room.pending && room.failure == nil
    }

    private var visibleRestore: String? {
        !room.playing && restoreCaption == room.frameNotice ? restoreCaption : nil
    }

    @ViewBuilder private var proofStatus: some View {
        if let caption = visibleRestore {
            Text(caption).font((type.isAccessibilitySize ? Font.subheadline : .footnote).weight(.medium)).monospacedDigit()
                .printCaption().allowsHitTesting(false)
        } else if confirmation {
            Label(justSaved ? "已存到照片" : "已保存的版本", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .printCaption()
        } else if showsDraftState {
            Text(room.saving ? "正在保存" : room.busy ? "正在显影" : "这版尚未保存")
                .font(.subheadline.weight(.medium))
                .printCaption()
        }
        if !room.queued.isEmpty {
            QueueMenu(room: room, compact: true).disabled(!interactive)
        }
    }

    private var remixTitle: String {
        let locked = edit.locks.count
        if room.comparing { return "正在评片" }
        if locked > 0 { return "锁 \(locked) 格 · 换个搭配" }
        if edit.layout == .best { return "换一张" }
        return room.count == edit.indices.count ? "换顺序" : "换个搭配"
    }

    private var editingTools: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                layoutName
                Spacer(minLength: 0)
                adjustments()
            }
            VStack(spacing: 4) { layoutName; adjustments() }
        }
        .buttonStyle(.plain).disabled(!interactive)
    }

    @ViewBuilder private var layoutName: some View {
        if type.isAccessibilitySize {
            Menu { layoutChoices } label: {
                HStack(spacing: 6) {
                    Text(edit.layout.title)
                    Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 10).target()
            }
            .filmGlass().accessibilityLabel(edit.layout.title).accessibilityHint("选择母版")
        } else {
            Text(edit.layout.title).font(.headline).fixedSize().printCaption()
        }
    }

    private func adjustments(compact: Bool = false) -> some View {
        HStack(spacing: 0) {
            Menu {
                Section("换片") {
                    Button { room.remix() } label: {
                        Label(remixTitle, systemImage: edit.locks.isEmpty ? "shuffle" : "lock.fill")
                    }
                    .disabled(!interactive || room.busy || room.planning || room.recordingPin)
                    .accessibilityIdentifier("proof.remix")
                    .accessibilityHint("保留锁定的画面，重新搭配其他照片，可撤销")
                    Button { room.addPhotos() } label: {
                        Label(room.count < 30 ? "加照片" : "已满 30 张", systemImage: "plus")
                    }
                    .disabled(!room.canAdd)
                    .accessibilityIdentifier("proof.add")
                    .accessibilityHint("新照片加入当前底片一起分析，原草稿会保留")
                    if edit.layout == .triptych, let options = room.direction?.triptychOptions.filter({ edit.accepts($0) }),
                       options.contains(where: { $0 != edit.indices }) {
                        Menu {
                            ForEach(options.indices, id: \.self) { i in
                                let indices = options[i]
                                Button {
                                    room.change { $0.arrange(indices) }
                                } label: {
                                    let title = "整套 " + indices.map { String($0 + 1) }.joined(separator: " / ")
                                    if edit.indices == indices { Label(title, systemImage: "checkmark") }
                                    else { Text(title) }
                                }
                            }
                        } label: {
                            Label("整套换片，可撤销", systemImage: "rectangle.stack")
                        }
                    }
                    Button("检查更优搭配", systemImage: "wand.and.stars") { room.remix(onlyIfBetter: true) }
                        .disabled(room.busy || edit.locks.count == edit.indices.count)
                        .accessibilityHint("比较其他组合，只有技术检查更高才替换原版")
                }
                Section("换一组照片") {
                    Button { room.chooseNext(.today, layout: edit.layout) } label: {
                        Label("只用今天的实况", systemImage: "sun.max")
                    }
                    .disabled(!interactive || room.busy || room.planning || room.recordingPin)
                    .accessibilityIdentifier("proof.scope.today")
                    .accessibilityHint("新建一组，只分析今天拍摄的实况，当前草稿会保留")
                    Button { room.chooseNext(.week, layout: edit.layout) } label: {
                        Label("近 7 天的实况", systemImage: "calendar")
                    }
                    .disabled(!interactive || room.busy || room.planning || room.recordingPin)
                    .accessibilityIdentifier("proof.scope.week")
                    .accessibilityHint("新建一组，只分析近 7 天拍摄的实况，当前草稿会保留")
                    Button { room.chooseNext(.favorites, layout: edit.layout) } label: {
                        Label("收藏里的实况", systemImage: "heart")
                    }
                    .disabled(!interactive || room.busy || room.planning || room.recordingPin)
                    .accessibilityIdentifier("proof.scope.favorites")
                    .accessibilityHint("新建一组，只分析已收藏的实况，当前草稿会保留")
                    Button { room.chooseNext(layout: edit.layout) } label: {
                        Label("从相册另选一组", systemImage: "photo.on.rectangle")
                    }
                    .disabled(!interactive || room.busy || room.planning || room.recordingPin)
                    .accessibilityIdentifier("proof.scope.picker")
                    .accessibilityHint("用系统选片器另选实况新建一组，当前草稿会保留")
                }
                Section("调整") {
                    Menu {
                        ForEach(edit.indices.indices.reversed(), id: \.self) { i in
                            Button("调整第 \(i + 1) 格") { selectPanel(i) }
                        }
                    } label: {
                        Label("调整某一格", systemImage: "slider.horizontal.3")
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if compact, room.draft?.session.undoKind == nil {
                        Image(systemName: "film")
                    }
                    Text("换片")
                }.adjustmentTarget(compact)
            }
            .accessibilityLabel("换片、取景与调帧")
            .disabled(!canEditPanels)
            if let undo = room.draft?.session.undoKind {
                Rectangle().fill(.primary.opacity(0.35)).frame(width: 1, height: 18)
                    .padding(.horizontal, 4).accessibilityHidden(true)
                if room.saved {
                    Menu {
                        Section("相册里的作品会保留") {
                            Button(undo.title, systemImage: "arrow.uturn.backward") {
                                room.undo()
                            }
                        }
                    } label: {
                        Text("历史").adjustmentTarget(compact)
                    }
                    .accessibilityIdentifier("proof.history")
                    .accessibilityHint(undo.title)
                } else {
                    Button { room.undo() } label: {
                        Text("撤销").adjustmentTarget(compact)
                    }
                    .accessibilityIdentifier("proof.undo")
                    .accessibilityLabel(undo.title)
                }
            }
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(.plain)
        .frame(minHeight: compact ? 50 : 44)
        .filmGlass()
    }

    private var layoutChoices: some View {
        ForEach(PrintLayout.allCases, id: \.self) { layout in
            Button(layout.title) { room.change { $0.select(layout) } }
        }
    }

    private func markFrames(for layout: PrintLayout) -> [CGRect] {
        if layout == edit.layout, canEditPanels { return panels }
        if let other = room.draft?.session.edit(for: layout), let direction = room.direction {
            let tall = Set(other.indices.indices.filter { slot in
                let index = other.indices[slot]
                return direction.shots.indices.contains(index) && direction.shots[index].prefersPortrait
            })
            return PrintGeometry.frames(layout, count: other.indices.count, tall: tall)
        }
        return PrintGeometry.frames(layout, count: layout.slots.lowerBound)
    }

    private var layoutPicker: some View {
        Button {
            room.playing = false
            touch += 1
            choosingLayout = true
        } label: {
            HStack(spacing: 5) {
                LayoutMark(layout: edit.layout, frames: markFrames(for: edit.layout)).frame(width: 15, height: 20)
                Text(edit.layout.title).font(.footnote.weight(.medium)).fixedSize()
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Capsule())
        }
        .filmGlass().disabled(!interactive)
        .accessibilityLabel(edit.layout.title)
        .accessibilityHint("选择母版，也可以横滑照片")
        .accessibilityAddTraits(.isSelected)
        .popover(isPresented: $choosingLayout, arrowEdge: .top) {
            marks(captions: true).padding(.horizontal, 8).padding(.vertical, 12)
                .roomPrivacy()
                .presentationCompactAdaptation(.popover)
                .preferredColorScheme(.dark)
        }
    }

    private var layouts: some View {
        marks(captions: false).padding(3).filmGlass().disabled(!interactive)
    }

    private func marks(captions: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(PrintLayout.allCases, id: \.self) { layout in
                let chosen = layout == edit.layout
                Button {
                    choosingLayout = false
                    room.change { $0.select(layout) }
                } label: {
                    VStack(spacing: 5) {
                        LayoutMark(layout: layout, frames: markFrames(for: layout)).frame(width: 20, height: 26)
                            .foregroundStyle(chosen ? Darkroom.canvas : Darkroom.paper)
                            .frame(width: 40, height: 40)
                            .background(chosen ? Darkroom.paper : .clear, in: Circle())
                        if captions {
                            Text(layout.title).font(.caption.weight(.medium))
                                .foregroundStyle(Darkroom.paper)
                        }
                    }
                    .frame(width: captions ? 71 : 44)
                    .target()
                }.accessibilityLabel(layout.title).accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }.buttonStyle(.plain).disabled(!interactive)
    }

    private var rail: some View {
        MoodRail(mood: edit.mood, sliding: $railActive, snapshot: { room.draft?.session }) { value, origin in
            room.change { session in
                if let origin { session.setMood(value, startingAt: origin) }
                else { session.setMood(value) }
            }
        }.disabled(!interactive)
    }

    private var save: some View {
        Button {
            guard room.live != nil, interactive else { return }
            if room.saved { room.playing = false; sharing = true }
            else { room.save() }
        } label: {
            Label(room.saved ? "分享" : "保存", systemImage: room.saved ? "square.and.arrow.up" : "square.and.arrow.down")
                .labelStyle(.titleAndIcon).font(.subheadline.bold()).fixedSize()
                .frame(minWidth: 56, minHeight: 32)
                .opacity(room.saving ? 0 : 1)
                .overlay { if room.saving { ProgressView().tint(.white) } }
        }
        .buttonStyle(.glassProminent).buttonBorderShape(.capsule).frame(minHeight: 44)
        .tint(room.saved ? Darkroom.paper : Darkroom.amber)
        .foregroundStyle(room.live == nil || !interactive ? Darkroom.paper : .black)
        .disabled(room.saving || room.live == nil || !interactive)
        .accessibilityLabel(room.saved ? "分享已保存的版本" : "保存实况到照片")
        .accessibilityIdentifier("proof.save")
    }
}

extension PrintSession.UndoKind {
    var title: String {
        switch self {
        case .replacement: "撤销上次换格"
        case .lock: "撤销上次锁定调整"
        case .mood: "撤销上次氛围调整"
        case .frame: "撤销上次调帧"
        case .crop: "撤销上次取景"
        case .sound: "撤销上次原声调整"
        }
    }
}

/// In the scrolling layout an eager pan or zero-distance drag can consume
/// every vertical swipe. A stationary press yields to the scroll view on movement.
struct ProofHold: UIGestureRecognizerRepresentable {
    let change: (Bool) -> Void

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let hold = UILongPressGestureRecognizer()
        hold.minimumPressDuration = 0.28
        hold.allowableMovement = 12
        return hold
    }

    func handleUIGestureRecognizerAction(_ hold: UILongPressGestureRecognizer, context: Context) {
        switch hold.state {
        case .began: change(true)
        case .cancelled, .ended, .failed: change(false)
        default: break
        }
    }
}

private struct ProofSwipe: UIGestureRecognizerRepresentable {
    let direction: UISwipeGestureRecognizer.Direction
    let select: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UISwipeGestureRecognizer {
        let swipe = UISwipeGestureRecognizer()
        swipe.direction = direction
        return swipe
    }

    func handleUIGestureRecognizerAction(_ swipe: UISwipeGestureRecognizer, context: Context) {
        if swipe.state == .ended { select() }
    }
}

private struct LayoutMark: Shape {
    let layout: PrintLayout
    let frames: [CGRect]
    func path(in rect: CGRect) -> Path {
        var path = Path()
        // Three contact prints otherwise collapse into the same glyph as a triptych.
        let perforated = layout == .contact && frames.count == 3
        let canvas = rect.insetBy(dx: perforated ? 3 : 0, dy: 0)
        if perforated {
            let pitch = rect.height / 6
            for x in [rect.minX, rect.maxX - 2] {
                for slot in 0..<6 {
                    let y = rect.minY + (CGFloat(slot) + 0.5) * pitch
                    path.addRect(CGRect(x: x, y: y - 1, width: 2, height: 2))
                }
            }
        }
        for frame in frames {
            let box = frame.applying(CGAffineTransform(scaleX: canvas.width / 1080, y: canvas.height / 1920))
                .offsetBy(dx: canvas.minX, dy: canvas.minY)
            path.addRoundedRect(in: box.insetBy(dx: 0.8, dy: 0.8), cornerSize: CGSize(width: 1, height: 1))
        }
        return path
    }
}

private struct MoodRail: View {
    let mood: Mood
    let sliding: GestureState<Bool>
    let snapshot: () -> PrintSession?
    let select: (Mood, PrintSession?) -> Void
    @State private var origin: PrintSession?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type
    private var index: Int { Mood.allCases.firstIndex(of: mood) ?? 0 }
    // At the 220 pt minimum, five 44 pt zones meet at the midpoints.
    // Use the same inset to draw and hit-test the two end stops.
    private var inset: CGFloat { type.isAccessibilitySize ? 22 : 12 }

    var body: some View {
        VStack(spacing: 2) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 5) {
                    Text(mood.title).font(.footnote.weight(.medium))
                    Text("\(index + 1)/5").font(.caption.monospacedDigit()).foregroundStyle(.primary.opacity(0.8))
                }.fixedSize()
                Text(mood.title).font(.footnote.weight(.medium))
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
            }.frame(height: 18).padding(.horizontal, inset)
        }
        .frame(minWidth: 92, minHeight: 50).contentShape(Capsule()).filmGlass()
        .overlay {
            GeometryReader { box in
                Color.clear.contentShape(Rectangle()).gesture(
                    DragGesture(minimumDistance: 0)
                        .updating(sliding) { _, active, _ in active = true }
                        .onChanged { value in
                            if origin == nil { origin = snapshot() }
                            let ratio = (value.location.x - inset) / max(1, box.size.width - 2 * inset)
                            let next = Int((4 * min(1, max(0, ratio))).rounded())
                            if let origin, snapshot()?.current.mood != Mood.allCases[next] {
                                select(Mood.allCases[next], origin)
                            }
                        }
                        .onEnded { _ in origin = nil }
                )
            }
        }
        .onChange(of: sliding.wrappedValue) { _, active in if !active { origin = nil } }
        .accessibilityElement(children: .ignore).accessibilityLabel("氛围")
        .accessibilityValue("\(mood.title)，第 \(index + 1) 档，共五档")
        .accessibilityAdjustableAction { direction in
            let step = direction == .increment ? 1 : -1
            select(Mood.allCases[min(4, max(0, index + step))], nil)
        }
    }
}

struct LiveSurface: UIViewRepresentable {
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
    func adjustmentTarget(_ compact: Bool) -> some View {
        fixedSize().padding(.horizontal, compact ? 6 : 9).target()
            .frame(maxWidth: compact ? .infinity : nil).contentShape(Rectangle())
    }
    func printCaption() -> some View {
        padding(.horizontal, 12).padding(.vertical, 6)
            .background(Darkroom.canvas, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

extension View {
    func filmGlass() -> some View { modifier(FilmGlass()) }
}

private struct FilmGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    func body(content: Content) -> some View {
        Group {
            if opaque { content.background(Darkroom.canvas, in: Capsule()) }
            else { content.glassEffect(.regular, in: .capsule) }
        }
        .overlay { if contrast == .increased { Capsule().stroke(.white, lineWidth: 1).allowsHitTesting(false) } }
    }
}
