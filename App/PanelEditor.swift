import AgentHarness
import DesignSystem
import FilmRenderer
import MediaEngine
import SwiftUI

/// The whole print stays visible. Only the active panel accepts transforms.
/// Gesture samples never go through the history stack or the video encoder.
struct PanelEditor: View {
    @Bindable var room: Room
    let edit: PrintEdit
    let slot: Int
    let select: (Int?) -> Void
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @State private var timeline = false
    @State private var showAll = false
    private var locked: Bool { edit.locks.contains(slot) }
    private var allPhotos: Bool { showAll || room.count == edit.indices.count }

    @State private var previewTime: Double?
    @State private var checking: FrameChoice?
    @State private var unreadable = false
    @State private var frames = [CGImage]()
    @State private var proxy: CGImage?
    @State private var settling: PendingCrop?
    @State private var failed = false
    @State private var holding = false
    @GestureState private var movement: TileCrop?
    @GestureState private var touching = false

    private var index: Int { edit.indices[slot] }
    private var shot: Moment? { room.direction?.shots[index] }
    private var ready: Bool {
        room.displayedEdit == edit && room.displayedExposures.indices.contains(slot)
            && !room.closing && !room.saving && phase == .active
    }
    private var candidates: [Int] { room.candidates(for: slot, all: allPhotos) }
    private var geometry: CropGeometry? {
        guard ready, let size = shot?.uprightSize else { return nil }
        let exposure = room.displayedExposures[slot]
        if let geometry = exposure.geometry { return geometry }
        return try? CropGeometry(source: size, panel: room.displayedPanels[slot],
                                 people: exposure.protectedArea, focus: exposure.focalArea)
    }
    private var strip: FrameStripScale {
        FrameStripScale(range: 0.9...max(0.9, (shot?.duration ?? 1.8) - 0.9))
    }
    private var adjustable: Bool { strip.range.upperBound - 0.9 >= 1.0 / 30 - 0.00001 }
    private var time: Double { previewTime ?? edit.peaks[index] ?? shot?.peak ?? 0.9 }
    private var current: TileCrop? { edit.crop(slot: slot) }
    private var override: Bool { current != nil || edit.peaks[index] != nil }

    var body: some View {
        VStack(spacing: 6) {
            header
            if type.isAccessibilitySize {
                ScrollView {
                    canvas.frame(height: 304)
                    tools
                }
            } else {
                canvas
                tools
            }
        }
        .background(Darkroom.canvas.ignoresSafeArea())
        .buttonStyle(.plain)
        .task(id: checking) {
            guard let choice = checking else { return }
            defer { if choice == checking { checking = nil; previewTime = nil } }
            do {
                guard let url = room.movie(for: choice.source) else { throw PhotoIssue.invalid }
                // Sparse motion checks cannot guarantee that this exact instant
                // decodes. Keep the previous draft untouched on failure.
                _ = try await Loupe.frame(url, time: choice.time, maximum: 320)
                try Task.checkCancellation()
                guard checking == choice, ready, room.edit == choice.edit, slot == choice.slot,
                      timeline, phase == .active else { return }
                room.seek(choice.time, slot: choice.slot)
            } catch {
                if !Task.isCancelled && checking == choice { unreadable = true }
            }
        }
        .onChange(of: phase) { _, state in
            if state != .active { endHold(); previewTime = nil; settling = nil; checking = nil }
        }
        .onChange(of: edit) { _, _ in previewTime = nil; checking = nil; unreadable = false }
        .onChange(of: slot) { _, _ in timeline = false; showAll = false; previewTime = nil; settling = nil; checking = nil }
        .onChange(of: room.displayedEdit) { _, _ in settling = nil }
        .onDisappear { endHold() }
        .task(id: ProxyKey(slot: slot, edit: edit, ready: ready)) {
            proxy = nil
            failed = false
            guard ready else { return }
            do {
                let image = try await room.proxy(for: slot)
                guard !Task.isCancelled, ready else { return }
                proxy = image
            } catch {
                if !Task.isCancelled && ready { failed = true }
            }
        }
        .task(id: ready && timeline && adjustable ? index : nil) {
            frames = []
            guard ready, timeline, adjustable else { return }
            if let samples = try? await room.strip(for: slot, scale: strip), !Task.isCancelled, ready {
                frames = samples
            }
        }
    }

    // Keep the last gesture visible until the finished proof replaces it.
    private struct PendingCrop {
        let edit: PrintEdit
        let geometry: CropGeometry
        let image: CGImage
    }

    private struct FrameChoice: Equatable {
        let id = UUID()
        let edit: PrintEdit
        let slot: Int
        let source: Int
        let time: Double
    }

