#if os(iOS)
import MediaEngine
import SwiftUI

/// Shared between the two processes. Only a committed manifest reaches success.
/// A late cancel after the commit always reports the actual successful transfer.
public struct IntakeProgress: View {
    private let fromShare: Bool
    private let completion: @MainActor (Result<Void, Error>?) -> Void
    @State private var providers: [NSItemProvider]
    @State private var choosing = false
    @State private var work: Task<Void, Never>?
    @State private var received = 0
    @State private var failure: IntakeError?
    @State private var accepted = false
    @State private var finished = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    public init(providers: [NSItemProvider], fromShare: Bool,
                completion: @escaping @MainActor (Result<Void, Error>?) -> Void) {
        _providers = State(initialValue: providers)
        self.fromShare = fromShare
        self.completion = completion
    }

    public var body: some View {
        ZStack {
            Darkroom.canvas.ignoresSafeArea()
            if choosing {
                SystemPicker { selection in
                    guard choosing, !finished else { return }
                    choosing = false
                    // Cancel keeps the failure visible. A new selection replaces
                    // the entire failed batch, never appending the shared stills.
                    guard !selection.isEmpty else { return }
                    providers = selection
                    start()
                }
            } else {
                status
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { if failure == nil { start() } }
        .onDisappear { work?.cancel() }
    }

    private var status: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 20) {
                    Image(systemName: accepted ? "checkmark.circle" :
                          (failure == nil ? "livephoto" : "livephoto.slash"))
                        .font(.largeTitle.weight(.light))
                        .foregroundStyle(Darkroom.amber)
                        .accessibilityHidden(true)
                    Text("Triptych").font(Darkroom.title)
                    if let failure {
                        recovery(for: failure)
                    } else if accepted {
                        Text("已接收 \(received) 张实况照片").font(.headline)
                        if fromShare {
                            Text("打开 Triptych 开始显影").foregroundStyle(.secondary)
                            primary("完成") { finish(.success(())) }
                        }
                    } else {
                        Text("正在接收  \(received) / \(providers.count)")
                            .monospacedDigit().font(.headline)
                        ProgressView(value: Double(received), total: Double(max(1, providers.count)))
                            .tint(Darkroom.amber)
                            .accessibilityLabel("已核验的实况照片")
                        Text("原片保留在「照片」中").font(.callout).foregroundStyle(.secondary)
                    }
                    if !accepted {
                        Button(failure == nil ? "取消" : "关闭") {
                            if let work { work.cancel() }
                            else { finish(nil) }
                        }
                        .buttonStyle(.glass)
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
        if fromShare && issue == .stillOnly {
            Text("iOS 没有传来实况的动态部分。这组还没导入，请重新选择 3–30 张实况照片。")
        } else if fromShare && issue == .incomplete {
            Text("这组实况缺少完整的照片或动态画面，请重新选择 3–30 张实况照片。")
        } else {
            Text(issue.localizedDescription)
        }
        if !fromShare {
            primary("重新选择") { finish(.failure(issue)) }
        } else if issue == .storage {
            primary("重试") { start() }
        } else {
            primary("重新选择实况") {
                guard work == nil, !finished, !accepted else { return }
                choosing = true
            }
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

    private func start() {
        guard work == nil, !choosing, !accepted, !finished else { return }
        received = 0
        failure = nil
        let batch = providers
        work = Task {
            defer { work = nil }
            do {
                try await ImportStore.enqueue(providers: batch) { received = $0 }
                accepted = true
                if fromShare {
                    if voiceOver { return }
                    try? await Task.sleep(for: .seconds(1.8))
                }
                finish(.success(()))
            } catch is CancellationError {
                finish(nil)
            } catch {
                failure = error as? IntakeError ?? .unavailable
            }
        }
    }

    private func finish(_ result: Result<Void, Error>?) {
        guard !finished else { return }
        finished = true
        completion(result)
    }
}
#endif
