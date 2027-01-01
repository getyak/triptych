#if os(iOS)
import MediaEngine
import SwiftUI

/// Picker and share use the same import transaction. A late cancellation
/// cannot turn a successful commit back into a failed attempt.
public struct IntakeProgress: View {
    private let fromShare: Bool
    private let layout: PrintLayout
    private let completion: @MainActor (Result<UUID, Error>?) -> Void
    @State private var selection: [NSItemProvider]
    @State private var supplement: IntakeSupplement<NSItemProvider>?
    @State private var pickerLimit: Int?
    @State private var work: Task<Void, Never>?
    @State private var checked = 0
    @State private var failure: IntakeError?
    @State private var committed: IntakeReport?
    @State private var needsConfirmation = false
    @State private var finished = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    public init(providers: [NSItemProvider], fromShare: Bool, layout: PrintLayout = .triptych,
                completion: @escaping @MainActor (Result<UUID, Error>?) -> Void) {
        _selection = State(initialValue: providers)
        _failure = State(initialValue: ImportStore.shareIssue(providers: providers))
        self.fromShare = fromShare
        self.layout = layout
        self.completion = completion
    }

    public var body: some View {
        ZStack {
            Darkroom.canvas.ignoresSafeArea()
            if let pickerLimit {
                SystemPicker(limit: pickerLimit) { providers in
                    guard self.pickerLimit != nil, !finished else { return }
                    self.pickerLimit = nil
                    guard !providers.isEmpty else { return }
                    if pickerLimit < Journey.size.upperBound {
                        guard let combined = supplement?.adding(providers) else { return }
                        start(combined)
                    } else {
                        start(providers)
                    }
                }
            } else {
                status
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { if failure == nil, supplement == nil { start(selection) } }
        .onDisappear { work?.cancel() }
    }

    private var status: some View {
        GeometryReader { space in
            ScrollView {
                VStack(spacing: 18) {
                    Image(systemName: committed == nil ? "livephoto" : "checkmark.circle")
                        .font(.largeTitle.weight(.light)).foregroundStyle(Darkroom.amber)
                        .accessibilityHidden(true)
                    Text("Triptych").font(Darkroom.title)
                    if let committed {
                        Text("已接收 \(committed.count) 张实况照片").font(.headline)
                        if committed.skipped > 0 {
                            Text("已跳过 \(committed.skipped) 张不完整、过短或重复的照片。")
                        }
                        if fromShare { Text("打开 Triptych 开始显影").foregroundStyle(.secondary) }
                        if fromShare || needsConfirmation {
                            primary("完成") { finish(.success(committed.id)) }
                        }
                    } else {
                        if let supplement {
                            let needed = Journey.size.lowerBound - supplement.count
                            Text("已选好 \(supplement.count) 张，还差 \(needed) 张实况").font(.headline)
                            if selection.count > supplement.count {
                                Text("跳过了 \(selection.count - supplement.count) 张。请补选不同的完整实况，每张动态画面至少 1.8 秒。")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            Text("已选的会保留，补选后一起检查。")
                                .font(.callout).foregroundStyle(.secondary)
                            primary("再选 \(needed) 张实况") { pickerLimit = supplement.capacity }
                            Button("重新选择全部") { pickerLimit = Journey.size.upperBound }
                        } else if let failure {
                            Text(failure.localizedDescription).font(.headline)
                            if failure == .storage {
                                primary("重试") { start(selection) }
                            } else {
                                Text("请选 3–30 张不同的实况照片，每张动态画面至少 1.8 秒。")
                                    .font(.callout).foregroundStyle(.secondary)
                                primary("重新选择实况") { pickerLimit = Journey.size.upperBound }
                                if failure == .unavailable || failure == .noUsableLive {
                                    Button("重试") { start(selection) }
                                }
                            }
                        } else {
                            Text("正在检查  \(checked) / \(selection.count)").monospacedDigit().font(.headline)
                            ProgressView(value: Double(checked), total: Double(max(1, selection.count)))
                                .tint(Darkroom.amber).accessibilityLabel("已检查的照片")
                            Text("自动跳过不完整的实况，原片不变").font(.callout).foregroundStyle(.secondary)
                        }
                        Button("取消") {
                            if let work { work.cancel() }
                            else { finish(nil) }
                        }
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .padding(28)
                .frame(maxWidth: .infinity, minHeight: space.size.height)
                .foregroundStyle(Darkroom.paper)
            }
        }
    }

    private func primary(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.headline).foregroundStyle(.black)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.glassProminent)
        .tint(Darkroom.amber)
    }

    private func start(_ batch: [NSItemProvider]) {
        guard work == nil, pickerLimit == nil, committed == nil, !finished else { return }
        selection = batch
        supplement = nil
        checked = 0
        failure = nil
        work = Task {
            defer { work = nil }
            do {
                let report = try await ImportStore.enqueue(providers: batch, layout: layout) { checked = $0 }
                needsConfirmation = voiceOver && (fromShare || report.skipped > 0)
                committed = report
                if needsConfirmation { return }
                if fromShare || report.skipped > 0 {
                    try? await Task.sleep(for: .seconds(fromShare ? 1.8 : 1.2))
                }
                finish(.success(report.id))
            } catch is CancellationError {
                finish(nil)
            } catch let shortage as IntakeShortfall {
                supplement = IntakeSupplement(batch, shortage: shortage)
                if supplement == nil { failure = .noUsableLive }
            } catch {
                failure = error as? IntakeError ?? .storage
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