    private struct ProxyKey: Equatable {
        let slot: Int
        let edit: PrintEdit
        let ready: Bool
    }

    private var header: some View {
        HStack(spacing: 4) {
            Button { room.undo() } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
            }
            .accessibilityLabel(room.draft?.session.undoKind?.title ?? "撤销")
            .disabled(room.draft?.session.canUndo != true)
            Button { room.playing.toggle() } label: {
                if room.live != nil {
                    Image(systemName: room.playing ? "stop.fill" : "livephoto").frame(width: 44, height: 44)
                } else { ProgressView().frame(width: 44, height: 44) }
            }
            .disabled(room.live == nil)
            .accessibilityLabel(room.live == nil ? "显影中" : room.playing ? "停止播放" : "播放实况")
            Spacer(minLength: 0)
            Menu {
                ForEach(edit.indices.indices, id: \.self) { i in
                    Button("第 \(i + 1) 格") { select(i) }
                }
            } label: {
                HStack(spacing: 4) {
                    Text("第 \(slot + 1) 格").font(.subheadline.weight(.medium))
                    Image(systemName: "chevron.down").font(.caption)
                }.frame(minWidth: 44, minHeight: 44)
            }
            Spacer(minLength: 0)
            Button { room.toggleLock(slot) } label: {
                Image(systemName: locked ? "lock.fill" : "lock.open")
                    .foregroundStyle(locked ? Darkroom.amber : Darkroom.paper)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel(locked ? "解锁这一格" : "锁定这一格")
            .accessibilityIdentifier("panel.lock")
            .disabled(!ready || room.busy || room.recordingPin)
            Menu {
                Button("还原这格的建议", systemImage: "arrow.counterclockwise") {
                    room.change { $0.restorePanel(slot) }
                }.disabled(!override)
                Button("查看原幅与精细调帧", systemImage: "viewfinder") {
                    endHold()
                    room.adjusting = slot
                }
                if let geometry {
                    let step = geometry.panel.width * 0.05
                    Section("移动画面") {
                        nudge("向左", dx: -step, dy: 0, in: geometry)
                        nudge("向右", dx: step, dy: 0, in: geometry)
                        nudge("向上", dx: 0, dy: -step, in: geometry)
                        nudge("向下", dx: 0, dy: step, in: geometry)
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .accessibilityLabel("调整位置、精细调帧或还原建议")
            .disabled(!ready)
            Button { select(nil) } label: {
                Image(systemName: "checkmark").bold().foregroundStyle(Darkroom.amber)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("完成调整")
            .accessibilityIdentifier("panel.done")
        }
        .disabled(checking != nil)
        .font(type.isAccessibilitySize ? .system(size: 21) : .body)
        .padding(.horizontal, 10)
    }

    private func nudge(_ title: String, dx: CGFloat, dy: CGFloat, in geometry: CropGeometry) -> some View {
        let next = geometry.adjust(current, translation: CGSize(width: dx, height: dy), magnification: 1)
        return Button(title) { commit(next) }.disabled(next == current)
    }

    private var canvas: some View {
        GeometryReader { box in
            let scale = min(box.size.width / 1080, box.size.height / 1920)
            ZStack(alignment: .topLeading) {
                if let image = room.preview {
                    Image(decorative: image, scale: 1).resizable()
                }
                if let live = room.live {
                    LiveSurface(photo: live, muted: !room.hasSound, playing: $room.playing)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
                if !ready, let settling, settling.edit == edit, phase == .active {
                    let panel = settling.geometry.panel
                    proxyTile(settling.image, placement: settling.geometry.resolve(current).image, scale: scale)
                        .frame(width: panel.width * scale, height: panel.height * scale)
                        .clipped()
                        .position(x: panel.midX * scale, y: panel.midY * scale)
                        .allowsHitTesting(false)
                }
                if ready && !room.playing {
                    ForEach(Array(room.displayedPanels.enumerated()), id: \.offset) { i, panel in
                        let target = CGSize(width: panel.width * scale, height: panel.height * scale)
                        Group {
                            if i == slot, let geometry {
                                tile(geometry: geometry, scale: scale)
                            } else {
                                Button { select(i) } label: {
                                    Color.clear.contentShape(Rectangle())
                                }.accessibilityLabel("调整第 \(i + 1) 格")
                            }
                        }
                        .frame(width: target.width, height: target.height)
                        .position(x: panel.midX * scale, y: panel.midY * scale)
                    }
                }
            }
            .frame(width: scale * 1080, height: scale * 1920)
            .contentShape(Rectangle())
            .clipped()
            .gesture(ProofHold { active in
                if active, room.live != nil, !touching {
                    holding = true
                    room.playing = true
                } else if !active && holding { endHold() }
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func endHold() {
        holding = false
        room.playing = false
    }

    private func proxyTile(_ image: CGImage, placement: CGRect, scale: CGFloat) -> some View {
        Darkroom.canvas.overlay {
            Image(decorative: image, scale: 1).resizable()
                .frame(width: placement.width * scale, height: placement.height * scale)
                .position(x: placement.midX * scale, y: placement.midY * scale)
        }
    }

    private func tile(geometry: CropGeometry, scale: CGFloat) -> some View {
        let frame = geometry.resolve(touching ? movement : current).image
        let nearest = strip.nearest(to: time)
        let image = previewTime != nil && frames.indices.contains(nearest) ? frames[nearest] : touching ? proxy : nil
        return ZStack {
            if let image {
                proxyTile(image, placement: frame, scale: scale)
            } else { Color.clear }
            Rectangle().strokeBorder(Darkroom.amber, lineWidth: 1.5)
            if touching {
                GridLines().stroke(.white.opacity(0.48), lineWidth: 0.5)
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .gesture(transform(in: geometry, scale: scale), isEnabled: proxy != nil && !voiceOver && !switchControl)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("第 \(slot + 1) 格的取景")
        .accessibilityValue(geometry.resolve(current).zoom.formatted(.percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { action in
            zoom(action == .increment ? 1.08 : 1 / 1.08, in: geometry)
        }
        .accessibilityIdentifier("panel.crop")
    }

    private func transform(in geometry: CropGeometry, scale: CGFloat) -> some Gesture {
        let both = DragGesture(minimumDistance: 4)
            .simultaneously(with: MagnifyGesture(minimumScaleDelta: 0.01))
        func result(_ value: SimultaneousGesture<DragGesture, MagnifyGesture>.Value) -> TileCrop? {
            let drag = value.first?.translation ?? .zero
            let anchor = value.second?.startAnchor ?? .center
            return geometry.adjust(current,
                translation: CGSize(width: drag.width / scale, height: drag.height / scale),
                magnification: value.second?.magnification ?? 1, anchor: CGPoint(x: anchor.x, y: anchor.y))
        }
        return both.updating($movement) { value, state, _ in state = result(value) }
            .updating($touching) { _, active, _ in active = true }
            .onEnded { value in commit(result(value)) }
    }

    private func zoom(_ amount: CGFloat, in geometry: CropGeometry) {
        commit(geometry.adjust(current, translation: .zero, magnification: amount))
    }

    private func commit(_ crop: TileCrop?) {
        guard ready, room.edit == edit, !room.playing, crop != current else { return }
        let guide = geometry
        room.change { $0.setCrop(crop, slot: slot) }
        if let guide, let proxy, let updated = room.edit, updated != edit {
            settling = PendingCrop(edit: updated, geometry: guide, image: proxy)
        }
    }

    @ViewBuilder private var sourceControls: some View {
        if room.count > edit.indices.count {
            Picker("候选照片", selection: $showAll) {
                Text("推荐").tag(false)
                Text("全部 · " + String(room.count)).tag(true)
            }.pickerStyle(.segmented).frame(maxWidth: 220, minHeight: 44)
        } else {
            Text("全部 " + String(room.count) + " 张已入画").font(.subheadline)
        }
        Button { room.addPhotos(slot: slot) } label: {
            Label(room.count < 30 ? "相册换入" : "已满 30 张", systemImage: "plus")
                .font(.subheadline.weight(.medium)).frame(minHeight: 44)
        }.disabled(!room.canAdd).foregroundStyle(Darkroom.amber)
        .accessibilityHint("第一张新照片替换当前格，其余加入底片，原草稿会保留")
        .accessibilityIdentifier("panel.add")
    }

    private var tools: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Picker("调整内容", selection: $timeline) {
                    Text("取景").tag(false)
                    Text("调帧").tag(true)
                }.pickerStyle(.segmented).frame(maxWidth: 230, minHeight: 44)
                if !timeline, let geometry {
                    Button { zoom(1 / 1.12, in: geometry) } label: {
                        Image(systemName: "minus.magnifyingglass").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("缩小画面")
                    .disabled(geometry.resolve(current).zoom <= 1)
                    Button { zoom(1.12, in: geometry) } label: {
                        Image(systemName: "plus.magnifyingglass").frame(width: 44, height: 44)
                    }
                    .accessibilityLabel("放大画面")
                    .disabled(geometry.resolve(current).zoom >= geometry.maximumZoom)
                }
            }
            Group {
                if timeline {
                    if adjustable {
                        FrameStrip(images: frames, time: Binding(get: { time }, set: {
                            checking = nil
                            unreadable = false
                            previewTime = $0
                        }), scale: strip, commit: { value in
                            guard ready, room.edit == edit else { previewTime = nil; return }
                            if FrameStripScale.sameMoment(value, shot?.peak ?? 0.9) {
                                previewTime = nil
                                room.seek(nil, slot: slot)
                            } else {
                                checking = FrameChoice(edit: edit, slot: slot, source: index, time: value)
                            }
                        })
                    } else { Text("可调时间不足一帧，已保留当前时刻。").font(.footnote) }
                } else if locked {
                    Button("已锁定 · 点此解锁") { room.toggleLock(slot) }
                        .frame(minHeight: 44).foregroundStyle(Darkroom.amber)
                        .disabled(room.busy || room.recordingPin)
                } else {
                    VStack(spacing: 4) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) { sourceControls }
                            VStack(spacing: 4) { sourceControls }
                        }
                        Alternatives(room: room, slot: slot, indices: candidates, selectedIndex: index)
                    }
                }
            }.frame(minHeight: 52)
            Text(unreadable ? "读不到这一帧，已保留原时刻。请换一帧。" :
                timeline ? "\(time.formatted(.number.precision(.fractionLength(2)))) 秒 · 更多菜单可逐帧微调" :
                failed ? "预览暂不可用，可通过更多菜单调整位置" :
                locked ? "重新搭配会保留这一格" :
                allPhotos ? "轻点换片 · 已入画的照片可对调" : "推荐与其他格相配的照片 · 轻点换片")
                .font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16).padding(.bottom, 8)
        .disabled(!ready || room.playing)
        .onChange(of: timeline) { _, _ in previewTime = nil; checking = nil; unreadable = false }
    }
}

private struct GridLines: Shape {
    func path(in rect: CGRect) -> Path {
        var result = Path()
        for step in [CGFloat(1) / 3, CGFloat(2) / 3] {
            result.move(to: CGPoint(x: rect.width * step, y: 0))
            result.addLine(to: CGPoint(x: rect.width * step, y: rect.height))
            result.move(to: CGPoint(x: 0, y: rect.height * step))
            result.addLine(to: CGPoint(x: rect.width, y: rect.height * step))
        }
        return result
    }
}

private struct Alternatives: View {
    let room: Room
    let slot: Int
    let indices: [Int]
    let selectedIndex: Int
    @State private var scrollTarget: Int?
    @Environment(\.scenePhase) private var phase
    private struct Thumbnail: Hashable {
        let index: Int
        let time: Double
    }

    private var keys: [Thumbnail] {
        guard phase == .active, let edit = room.edit, let direction = room.direction else { return [] }
        return indices.map { Thumbnail(index: $0, time: edit.selectedTime(for: $0) ?? direction.shots[$0].peak) }
    }

    @State private var thumbnails = [Thumbnail: CGImage]()

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(keys, id: \.index) { key in
                    let i = key.index
                    let selected = selectedIndex == i
                    let occupied = room.edit?.indices.firstIndex(of: i)
                    let pinned = occupied.map { room.edit?.locks.contains($0) == true } ?? false
                    Button { room.choose(i, slot: slot) } label: {
                        ZStack {
                            if let image = thumbnails[key] {
                                Image(decorative: image, scale: 1).resizable().scaledToFit()
                            } else { Text("\(i + 1)").font(.footnote) }
                        }
                        .frame(width: 68, height: 48)
                        .background(Color.secondary.opacity(0.12))
                        .overlay { if selected { Rectangle().strokeBorder(Darkroom.amber, lineWidth: 2) } }
                        .overlay(alignment: .bottomTrailing) {
                            if let occupied, !selected {
                                Image(systemName: pinned ? "lock.fill" : String(occupied + 1) + ".circle.fill")
                                    .font(.caption).padding(3).background(.black.opacity(0.7))
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("导入第 \(i + 1) 张")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityHint(pinned ? "此照片已锁定" : occupied != nil ? "与当前格交换位置" : "换到当前格")
                    .disabled(selected || pinned)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollPosition(id: $scrollTarget, anchor: .center)
        .onChange(of: slot, initial: true) { _, _ in scrollTarget = selectedIndex }
        .task(id: keys) {
            let requested = keys
            thumbnails = thumbnails.filter { requested.contains($0.key) }
            for key in requested where thumbnails[key] == nil {
                guard !Task.isCancelled, let url = room.movie(for: key.index) else { return }
                let image = try? await Loupe.frame(url, time: key.time, maximum: 160)
                guard !Task.isCancelled, phase == .active, requested == keys else { return }
                thumbnails[key] = image
            }
        }
    }
}
