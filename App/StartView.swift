import DesignSystem
import FilmRenderer
import ImageIO
import MediaEngine
import SwiftUI

struct StartView: View {
    @Bindable var room: Room
    @State private var layout: PrintLayout = .triptych
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Triptych").font(.system(.largeTitle, design: .serif, weight: .medium)).tracking(-1.1)
                        Spacer()
                        if !type.isAccessibilitySize {
                            Text("液态暗房").font(.subheadline.weight(.medium)).foregroundStyle(Darkroom.paper.opacity(0.8))
                        }
                    }
                    .padding(.horizontal, 22).padding(.vertical, 12)
                    SampleStrip(layout: $layout)
                        .frame(height: sampleHeight(proxy.size))
                    layoutChoices
                        .padding(.horizontal, 16).padding(.top, 4)
                    if room.stopped {
                        VStack(spacing: 4) {
                            Button {
                                if room.stopIssue == nil { room.resume() } else { room.reopenStopped() }
                            } label: {
                                Label(room.stopIssue == nil ? "继续显影上一组" : "继续处理未保存的编辑",
                                      systemImage: room.stopIssue == nil ? "play.fill" : "exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.glass)
                            .accessibilityIdentifier("start.resume")
                            .accessibilityHint(room.stopIssue == nil ? "素材已保留，继续会重做当前步骤" : "编辑记录尚未保存，请回来重试保存")
                            if room.stopIssue != nil {
                                Text("部分编辑尚未保存，关闭 App 或系统回收后可能丢失")
                                    .font(.caption).foregroundStyle(Darkroom.amber)
                                    .multilineTextAlignment(.center)
                                    .accessibilityIdentifier("start.unsaved")
                            }
                        }
                        .padding(.horizontal, 20).padding(.top, 8)
                    }
                    Spacer(minLength: 12)
                    VStack(spacing: 10) {
                        VStack(spacing: 3) {
                            Text("把实况照片，洗成会动的作品")
                                .font(.subheadline.weight(.medium)).foregroundStyle(Darkroom.paper.opacity(0.92))
                            Text("手选无需开放相册 · 自动需读取权限")
                                .font(.caption).foregroundStyle(Darkroom.paper.opacity(0.66))
                        }
                        Button { room.chooseNext(layout: layout) } label: {
                            Label("从相册选择", systemImage: "livephoto")
                                .font(.headline).foregroundStyle(.black)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(opaque ? Darkroom.paper : Darkroom.amber)
                        .controlSize(.large)
                        .accessibilityHint("只显示实况照片，无需开放整个相册")
                        .accessibilityIdentifier("start.picker")
                        quickChoices
                        if !room.queued.isEmpty { QueueMenu(room: room) }
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 20).padding(.bottom, 10)
                }
                .frame(minHeight: proxy.size.height)
            }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private func sampleHeight(_ size: CGSize) -> CGFloat {
        let extra: CGFloat = !room.queued.isEmpty ? 112 : 0
        let stacked: CGFloat = room.stopped && extra > 0 ? 48 : 0
        let reserved: CGFloat = (room.stopped ? 392 : 334) + extra + stacked
        return max(210, min(size.height - reserved, size.width * 1.44))
    }

    private var layoutChoices: some View {
        let columns = type.isAccessibilitySize ? 2 : 4
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: columns), spacing: 0) {
            ForEach(PrintLayout.allCases, id: \.self) { item in
                let selected = layout == item
                Button { layout = item } label: {
                    Text(item.shortTitle)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if selected { Capsule().frame(width: 18, height: 2) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected ? Darkroom.amber : Darkroom.paper.opacity(0.8))
                .accessibilityLabel(item.title)
                .accessibilityHint("预览样片并作为新作品的版式")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("start.layout.\(item.rawValue)")
            }
        }
    }

    private var quickChoices: some View {
        let columns = type.isAccessibilitySize ? 1 : 3
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
            ForEach(QuickScope.allCases, id: \.self) { scope in
                Button { room.chooseNext(scope, layout: layout) } label: {
                    Label(scope.title, systemImage: scope.icon)
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Darkroom.paper.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("自动挑选\(scope.title)的实况")
                .accessibilityHint("在允许的范围内分时段挑选最多 30 张实况")
                .accessibilityIdentifier("start.\(scope.rawValue)")
            }
        }
    }
}

private extension PrintLayout {
    var shortTitle: String {
        switch self {
        case .triptych: "三联"
        case .hero: "画报"
        case .best: "单张"
        case .contact: "印相"
        }
    }

    var sampleIndices: [Int] {
        switch self {
        case .triptych: [0, 2, 4]
        case .hero: [3, 1, 4]
        case .best: [2]
        case .contact: [0, 1, 2, 3, 4, 5]
        }
    }
}

/// Static artwork only. Use the same panel order and relative geometry as a print.
private struct SampleStrip: View {
    @Binding var layout: PrintLayout
    @State private var frames: [CGImage] = []

    var body: some View {
        Group {
            if frames.count == 6 {
                TabView(selection: $layout) {
                    ForEach(PrintLayout.allCases, id: \.self) { item in
                        sample(item).tag(item)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .overlay(alignment: .bottomLeading) {
                    Text("样片 · \(layout.title)").font(.caption2.weight(.medium))
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .padding(.vertical, 4).padding(.horizontal, 8)
                        .background(.black.opacity(0.7), in: Capsule()).padding(12)
                        .allowsHitTesting(false)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("海岸样片，\(layout.title)")
            } else {
                LinearGradient(colors: [Darkroom.amber.opacity(0.16), Darkroom.canvas],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .overlay { PrintMark().fill(Darkroom.amber).frame(width: 36, height: 56) }
                    .accessibilityHidden(true)
            }
        }
        .task {
            guard frames.isEmpty, let samples = await Self.decode(), !Task.isCancelled else { return }
            frames = samples
        }
    }

    private func sample(_ item: PrintLayout) -> some View {
        let indices = item.sampleIndices
        let boxes = PrintGeometry.frames(item, count: indices.count)
        return GeometryReader { proxy in
            let sx = proxy.size.width / 1080
            let sy = proxy.size.height / 1920
            ZStack(alignment: .topLeading) {
                ForEach(boxes.indices, id: \.self) { i in
                    let box = boxes[i]
                    Image(decorative: frames[indices[i]], scale: 1)
                        .resizable().scaledToFill()
                        .frame(width: box.width * sx, height: box.height * sy,
                               alignment: indices[i] == 2 ? .top : (indices[i] == 5 ? .leading : .center))
                        .clipped()
                        .offset(x: box.minX * sx, y: box.minY * sy)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
        }
    }

    @concurrent
    private static func decode() async -> [CGImage]? {
        guard let url = Bundle.main.url(forResource: "Coast", withExtension: "jpg"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let sheet = CGImageSourceCreateImageAtIndex(source, 0, [
                  kCGImageSourceShouldCache: true,
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary),
              sheet.width >= 4, sheet.height >= 6 else { return nil }
        var frames: [CGImage] = []
        for row in 0..<3 {
            let top = (row * sheet.height + 2) / 3
            let bottom = ((row + 1) * sheet.height) / 3
            for column in 0..<2 {
                let rect = CGRect(x: column * (sheet.width / 2 + 1), y: top,
                                  width: sheet.width / 2 - 1, height: bottom - top)
                guard !Task.isCancelled, let frame = sheet.cropping(to: rect) else { return nil }
                frames.append(frame)
            }
        }
        return frames
    }
}
