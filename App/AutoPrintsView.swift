import DesignSystem
import MediaEngine
import Photos
import SwiftUI

extension AutoScope {
    var title: String {
        switch self {
        case .recent: "近期实况"
        case .favorites: "只看收藏"
        }
    }
}

struct AutoSheet: View {
    let room: Room
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.scenePhase) private var phase
    @State private var scope: AutoScope = .recent
    @State private var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @State private var busy = false
    @State private var message: String?
    @State private var confirmOff = false

    private var selectedScope: AutoScope {
        room.autoEnabled ? (room.autoScope ?? scope) : scope
    }

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: "wand.and.stars")
                        .font(.largeTitle).foregroundStyle(Darkroom.amber).accessibilityHidden(true)
                    Text("自动出片").font(.title2.weight(.medium))
                        .accessibilityIdentifier("auto.title")
                    Text(room.autoEnabled ? "已开启" : "未开启")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(room.autoEnabled ? Darkroom.amber : Darkroom.paper.opacity(0.6))
                        .accessibilityIdentifier("auto.status")
                    Text("只在这台 iPhone 上挑选。不会自动存到相册。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    scopeChoices
                    Text("只看今天和昨天拍摄的实况，仅限开启后拍摄且允许读取的照片。随时可以关闭。")
                        .font(.footnote).foregroundStyle(Darkroom.paper.opacity(0.7))
                    if room.autoEnabled {
                        Text("切换范围会清除当前推荐，并只从此刻起寻找新拍摄的实况。")
                            .font(.footnote).foregroundStyle(Darkroom.paper.opacity(0.7))
                    }
                    if status == .limited {
                        Button("只看允许的照片 · 管理") { settings() }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("auto.limited")
                    }
                    if status == .denied || status == .restricted {
                        Text("未允许读取照片。可以打开设置，或继续手选。")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("打开设置") { settings() }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("auto.settings")
                    }
                    if let message {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(Darkroom.paper.opacity(0.8))
                            .multilineTextAlignment(.center)
                            .accessibilityIdentifier("auto.message")
                    }
                    actions
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 330)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
        }
        .background(Darkroom.canvas.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            scope = room.autoScope ?? .recent
            refreshStatus()
        }
        .onChange(of: phase) { _, new in
            if new == .active { refreshStatus() }
        }
        .confirmationDialog("关闭自动出片？", isPresented: $confirmOff, titleVisibility: .visible) {
            Button("关闭自动出片", role: .destructive) {
                Task { await close() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除未保留的自动作品，已保留草稿和相册照片不变。")
        }
    }

    private var scopeChoices: some View {
        let columns = type.isAccessibilitySize ? 1 : 2
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: columns),
                         spacing: 8) {
            ForEach(AutoScope.allCases, id: \.self) { item in
                let selected = selectedScope == item
                Button {
                    choose(item)
                } label: {
                    Text(item.title)
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(selected ? Darkroom.amber : Darkroom.paper.opacity(0.85))
                        .background(Darkroom.paper.opacity(selected ? 0.14 : 0.06), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityLabel(item.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("auto.scope.\(item.rawValue)")
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if room.autoEnabled {
            Button(busy ? "正在更新…" : "完成") { dismiss() }
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(busy)
                .accessibilityIdentifier("auto.done")
            Button("关闭自动出片", role: .destructive) { confirmOff = true }
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(busy)
                .accessibilityIdentifier("auto.disable")
        } else {
            Button(busy ? "正在开启…" : "开启") {
                Task { await enable() }
            }
            .buttonStyle(.glassProminent)
            .tint(Darkroom.amber)
            .foregroundStyle(.black)
            .controlSize(.large)
            .disabled(busy)
            .accessibilityIdentifier("auto.enable")
            Button("暂不开启") { dismiss() }
                .buttonStyle(.glass)
                .controlSize(.large)
                .disabled(busy)
                .accessibilityIdentifier("auto.dismiss")
        }
    }

    private func refreshStatus() {
        status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    private func settings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }

    private func choose(_ item: AutoScope) {
        guard !busy else { return }
        if room.autoEnabled {
            guard item != room.autoScope else { return }
            Task { await apply(item) }
        } else {
            scope = item
            message = nil
        }
    }

    private func enable() async {
        guard !busy else { return }
        busy = true
        message = nil
        let outcome = await room.enableAuto(scope)
        busy = false
        refreshStatus()
        switch outcome {
        case .enabled, .limited:
            dismiss()
        case .denied:
            message = "没有获得图库读取权限。仍可从相册手选实况；可在设置中允许读取。"
        case .failed:
            message = "暂时无法保存自动出片设置，请解锁后重试。"
        }
    }

    private func apply(_ item: AutoScope) async {
        guard !busy else { return }
        busy = true
        message = nil
        let outcome = await room.enableAuto(item)
        busy = false
        refreshStatus()
        switch outcome {
        case .enabled, .limited:
            scope = item
        case .denied:
            message = "没有获得图库读取权限，未能切换范围。"
        case .failed:
            message = "暂时无法保存自动出片设置，请解锁后重试。"
        }
    }

    private func close() async {
        guard !busy else { return }
        busy = true
        message = nil
        let done = await room.disableAuto()
        busy = false
        refreshStatus()
        if done {
            dismiss()
        } else {
            message = "暂时无法关闭自动出片，请解锁后重试。"
        }
    }
}
