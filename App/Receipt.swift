import AVFoundation
import AgentHarness
import DesignSystem
import MediaEngine
import SwiftUI

struct Receipt: View {
    let room: Room
    let edit: PrintEdit
    enum Action { case save, share }
    let request: (Action) -> Void
    let inspect: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var autoSheet = false
    @State private var showAutoInvite = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Triptych").font(Darkroom.title)
                    Spacer()
                    Text(room.saved ? "已存入" : room.live != nil ? "尚未保存" : "预览")
                        .font(.headline).foregroundStyle(.red)
                        .padding(6).overlay { RoundedRectangle(cornerRadius: 5).stroke(.red, lineWidth: 2) }
                        .rotationEffect(.degrees(-10))
                }
                Text("救片小票").font(.headline)
                Text(room.saved ? "已在照片中，可以分享。" : room.live != nil ? "已显影，还没有保存到照片。" : "预览准备中。")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
                if !room.pending {
                    let saved = room.saved
                    Button { request(saved ? .share : .save) } label: {
                        Label(saved ? "分享实况照片" : "保存实况到照片",
                              systemImage: saved ? "square.and.arrow.up" : "square.and.arrow.down")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                            .foregroundStyle(.white).background(Darkroom.canvas, in: Capsule())
                    }
                    .disabled(room.live == nil || room.saving || room.closing)
                    .accessibilityIdentifier(saved ? "receipt.share" : "receipt.save")
                }
                LabeledContent("母版", value: edit.layout.title)
                LabeledContent("选入", value: "\(edit.indices.count) / \(room.count)")
                LabeledContent("氛围", value: edit.mood.title)
                if let review = room.review {
                    let prefix = room.improvedFrom.map { String($0) + " → " } ?? ""
                    LabeledContent("封面技术检查", value: prefix + String(review.score) + " 分")
                    Text("仅检查封面曝光、取景、色调与细节，是本地参考分，不代表审美质量。只在本机检查。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !review.dividedSlots.isEmpty {
                        Text("第 " + review.dividedSlots.map { String($0 + 1) }.joined(separator: "、") + " 格可能已有分隔线，可查看后换一张原片。")
                            .font(.footnote)
                        HStack(spacing: 8) {
                            ForEach(review.dividedSlots, id: \.self) { slot in
                                Button("查看第 \(slot + 1) 格") { inspect(slot) }
                                    .font(.footnote.weight(.medium))
                                    .padding(.horizontal, 12).frame(minHeight: 44)
                                    .background(Darkroom.canvas.opacity(0.08), in: Capsule())
                                    .accessibilityIdentifier("receipt.inspect.\(slot)")
                            }
                        }
                    }
                    if !edit.locks.isEmpty {
                        Text("已锁定第 " + edit.locks.sorted().map { String($0 + 1) }.joined(separator: "、") + " 格")
                    }
                }
                if let slot = room.soundSlot {
                    LabeledContent("原声", value: edit.muted ? "静音" : "第 \(slot + 1) 格")
                } else { LabeledContent("原声", value: "无原声") }
                Divider()
                if let direction = room.direction {
                    ForEach(edit.indices.indices, id: \.self) { slot in
                        let index = edit.indices[slot]
                        let moment = direction.shots[index]
                        let time = edit.peaks[index] ?? moment.peak
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                source(index, slot: slot)
                                Spacer()
                                mark(time, moment: moment)
                            }
                            VStack(alignment: .leading) {
                                source(index, slot: slot)
                                mark(time, moment: moment)
                            }
                        }
                    }
                }
                Text(edit.layout == .best ? "时间从原片动态开始算起。" : "由多个真实时刻合成。时间从每段原片的动态开始算起。")
                    .font(.footnote)
                Toggle(isOn: Binding(get: { room.learnsMood }, set: room.rememberMood)) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("记住常用氛围").font(.body)
                        Text("仅在本机参考最近 8 次保存，为新稿预选氛围。关闭即清除。")
                            .font(.footnote)
                    }
                }
                .frame(minHeight: 44)
                .disabled(room.updatingPreference || room.saving)
                .accessibilityIdentifier("receipt.preference")
                if showAutoInvite {
                    Divider()
                    Button { autoSheet = true } label: {
                        HStack(spacing: 8) {
                            Text("下次也帮我选").font(.body.weight(.medium))
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("打开自动出片设置。只在本机挑选，不会自动存到相册。")
                    .accessibilityIdentifier("receipt.auto")
                }
                Button { dismiss() } label: {
                    Text("收好小票").font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                }.buttonStyle(.plain)
            }
            .padding(24)
            .background(Darkroom.paper)
            Teeth().fill(Darkroom.paper).frame(height: 6).padding(.top, -9)
        }
        .foregroundStyle(Darkroom.canvas)
        .background(Darkroom.canvas)
        .preferredColorScheme(.light)
        .sheet(isPresented: $autoSheet) {
            AutoSheet(room: room).preferredColorScheme(.dark).roomPrivacy()
        }
        .task(id: room.saved) {
            guard room.saved, !showAutoInvite, !room.autoEnabled, !room.autoInvitationSeen else { return }
            showAutoInvite = true
            await room.markAutoInvitationSeen()
        }
    }

    private func source(_ index: Int, slot: Int) -> some View {
        HStack(spacing: 12) {
            if let preview = room.preview, room.live != nil, room.displayedPanels.indices.contains(slot) {
                ReceiptFrame(image: preview, panel: room.displayedPanels[slot])
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("第 \(slot + 1) 格").font(.callout.weight(.medium))
                Text("导入第 \(index + 1) 张").font(.caption).foregroundStyle(Darkroom.canvas.opacity(0.68))
            }
        }
    }

    private func mark(_ time: Double, moment: Moment) -> some View {
        VStack(alignment: .trailing, spacing: 3) {
            Text(time.formatted(.number.precision(.fractionLength(2))) + " s").monospacedDigit()
            if let cover = moment.cover, abs(time - cover) >= 0.01 {
                let delta = abs(time - cover).formatted(.number.precision(.fractionLength(2)))
                Text(time < cover ? "比原封面早 \(delta) 秒" : "比原封面晚 \(delta) 秒").font(.caption)
            }
        }
    }
}

