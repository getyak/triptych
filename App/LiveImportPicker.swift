import DesignSystem
import MediaEngine
import SwiftUI

struct ImportRequest: Identifiable {
    let id = UUID()
    let scope: QuickScope?
    let layout: PrintLayout
}

extension QuickScope {
    var title: String {
        switch self {
        case .today: "今天"
        case .week: "近 7 天"
        case .favorites: "收藏"
        }
    }
    var icon: String {
        switch self {
        case .today: "sun.max"
        case .week: "calendar"
        case .favorites: "heart"
        }
    }
}

struct LiveImportPicker: View {
    let request: ImportRequest
    let completion: @MainActor (Result<UUID, Error>?) -> Void
    @State private var selection: [NSItemProvider] = []
    @State private var manual = false

    var body: some View {
        Group {
            if let scope = request.scope, !manual {
                QuickImportView(scope: scope, layout: request.layout, manual: { manual = true }, completion: completion)
            } else if selection.isEmpty {
                SystemPicker { providers in
                    if providers.isEmpty { completion(nil) }
                    else { selection = providers }
                }
            } else {
                IntakeProgress(providers: selection, fromShare: false, layout: request.layout, completion: completion)
            }
        }
        .interactiveDismissDisabled(!selection.isEmpty || (request.scope != nil && !manual))
    }
}

private struct QuickImportView: View {
    let scope: QuickScope
    let layout: PrintLayout
    let manual: @MainActor () -> Void
    let completion: @MainActor (Result<UUID, Error>?) -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var work: Task<Void, Never>?
    @State private var message: String?
    @State private var denied = false
    @State private var checked = 0
    @State private var total = 0
    @State private var current: QuickScope?
    @State private var committed: IntakeReport?
    @State private var needsConfirmation = false

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: (current ?? scope).icon)
                        .font(.largeTitle).foregroundStyle(Darkroom.amber).accessibilityHidden(true)
                    Text((current ?? scope).title).font(.title2.weight(.medium))
                    if let committed {
                        Text("已选 \(committed.count) 张实况，跳过 \(committed.skipped) 张")
                        if needsConfirmation {
                            Button("继续显影") {
                                guard needsConfirmation else { return }
                                needsConfirmation = false
                                completion(.success(committed.id))
                            }
                        }
                    } else if let message {
                        Text(message).foregroundStyle(.secondary)
                        if !denied, current == .today {
                            Button("试试近 7 天") { start(.week) }
                        }
                        Button("从相册选择") { manual() }
                            .buttonStyle(.glassProminent)
                            .tint(Darkroom.amber)
                            .foregroundStyle(.black)
                            .accessibilityIdentifier("quick.manual")
                        if denied, let url = URL(string: UIApplication.openSettingsURLString) {
                            Button("打开设置") { openURL(url) }
                        }
                    } else if total > 0 {
                        ProgressView(value: Double(checked), total: Double(total)).tint(Darkroom.amber)
                        Text("正在检查 \(checked) / \(total) 张实况").monospacedDigit()
                    } else {
                        ProgressView()
                        Text("正在找实况照片")
                    }
                    if committed == nil {
                        Button("取消", role: .cancel) {
                            if let work { work.cancel() } else { completion(nil) }
                        }
                    }
                }
                .buttonStyle(.glass).controlSize(.large)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 330)
                .padding(24)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
            }
        }
        .background(Darkroom.canvas)
        .onAppear { if current == nil { start(scope) } }
        .onDisappear { work?.cancel() }
    }

    private func start(_ range: QuickScope) {
        guard work == nil, committed == nil else { return }
        current = range
        message = nil
        total = 0
        work = Task {
            defer { work = nil }
            do {
                let report = try await PhotoLibrary().quickImport(range, layout: layout) {
                    checked = $0
                    total = $1
                }
                if report.skipped > 0 {
                    // VoiceOver can change while this sheet is visible.
                    needsConfirmation = voiceOver
                    committed = report
                    if needsConfirmation { return }
                    try? await Task.sleep(for: .seconds(1.2))
                }
                completion(.success(report.id))
            } catch is CancellationError {
                completion(nil)
            } catch PhotoIssue.denied {
                denied = true
                message = "没有图库读取权限。你仍然可以用系统选片器手选实况。"
            } catch PhotoIssue.insufficient(let count) {
                message = "能看到 \(count) 张实况。换个范围，或手选 3–30 张。"
            } catch let shortage as IntakeShortfall {
                message = "有 \(shortage.retained.count) 张可用实况。请手选 3–30 张不同的完整实况，每张动态画面至少 1.8 秒。"
            } catch {
                message = (error as? IntakeError ?? .unavailable).localizedDescription
            }
        }
    }
}
