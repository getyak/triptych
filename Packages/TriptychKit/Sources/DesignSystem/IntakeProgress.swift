#if os(iOS)
import MediaEngine
import SwiftUI

/// Shared between the two processes. Only a committed manifest reaches success.
/// A late cancel after the commit always reports the actual successful transfer.
public struct IntakeProgress: View {
    private let fromShare: Bool
    private let completion: @MainActor (Result<UUID, Error>?) -> Void
    @State private var selection: IntakeSelection<NSItemProvider>
    @State private var choosing = false
    @State private var work: Task<Void, Never>?
    @State private var received = 0
    @State private var failure: IntakeError?
    @State private var committed: UUID?
    private var accepted: Bool { committed != nil }
    @State private var finished = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    public init(providers: [NSItemProvider], fromShare: Bool,
                completion: @escaping @MainActor (Result<UUID, Error>?) -> Void) {
        _selection = State(initialValue: IntakeSelection(providers))
        // A share can contain only stills. Present recovery on the first frame,
        // before starting a transfer. Cancelling the picker leaves this intact.
        _failure = State(initialValue: fromShare ? ImportStore.shareIssue(providers: providers) : nil)
        self.fromShare = fromShare
        self.completion = completion
    }

    public var body: some View {
        ZStack {
            Darkroom.canvas.ignoresSafeArea()
            if choosing {
                SystemPicker { providers in
                    guard choosing, !finished else { return }
                    choosing = false
                    // Cancel keeps the failure visible. A new selection replaces
                    // the entire failed batch, never appending the shared stills.
                    guard !providers.isEmpty else { return }
                    start(replacing: IntakeSelection(providers))
                }
            } else {
                status
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { if failure == nil { start() } }
        .onDisappear { work?.cancel() }
    }

    private var needsLiveSelection: Bool {
        switch failure {
        case .sharedStills, .sharedMissingMotion: true
        default: false
        }
    }

    private var status: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: accepted ? "checkmark.circle" :
                          (failure == nil || needsLiveSelection ? "livephoto" : "livephoto.slash"))
                        .font(.largeTitle.weight(.light))
                        .foregroundStyle(Darkroom.amber)
                        .accessibilityHidden(true)
                    Text("Triptych").font(Darkroom.title)
                    if let failure {
                        recovery(for: failure)
                    } else if let committed {
                        Text("已接收 \(received) 张实况照片").font(.headline)
                        if fromShare {
                            Text("打开 Triptych 开始显影").foregroundStyle(.secondary)
                            primary("完成") { finish(.success(committed)) }
                        }
                    } else {
                        Text("正在接收  \(received) / \(selection.count)")
                            .monospacedDigit().font(.headline)
                        ProgressView(value: Double(received), total: Double(max(1, selection.count)))
                            .tint(Darkroom.amber)
                            .accessibilityLabel("已核验的实况照片")
                        Text("原片保留在「照片」中").font(.callout).foregroundStyle(.secondary)
                    }
                    if !accepted {
                        Button("取消") {
                            if let work { work.cancel() }
                            else { finish(nil) }
                        }
                        .buttonStyle(.glass)
                    }
                    if needsLiveSelection {
                        Text("下次也可以在 Triptych 首页直接选实况。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .controlSize(.large)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .padding(28)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
                .foregroundStyle(Darkroom.paper)
            }
        }
    }

    @ViewBuilder
    private func recovery(for issue: IntakeError) -> some View {
        if let problem = selection.problem(for: issue) {
            let number = problem.position == problem.originalPosition
                ? "第 \(problem.position) 张"
                : "当前第 \(problem.position) 张（原选第 \(problem.originalPosition) 张）"
            if case .shortVideo = issue {
                Text("\(number)实况的动态画面不足 1.8 秒。")
            } else {
                Text("读不到\(number)实况的动态画面。")
            }
            if problem.canSkip {
                Text("跳过后将重新检查其余 \(selection.count - 1) 张，原片不变。")
                    .font(.callout).foregroundStyle(.secondary)
                primary("跳过第 \(problem.position) 张，继续显影") {
                    guard failure == issue, let remaining = selection.skipping(problem) else { return }
                    start(replacing: remaining)
                }
                Button("重新选择全部") { reselect(issue) }.buttonStyle(.glass)
            } else {
                Text("至少需要 3 张完整实况，请换掉这张再试。")
                    .font(.callout).foregroundStyle(.secondary)
                primary("重新选择全部") { reselect(issue) }
            }
        } else {
            otherRecovery(for: issue)
        }
    }

    @ViewBuilder
    private func otherRecovery(for issue: IntakeError) -> some View {
        if needsLiveSelection {
            VStack(spacing: 10) {
                Text(issue.localizedDescription)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("这组还没导入。请在这里重新选 3 至 30 张实况照片，无需开放整个相册。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if fromShare && issue == .stillOnly {
            Text("iOS 没有传来实况的动态部分。这组还没导入，请重新选择 3–30 张实况照片。")
        } else if fromShare && issue == .incomplete {
            Text("这组实况缺少完整的照片或动态画面，请重新选择 3–30 张实况照片。")
        } else {
            Text(issue.localizedDescription)
        }
        if !fromShare {
            primary("重新选择") { reselect(issue) }
        } else if issue == .storage {
            primary("重试") { start() }
        } else {
            primary("重新选择实况") { reselect(issue) }
                .accessibilityHint("只会接收这次选择的实况照片")
            if issue == .unavailable {
                Button("重试") { start() }.buttonStyle(.glass)
            }
        }
    }

    private func primary(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(.glassProminent)
        .tint(Darkroom.amber)
    }

    private func reselect(_ issue: IntakeError) {
        guard work == nil, !finished, !accepted, failure == issue else { return }
        if fromShare { choosing = true }
        else { finish(.failure(issue)) }
    }

    private func start(replacing replacement: IntakeSelection<NSItemProvider>? = nil) {
        guard work == nil, !choosing, !accepted, !finished else { return }
        let batch = (replacement ?? selection).items
        if let replacement { selection = replacement }
        received = 0
        failure = nil
        work = Task {
            defer { work = nil }
            do {
                let id = try await ImportStore.enqueue(providers: batch) { received = $0 }
                committed = id
                if fromShare {
                    if voiceOver { return }
                    try? await Task.sleep(for: .seconds(1.8))
                }
                finish(.success(id))
            } catch is CancellationError {
                finish(nil)
            } catch {
                failure = error as? IntakeError ?? .unavailable
            }
        }
    }

    private func finish(_ result: Result<UUID, Error>?) {
        guard !finished else { return }
        finished = true
        completion(result)
    }
}
#endif