private struct ReceiptFrame: View {
    let image: CGImage
    let panel: CGRect
    @State private var frame: CGImage?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            if let frame {
                Image(decorative: frame, scale: 1).resizable().scaledToFit()
            }
        }
        .frame(width: 56, height: 56)
        .task(id: phase == .active ? ObjectIdentifier(image) : nil) {
            frame = nil
            guard phase == .active else { return }
            let crop = await Self.crop(image, to: panel)
            if !Task.isCancelled { frame = crop }
        }
        .accessibilityHidden(true)
    }

    @concurrent private static func crop(_ image: CGImage, to panel: CGRect) async -> CGImage? {
        let pixels = panel.applying(CGAffineTransform(
            scaleX: CGFloat(image.width) / 1080, y: CGFloat(image.height) / 1920
        ))
        // Round inward so a fractional divider never includes a neighbour.
        let rect = CGRect(x: ceil(pixels.minX), y: ceil(pixels.minY),
                          width: floor(pixels.maxX) - ceil(pixels.minX),
                          height: floor(pixels.maxY) - ceil(pixels.minY))
        return image.cropping(to: rect)
    }
}

private struct Teeth: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .zero)
        for x in stride(from: 0, to: rect.width, by: 12) {
            path.addLine(to: .init(x: x + 6, y: 6))
            path.addLine(to: .init(x: x + 12, y: 0))
        }
        path.closeSubpath()
        return path
    }
}

struct FrameSheet: View {
    let room: Room
    let slot: Int
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var type

    // A manual pick at exactly the suggested time can have a different crop.
    // Validate the choice and not just the time displayed on the film strip.
    private struct Choice: Equatable { let manual: Double? }
    private struct Proof {
        let choice: Choice
        let image: CGImage
        let crop: CGRect
    }
    @State private var selection: Choice?
    @State private var proof: Proof?
    @State private var thumbnails: [CGImage] = []
    @State private var failed: Choice?
    @State private var original = false

