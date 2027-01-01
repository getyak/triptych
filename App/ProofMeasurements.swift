#if DEBUG
import Foundation
import QuartzCore
import UIKit

/// The display link samples UI delivery only. It cannot measure movie decoding,
/// playback sound or physical temperature. No images, IDs or dates are retained.
@MainActor
final class ProofMeasurements: NSObject {
    enum Stage: String, Codable, Sendable { case first, edit, playback }

    private struct Sample: Codable, Sendable {
        let stage: Stage
        let initialThermal: Int
        var finalThermal = 0
        var elapsedMS = 0
        var previewMS: Int?
        var callbacks = 0
        var callbacksOverBudget = 0
        var maxIntervalMS = 0
        var complete = false
        var retried = false
    }

    private var display: CADisplayLink?
    private var started = 0.0
    private var last = 0.0
    private var budget = 0.0
    private var sample: Sample?
    private let ledger = Ledger()
    private var sequence = 0

    func start(_ stage: Stage) {
        finish(complete: false)
        guard UIApplication.shared.applicationState == .active else { return }
        last = 0
        started = CACurrentMediaTime()
        sample = Sample(stage: stage, initialThermal: ProcessInfo.processInfo.thermalState.rawValue)
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        display = link
        link.add(to: .main, forMode: .common)
    }

    func retry() { sample?.retried = true }

    func preview() { sample?.previewMS = Int((CACurrentMediaTime() - started) * 1000) }

    @objc private func tick(_ link: CADisplayLink) {
        let elapsed = link.timestamp - last
        if last > 0, elapsed > 0, var item = sample {
            item.callbacks += 1
            if budget > 0, elapsed > 1.5 * budget { item.callbacksOverBudget += 1 }
            item.maxIntervalMS = max(item.maxIntervalMS, Int((elapsed * 1000).rounded()))
            sample = item
        }
        last = link.timestamp
        budget = link.targetTimestamp - link.timestamp
    }

    func finish(complete: Bool) {
        display?.invalidate()
        display = nil
        guard var item = sample else { return }
        sample = nil
        item.elapsedMS = Int((CACurrentMediaTime() - started) * 1000)
        item.finalThermal = ProcessInfo.processInfo.thermalState.rawValue
        item.complete = complete
        sequence += 1
        let index = sequence
        Task { [ledger] in await ledger.append(item, index: index) }
    }

    private actor Ledger {
        var recent: [Int: Sample] = [:]
        func append(_ item: Sample, index: Int) {
            recent[index] = item
            if recent.count > 32, let oldest = recent.keys.min() { recent[oldest] = nil }
            let rows = recent.keys.sorted().compactMap { recent[$0] }
            let url = URL.cachesDirectory.appending(path: "proof-timing.json")
            try? JSONEncoder().encode(rows).write(to: url, options: [.atomic, .completeFileProtection])
        }
    }
}
#endif
