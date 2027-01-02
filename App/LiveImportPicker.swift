import AgentHarness
import DesignSystem
import MediaEngine
import Photos
import SwiftUI

struct ImportRequest: Identifiable {
    let id = UUID()
    let scope: QuickScope?
    let layout: PrintLayout
    var addition: RollAddition? = nil
    var auto: AutoPrintCandidate? = nil
    var onQuickDates: (@MainActor ([Date]) -> Void)? = nil
    var limit: Int { Journey.size.upperBound - (addition?.active.pairs.count ?? 0) }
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
            if let candidate = request.auto, !manual {
                AutoImportView(candidate: candidate, layout: request.layout,
                               manual: { manual = true }, completion: completion)
            } else if let scope = request.scope, !manual {
                QuickImportView(scope: scope, layout: request.layout, manual: { manual = true },
                                completion: completion, onDates: request.onQuickDates)
            } else if selection.isEmpty {
                SystemPicker(limit: request.limit) { providers in
                    if providers.isEmpty { completion(nil) }
                    else { selection = providers }
                }
            } else if let addition = request.addition {
                AddingPhotos(addition: addition, providers: selection, completion: completion)
            } else {
                IntakeProgress(providers: selection, fromShare: false, layout: request.layout, completion: completion)
            }
        }
        .interactiveDismissDisabled(!selection.isEmpty || ((request.scope != nil || request.auto != nil) && !manual))
    }
}

private struct QuickImportView: View {
    let scope: QuickScope
    let layout: PrintLayout
    let manual: @MainActor () -> Void
    let completion: @MainActor (Result<UUID, Error>?) -> Void
    let onDates: (@MainActor ([Date]) -> Void)?
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var work: Task<Void, Never>?
    @State private var message: String?
    @State private var denied = false
    @State private var limited = false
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
                        } else if limited, let url = URL(string: UIApplication.openSettingsURLString) {
                            Button("管理可访问照片") { openURL(url) }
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
                let outcome = try await PhotoLibrary().quickImport(range, layout: layout) {
                    checked = $0
                    total = $1
                }
                let report = outcome.report
                onDates?(outcome.capturedAt)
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
            } catch PhotoIssue.insufficient {
                limited = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited
                let scopeName = range == .today ? "今天" : range == .favorites ? "收藏里" : "近 7 天"
                message = limited
                    ? "当前可访问的照片里，\(scopeName)没有可用实况。可以管理可访问照片，或手选至少 3 张实况。"
                    : "\(scopeName)没有找到可用的实况。换个范围，或手选至少 3 张实况。"
            } catch let shortage as IntakeShortfall {
                message = "有 \(shortage.retained.count) 张可用实况。请手选 3–30 张不同的完整实况，每张动态画面至少 1.8 秒。"
            } catch {
                message = (error as? IntakeError ?? .unavailable).localizedDescription
            }
        }
    }
}