    var body: some View {
        if let edit = room.edit, let direction = room.direction, edit.indices.indices.contains(slot) {
            let index = edit.indices[slot]
            let moment = direction.shots[index]
            let start = Choice(manual: edit.peaks[index])
            let choice = selection ?? start
            let time = choice.manual ?? moment.peak
            let range = 0.9...max(0.9, moment.duration - 0.9)
            let scale = FrameStripScale(range: range)
            let adjustable = range.upperBound - range.lowerBound >= (1 / 30.0) - 0.00001
            let ready = phase == .active && proof?.choice == choice
            let binding = Binding(get: { time }, set: { value in
                if !FrameStripScale.sameMoment(time, value) {
                    selection = Choice(manual: FrameStripScale.sameMoment(value, moment.peak) ? nil : value)
                }
            })
            ScrollView {
                VStack(spacing: 12) {
                    HStack {
                        Text("第 \(slot + 1) 格").font(.headline)
                        Spacer()
                        if !type.isAccessibilitySize { compare }
                        Spacer()
                        Text(time.formatted(.number.precision(.fractionLength(2))) + " s")
                            .font(.body.monospacedDigit()).foregroundStyle(Darkroom.amber)
                            .accessibilityLabel("关键帧 \(time.formatted(.number.precision(.fractionLength(2)))) 秒")
                    }.frame(minHeight: 44)
                    if type.isAccessibilitySize { compare }
                    ZStack {
                        if ready, let proof {
                            if original {
                                Image(decorative: proof.image, scale: 1).resizable().scaledToFit()
                                    .overlay { FramingMask(crop: proof.crop) }
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            } else {
                                PrintDetail(image: proof.image, crop: proof.crop)
                            }
                        } else if phase == .active {
                            if failed == choice {
                                Text("无法预览这一帧").font(.callout)
                            } else if thumbnails.indices.contains(scale.nearest(to: time)) {
                                Image(decorative: thumbnails[scale.nearest(to: time)], scale: 1)
                                    .resizable().scaledToFit()
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                            } else { ProgressView() }
                        }
                    }
                    .frame(maxWidth: .infinity).frame(height: 270)
                    // Clipping the enlarged image does not limit its hit region.
                    .allowsHitTesting(false)
                    .task(id: phase == .active ? index : -1) {
                        thumbnails = []
                        guard phase == .active, adjustable, let url = room.movie(for: index) else { return }
                        if let frames = try? await Loupe.strip(url, scale: scale), !Task.isCancelled, phase == .active {
                            thumbnails = frames
                        }
                    }
                    .task(id: phase == .active ? choice : nil) {
                        guard phase == .active else { proof = nil; return }
                        failed = nil
                        guard proof?.choice != choice else { return }
                        guard let url = room.movie(for: index),
                              scale.accepts(time, automatic: choice.manual == nil) else {
                            failed = choice
                            return
                        }
                        do {
                            try await Task.sleep(for: .milliseconds(36))
                            let image = try await Loupe.frame(url, time: time)
                            try Task.checkCancellation()
                            guard phase == .active, (selection ?? start) == choice else { return }
                            let source = moment.uprightSize ?? CGSize(width: image.width, height: image.height)
                            let bounds = try await room.framing(at: choice.manual, slot: slot, source: source)
                            try Task.checkCancellation()
                            guard phase == .active, (selection ?? start) == choice else { return }
                            proof = Proof(choice: choice, image: image, crop: bounds)
                        } catch {
                            if !Task.isCancelled, phase == .active, (selection ?? start) == choice {
                                failed = choice
                            }
                        }
                    }
                    if adjustable {
                        HStack {
                            step(-1, time: binding, range: range)
                            FrameStrip(images: thumbnails, time: binding, scale: scale)
                            step(1, time: binding, range: range)
                        }
                    }
                    Text(hint(adjustable, ready: ready, failed: failed == choice))
                        .font(.footnote).foregroundStyle(.primary.opacity(0.85))
                    HStack {
                        Button("取消") { dismiss() }.frame(minWidth: 44, minHeight: 44)
                        Spacer(minLength: 4)
                        if adjustable || start.manual != nil {
                            Button(choice.manual == nil ? "已用建议帧" : "还原建议") { selection = Choice(manual: nil) }
                                .frame(minHeight: 44)
                                .disabled(choice.manual == nil)
                            Spacer(minLength: 4)
                        }
                        Button {
                            guard phase == .active, proof?.choice == choice else { return }
                            if choice != start { room.seek(choice.manual, slot: slot) }
                            dismiss()
                        } label: {
                            Text(adjustable || start.manual != nil ? "应用" : "完成")
                                .fontWeight(.semibold).foregroundStyle(.black)
                                .frame(minWidth: 48, minHeight: 30)
                        }
                        .buttonStyle(.glassProminent).controlSize(.large)
                        .disabled(!ready)
                    }
                }.padding(.horizontal, 20).padding(.vertical, 16)
            }
            .presentationDragIndicator(.visible)
            .tint(Darkroom.amber)
        }
    }

