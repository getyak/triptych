import AVFoundation
import AgentHarness
import DesignSystem
import MediaEngine
import SwiftUI

struct Receipt: View {
    let room: Room
    let edit: PrintEdit
    let save: () -> Void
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
                                source(index)
                                Spacer()
                                mark(time, moment: moment)
                            }
                            VStack(alignment: .leading) {
                                source(index)
                                mark(time, moment: moment)
                            }
                        }
                    }
                }
                Text(edit.layout == .best ? "时间从原片动态开始算起。" : "由多个真实时刻合成。时间从每段原片的动态开始算起。")
                    .font(.footnote)
                if !room.saved && !room.pending {
                    Button(action: save) {
                        Label("保存实况到照片", systemImage: "square.and.arrow.down")
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 48)
                            .foregroundStyle(.white).background(Darkroom.canvas, in: Capsule())
                    }.disabled(room.live == nil || room.saving || room.closing)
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

    private func source(_ index: Int) -> some View {
        Text("原片 \(index + 1)").font(.callout)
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
    @State private var unavailable = false
    @Environment(\.scenePhase) private var phase

    var body: some View {
        if let edit = room.edit, let direction = room.direction, edit.indices.indices.contains(slot) {
            let index = edit.indices[slot]
            let moment = direction.shots[index]
            let start = edit.peaks[index] ?? moment.peak
            let range = 0.9...max(0.9, moment.duration - 0.9)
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
                        } else if unavailable {
                            Text("无法预览这一帧").font(.callout)
                        } else { ProgressView() }
                    }
                    .frame(maxWidth: .infinity).frame(height: 178)
                    .background(.black, in: RoundedRectangle(cornerRadius: 10))
                    .task(id: phase == .active ? time : -1) {
                        guard phase == .active else { preview = nil; return }
                        guard let url = room.movie(for: index), range.contains(time) else { return }
                        do {
                            try await Task.sleep(for: .milliseconds(36))
                            let image = try await Loupe.frame(url, time: time)
                            try Task.checkCancellation()
                            preview = image
                            unavailable = false
                        } catch {
                            if !Task.isCancelled { preview = nil; unavailable = true }
                        }
                    }
                    if range.upperBound > range.lowerBound {
                        HStack {
                            step(-1, range: range)
                            Slider(value: $time, in: range).accessibilityLabel("关键帧")
                            step(1, range: range)
                        }
                    }
                    Text(range.upperBound > range.lowerBound ? "保留前后各 0.9 秒动态。每次微调 1/30 秒。" : "原片动态较短，只有一个可用时刻。")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button("还原建议") { time = moment.peak }.frame(minHeight: 44)
                        Spacer()
                        Button("应用") { room.seek(time, slot: slot); dismiss() }
                            .buttonStyle(.glassProminent).controlSize(.large)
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

private enum Loupe {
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