private struct AutoImportView: View {
    let candidate: AutoPrintCandidate
    let layout: PrintLayout
    let manual: @MainActor () -> Void
    let completion: @MainActor (Result<UUID, Error>?) -> Void
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var work: Task<Void, Never>?
    @State private var message: String?
    @State private var denied = false
    @State private var limited = false
    @State private var checked = 0
    @State private var total = 0
    @State private var committed: IntakeReport?
    @State private var needsConfirmation = false

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: "sparkles")
                        .font(.largeTitle).foregroundStyle(Darkroom.amber).accessibilityHidden(true)
                    Text("用这组显影").font(.title2.weight(.medium))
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
                        Button("从相册选择") { manual() }
                            .buttonStyle(.glassProminent)
                            .tint(Darkroom.amber)
                            .foregroundStyle(.black)
                            .accessibilityIdentifier("auto.manual")
                        if denied || limited, let url = URL(string: UIApplication.openSettingsURLString) {
                            Button(denied ? "打开设置" : "管理可访问照片") { openURL(url) }
                        }
                    } else if total > 0 {
                        ProgressView(value: Double(checked), total: Double(total)).tint(Darkroom.amber)
                        Text("正在检查 \(checked) / \(total) 张实况").monospacedDigit()
                    } else {
                        ProgressView()
                        Text("正在检查这组实况")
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
        .onAppear { if work == nil && committed == nil { start() } }
        .onDisappear { work?.cancel() }
    }

    private func start() {
        guard work == nil, committed == nil else { return }
        message = nil
        total = 0
        work = Task {
            defer { work = nil }
            do {
                let report = try await PhotoLibrary().importAuto(candidate, layout: layout) {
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
                limited = PHPhotoLibrary.authorizationStatus(for: .readWrite) == .limited
                if limited {
                    message = "当前可访问的照片里，这组实况已不够 3 张。可以管理可访问照片，或手选至少 3 张实况。"
                } else if count < Journey.size.lowerBound {
                    let available = max(count, 0)
                    message = "这组现在只有 \(available) 张可用实况，还差 \(Journey.size.lowerBound - available) 张。回到首页刷新后再试，或从相册手选。"
                } else {
                    message = "这组实况超过 30 张，请从相册手选。"
                }
            } catch let shortage as IntakeShortfall {
                message = "这组有 \(shortage.retained.count) 张可用实况，还差 \(shortage.needed) 张。回到首页刷新后再试，或从相册手选。"
            } catch {
                message = (error as? IntakeError ?? .unavailable).localizedDescription
            }
        }
    }
}

/// Create an independent, editable continuation. The previous roll and its
/// Photos receipts remain valid if staging, validation or publication fails.
struct RollAddition: Sendable {
    let active: ImportedRoll
    let snapshot: Draft
    let files: ProofFiles
    let slot: Int?

    @concurrent func prepare(id: UUID, pairs: [LivePair]) async throws {
        var next = snapshot
        let start = active.pairs.count
        guard pairs.count > start, pairs.prefix(start).map(\.identifier) == active.pairs.map(\.identifier)
        else { throw IntakeError.lostLease }
        let direction = try await LocalDirector().develop(pairs) { _ in }
        try Task.checkCancellation()
        let edit = snapshot.session.current
        let anchor = edit.indices[edit.layout == .triptych ? 1 : 0]
        let colors = try await matchRoll(pairs: pairs, direction: direction, reference: anchor)
        try Task.checkCancellation()
        try next.extend(to: pairs.count, grades: Array(colors.dropFirst(start)))
        if let slot {
            guard next.session.choose(start, slot: slot) else { throw IntakeError.lostLease }
        }
        try await files.record(next, id: id)
    }
}

private struct AddingPhotos: View {
    let addition: RollAddition
    let providers: [NSItemProvider]
    let completion: @MainActor (Result<UUID, Error>?) -> Void
    @State private var checked = 0
    @State private var work: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 18) {
            ProgressView().tint(Darkroom.amber)
            Text(checked < providers.count ? "正在检查实况 \(checked) / \(providers.count)" : "正在分析新增画面")
            Text("原草稿会保留，重复照片自动跳过").font(.callout).foregroundStyle(.secondary)
            Button("取消", role: .cancel) { work?.cancel() }.frame(minHeight: 44)
        }
        .multilineTextAlignment(.center).padding(20)
        .onAppear {
            guard work == nil else { return }
            work = Task {
                do {
                    let report = try await ImportStore.enqueue(
                        providers: providers, layout: addition.snapshot.session.current.layout,
                        extending: addition.active, prepare: { try await addition.prepare(id: $0, pairs: $1) },
                        rollback: { await addition.files.forget($0) }, progress: { checked = $0 })
                    completion(.success(report.id))
                } catch is CancellationError { completion(nil) }
                catch { completion(.failure(error)) }
            }
        }
        .onDisappear { work?.cancel() }
    }
}
