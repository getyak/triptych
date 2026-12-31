#if os(iOS)
import MediaEngine
import SwiftUI

/// Shared between the two processes. Only a committed manifest reaches success.
/// A late cancel after the commit always reports the actual successful transfer.
public struct IntakeProgress: View {
    private let providers: [NSItemProvider]
    private let fromShare: Bool
    private let completion: @MainActor (Result<Void, Error>?) -> Void
    @State private var work: Task<Void, Never>?
    @State private var received = 0
    @State private var failure: IntakeError?
    @State private var accepted = false
    @State private var finished = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    public init(providers: [NSItemProvider], fromShare: Bool,
                completion: @escaping @MainActor (Result<Void, Error>?) -> Void) {
        self.providers = providers
        self.fromShare = fromShare
        self.completion = completion
    }

    public var body: some View {
        ZStack {
            Darkroom.canvas.ignoresSafeArea()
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
                            Text(failure.localizedDescription).font(.body)
                            if !fromShare {
                                Button("重新选择") { finish(.failure(failure)) }
                                    .buttonStyle(.glassProminent)
                            } else if [.storage, .unavailable].contains(failure) {
                                Button("重试") { start() }.buttonStyle(.glassProminent)
                            }
                        } else if accepted {
                            Text("已接收 \(received) 张实况照片").font(.headline)
                            if fromShare {
                                Text("打开 Triptych 开始显影").foregroundStyle(.secondary)
                                Button("完成") { finish(.success(())) }.buttonStyle(.glassProminent)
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
        .preferredColorScheme(.dark)
        .onAppear { if work == nil && failure == nil && !accepted { start() } }
        .onDisappear { work?.cancel() }
    }

    private func start() {
        guard work == nil, !finished else { return }
        received = 0
        failure = nil
        work = Task {
            defer { work = nil }
            do {
                try await ImportStore.enqueue(providers: providers) { received = $0 }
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