    private var compare: some View {
        Button { original.toggle() } label: {
            Label(original ? "放大取景" : "查看原幅", systemImage: original ? "viewfinder" : "rectangle.inset.filled")
                .font(.subheadline.weight(.medium)).frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .accessibilityIdentifier("frame.compare")
    }

    private func hint(_ adjustable: Bool, ready: Bool, failed: Bool) -> String {
        if failed { return "请选择其他时刻或取消。" }
        if !ready { return "正在核对取景…" }
        if !adjustable { return "可调范围不足一帧，保留当前时刻。" }
        return original ? "金框内为成片范围  ·  每次微调 1/30 秒" : "成片取景  ·  每次微调 1/30 秒"
    }

    private func step(_ amount: Double, time: Binding<Double>, range: ClosedRange<Double>) -> some View {
        let next = max(range.lowerBound, min(range.upperBound, time.wrappedValue + amount / 30))
        return Button {
            time.wrappedValue = next
            room.dial.fire(.detent)
        } label: {
            Image(systemName: amount < 0 ? "minus" : "plus").frame(width: 44, height: 44)
        }
        .disabled(FrameStripScale.sameMoment(next, time.wrappedValue))
        .accessibilityLabel(amount < 0 ? "提前三十分之一秒" : "推迟三十分之一秒")
    }
}

/// Magnify the exact visible source region without stretching it, adding
/// borders to the file, or creating a new full-resolution image on each tick.
private struct PrintDetail: View {
    let image: CGImage
    let crop: CGRect

    var body: some View {
        let width = CGFloat(image.width) * crop.width
        let height = CGFloat(image.height) * crop.height
        GeometryReader { box in
            if width > 0, height > 0 {
                let fit = min(box.size.width / width, box.size.height / height)
                let w = CGFloat(image.width) * fit, h = CGFloat(image.height) * fit
                Image(decorative: image, scale: 1).resizable()
                    .frame(width: w, height: h)
                    .offset(x: -w * crop.minX, y: -h * crop.minY)
                    .frame(width: width * fit, height: height * fit, alignment: .topLeading)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .position(x: box.size.width / 2, y: box.size.height / 2)
            }
        }
    }
}

private struct FramingMask: View {
    let crop: CGRect

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let frame = crop.applying(.init(scaleX: size.width, y: size.height)).intersection(bounds)
            guard !frame.isEmpty else { return }
            var outside = Path(bounds)
            outside.addRect(frame)
            context.fill(outside, with: .color(.black.opacity(0.56)), style: FillStyle(eoFill: true))
            context.stroke(Path(frame.insetBy(dx: 0.8, dy: 0.8)), with: .color(Darkroom.amber), lineWidth: 1.6)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

struct FrameStrip: View {
    let images: [CGImage]
    @Binding var time: Double
    let scale: FrameStripScale
    var commit: ((Double) -> Void)? = nil

    var body: some View {
        GeometryReader { box in
            let width = box.size.width
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15))
                HStack(spacing: 1) {
                    ForEach(images.indices, id: \.self) { i in
                        Image(decorative: images[i], scale: 1).resizable().scaledToFit()
                            .frame(width: max(1, (box.size.width + 1) / CGFloat(images.count) - 1))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                Capsule().fill(Darkroom.amber)
                    .frame(width: 6, height: 46)
                    .shadow(color: .black, radius: 2)
                    .offset(x: scale.position(at: time, width: width) - 3)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                time = scale.time(at: drag.location.x, width: width)
            }.onEnded { drag in
                commit?(scale.time(at: drag.location.x, width: width))
            })
        }
        .frame(height: 46)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("frame.strip")
        .accessibilityLabel("关键帧")
        .accessibilityValue("\(time.formatted(.number.precision(.fractionLength(2)))) 秒")
        .accessibilityAdjustableAction { action in
            let delta = (action == .increment ? 1.0 : -1.0) / 30
            let value = min(scale.range.upperBound, max(scale.range.lowerBound, time + delta))
            time = value
            commit?(value)
        }
    }
}

enum Loupe {
    @concurrent static func strip(_ url: URL, scale: FrameStripScale) async throws -> [CGImage] {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw PhotoIssue.invalid }
        let base = max(.zero, try await track.load(.timeRange).start)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 320, height: 320)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        var frames = [CGImage]()
        for time in scale.samples {
            try Task.checkCancellation()
            let frame = try await generator.image(at: base + CMTime(seconds: time, preferredTimescale: 60_000))
            frames.append(frame.image)
        }
        return frames
    }

    @concurrent static func frame(_ url: URL, time: Double, maximum: CGFloat = 720) async throws -> CGImage {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw PhotoIssue.invalid }
        let range = try await track.load(.timeRange)
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximum, height: maximum)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let requested = max(.zero, range.start) + CMTime(seconds: time, preferredTimescale: 60_000)
        return try await generator.image(at: requested).image
    }
}
