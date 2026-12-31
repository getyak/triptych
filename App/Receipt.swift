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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Triptych").font(Darkroom.title)
                    Spacer()
                    Text(room.saved ? "已存入" : room.live != nil ? "已显影" : "预览")
                        .font(.headline).foregroundStyle(.red)
                        .padding(6).overlay { RoundedRectangle(cornerRadius: 5).stroke(.red, lineWidth: 2) }
                        .rotationEffect(.degrees(-10))
                }
                Text("救片小票").font(.headline)
                Divider()
                LabeledContent("母版", value: edit.layout.title)
                LabeledContent("选入", value: "\(edit.indices.count) / \(room.count)")
                LabeledContent("氛围", value: edit.mood.title)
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
    @State private var time = 0.0
    @State private var preview: CGImage?
    @State private var thumbnails: [CGImage] = []
    @State private var shownTime: Double?
    @State private var crop: CGRect?
    @State private var unavailable = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if let edit = room.edit, let direction = room.direction, edit.indices.indices.contains(slot) {
            let index = edit.indices[slot]
            let moment = direction.shots[index]
            let start = edit.peaks[index] ?? moment.peak
            let range = 0.9...max(0.9, moment.duration - 0.9)
            let adjustable = range.upperBound - range.lowerBound >= (1 / 30.0) - 0.00001
            let requestedTime = time
            ScrollView {
                VStack(spacing: 14) {
                    HStack {
                        Text("第 \(slot + 1) 格").font(.headline)
                        Spacer()
                        Text("关键帧").font(.subheadline)
                        Text(time.formatted(.number.precision(.fractionLength(2))) + " s")
                            .font(.body.monospacedDigit()).foregroundStyle(Darkroom.amber)
                    }
                    ZStack {
                        if let preview {
                            Image(decorative: preview, scale: 1).resizable().scaledToFit()
                                .overlay {
                                    if let crop, shownTime == time { FramingMask(crop: crop) }
                                }
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        } else if unavailable {
                            Text("无法预览这一帧").font(.callout)
                        } else { ProgressView() }
                    }
                    .frame(maxWidth: .infinity).frame(height: 270)
                    .task(id: phase == .active ? index : -1) {
                        thumbnails = []
                        guard phase == .active, adjustable,
                              let url = room.movie(for: index) else { return }
                        if let frames = try? await Loupe.strip(url, range: range), !Task.isCancelled {
                            thumbnails = frames
                        }
                    }
                    .task(id: phase == .active ? requestedTime : -1) {
                        guard phase == .active else { preview = nil; shownTime = nil; return }
                        guard let url = room.movie(for: index), range.contains(requestedTime) else { return }
                        do {
                            try await Task.sleep(for: .milliseconds(36))
                            let image = try await Loupe.frame(url, time: requestedTime)
                            try Task.checkCancellation()
                            guard phase == .active, requestedTime == time else { return }
                            preview = image
                            shownTime = nil
                            crop = nil
                            unavailable = false
                            let source = CGSize(width: image.width, height: image.height)
                            let bounds = try await room.framing(at: requestedTime, slot: slot, source: source)
                            try Task.checkCancellation()
                            guard phase == .active, requestedTime == time else { return }
                            crop = bounds
                            shownTime = requestedTime
                        } catch {
                            if !Task.isCancelled, phase == .active, requestedTime == time {
                                preview = nil
                                shownTime = nil
                                unavailable = true
                            }
                        }
                    }
                    if adjustable {
                        HStack {
                            step(-1, range: range)
                            FrameStrip(images: thumbnails, time: $time, range: range)
                            step(1, range: range)
                        }
                    }
                    Text(adjustable ? "金框内为成片范围  ·  每次微调 1/30 秒" : "可调范围不足一帧，保留当前时刻。")
                        .font(.footnote).foregroundStyle(.primary.opacity(0.82))
                    HStack {
                        if adjustable {
                            Button("还原建议") { time = moment.peak }.frame(minHeight: 44)
                        }
                        Spacer()
                        Button {
                            guard shownTime == time else { return }
                            if adjustable && time != start { room.seek(time, slot: slot) }
                            dismiss()
                        } label: {
                            Text(adjustable ? "应用" : "完成").fontWeight(.semibold).foregroundStyle(.black)
                                .frame(minWidth: 54, minHeight: 30)
                        }
                        .buttonStyle(.glassProminent).controlSize(.large)
                        .disabled(shownTime != time)
                    }
                }.padding(22)
            }
            .onAppear { time = max(range.lowerBound, min(start, range.upperBound)) }
            .presentationDragIndicator(.visible)
            .tint(Darkroom.amber)
        }
    }

    private func step(_ amount: Double, range: ClosedRange<Double>) -> some View {
        Button {
            time = max(range.lowerBound, min(range.upperBound, time + amount / 30))
            room.dial.fire(.detent)
        } label: {
            Image(systemName: amount < 0 ? "minus" : "plus").frame(width: 44, height: 44)
        }.accessibilityLabel(amount < 0 ? "提前三十分之一秒" : "推迟三十分之一秒")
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

private struct FrameStrip: View {
    let images: [CGImage]
    @Binding var time: Double
    let range: ClosedRange<Double>

    var body: some View {
        GeometryReader { box in
            let span = range.upperBound - range.lowerBound
            let width = max(1, box.size.width - 6)
            let fraction = (time - range.lowerBound) / span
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
                    .offset(x: width * min(1, max(0, fraction)))
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                time = range.lowerBound + span * min(1, max(0, (drag.location.x - 3) / width))
            })
        }
        .frame(height: 46)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("关键帧")
        .accessibilityValue("\(time.formatted(.number.precision(.fractionLength(2)))) 秒")
        .accessibilityAdjustableAction { action in
            let delta = (action == .increment ? 1.0 : -1.0) / 30
            time = min(range.upperBound, max(range.lowerBound, time + delta))
        }
    }
}

private enum Loupe {
    @concurrent static func strip(_ url: URL, range: ClosedRange<Double>) async throws -> [CGImage] {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw PhotoIssue.invalid }
        let base = max(.zero, try await track.load(.timeRange).start)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 144, height: 144)
        generator.requestedTimeToleranceBefore = CMTime(value: 1, timescale: 30)
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)
        var frames = [CGImage]()
        for i in 0..<9 {
            try Task.checkCancellation()
            let time = range.lowerBound + (range.upperBound - range.lowerBound) * Double(i) / 8
            let frame = try await generator.image(at: base + CMTime(seconds: time, preferredTimescale: 60_000))
            frames.append(frame.image)
        }
        return frames
    }

    @concurrent static func frame(_ url: URL, time: Double) async throws -> CGImage {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw PhotoIssue.invalid }
        let range = try await track.load(.timeRange)
        try Task.checkCancellation()
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 720, height: 720)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let requested = max(.zero, range.start) + CMTime(seconds: time, preferredTimescale: 60_000)
        return try await generator.image(at: requested).image
    }
}
