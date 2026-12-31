import AppIntents
import AppIntentsKit
import DesignSystem
import MediaEngine
import PhotosUI
import SwiftUI

@main
struct TriptychApp: App {
    var body: some Scene {
        WindowGroup { TodayView().preferredColorScheme(.dark) }
    }
}

struct TodayView: View {
    @State private var selection: [PhotosPickerItem] = []

    var body: some View {
        ZStack {
            Darkroom.canvas.ignoresSafeArea()
            VStack(spacing: 18) {
                Spacer()
                Image(systemName: "rectangle.split.1x2")
                    .font(.largeTitle.weight(.light)).foregroundStyle(Darkroom.amber)
                Text("Triptych").font(Darkroom.title)
                Text("今日旅程").font(.headline)
                Text(summary).font(.body).foregroundStyle(.secondary)
                Spacer()
                PhotosPicker(selection: $selection, maxSelectionCount: Journey.size.upperBound,
                             selectionBehavior: .ordered, matching: .livePhotos) {
                    Label("选择实况照片", systemImage: "livephoto")
                }.buttonStyle(.glass).controlSize(.large)
                Text("工程预览仅检查选择数量，不会读取原片、上传或写入相册。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center).padding(24).foregroundStyle(Darkroom.paper)
        }
    }

    private var summary: String {
        switch selection.count {
        case 0: "从相册选 3–30 张实况照片"
        case 1, 2: "还差 \(3 - selection.count) 张"
        default: "已选 \(selection.count) 张，数量符合要求"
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
