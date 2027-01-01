import CoreHaptics
import UIKit

@MainActor
final class Dial {
    enum Pulse { case detent, autoStop, latch, shutter, eject, saved }
    private var engine: CHHapticEngine?
    private var warming = false
    private var on = false
    private var last: ContinuousClock.Instant?
    private var pendingStop: Task<Void, Never>?
    private var enabled = false

    func prepare() {
        enabled = true
        guard !warming, !on, !ProcessInfo.processInfo.isLowPowerModeEnabled,
              CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            if engine == nil {
                let newEngine = try CHHapticEngine()
                newEngine.playsHapticsOnly = true
                newEngine.isAutoShutdownEnabled = true
                newEngine.stoppedHandler = { [weak self] _ in
                    Task { @MainActor in self?.on = false }
                }
                newEngine.resetHandler = { [weak self] in
                    Task { @MainActor in
                        self?.on = false
                        if self?.enabled == true { self?.prepare() }
                    }
                }
                engine = newEngine
            }
            warming = true
            engine?.start { [weak self] error in
                Task { @MainActor in
                    self?.warming = false
                    self?.on = error == nil && self?.enabled == true
                }
            }
        } catch { on = false }
    }

    func settle(automatic: Bool) {
        cancelPending()
        guard enabled else { return }
        // Short sweeps should land on one detent, not rattle through every intermediate one.
        pendingStop = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(55)) } catch { return }
            guard !Task.isCancelled, let self else { return }
            pendingStop = nil
            fire(automatic ? .autoStop : .detent)
        }
    }

    func cancelPending() {
        pendingStop?.cancel()
        pendingStop = nil
    }

    func stop() {
        cancelPending()
        enabled = false
        on = false
        engine?.stop(completionHandler: nil)
    }

    func fire(_ pulse: Pulse) {
        cancelPending()
        guard enabled, UIApplication.shared.applicationState == .active,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        if pulse == .detent, let last, last.duration(to: .now) < .milliseconds(55) { return }
        last = .now
        guard on, let engine else {
            prepare()
            UISelectionFeedbackGenerator().selectionChanged()
            return
        }
        func click(_ time: Double, _ intensity: Float, _ sharpness: Float, length: Double = 0) -> CHHapticEvent {
            CHHapticEvent(eventType: length > 0 ? .hapticContinuous : .hapticTransient, parameters: [
                .init(parameterID: .hapticIntensity, value: intensity),
                .init(parameterID: .hapticSharpness, value: sharpness)
            ], relativeTime: time, duration: length)
        }
        let events: [CHHapticEvent] = switch pulse {
        case .detent: [click(0, 0.27, 0.72)]
        case .autoStop: [click(0, 0.40, 0.50), click(0.034, 0.13, 0.35)]
        case .latch: [click(0, 0.32, 0.47)]
        case .shutter: [click(0, 0.49, 0.80), click(0.026, 0.22, 0.42)]
        case .eject: [click(0, 0.17, 0.22, length: 0.145), click(0.168, 0.42, 0.55)]
        case .saved: [click(0, 0.24, 0.36), click(0.076, 0.4, 0.53)]
        }
        do {
            let pattern = try CHHapticPattern(events: events, parameters: [])
            try engine.makePlayer(with: pattern).start(atTime: CHHapticTimeImmediate)
        } catch {
            on = false
            UISelectionFeedbackGenerator().selectionChanged()
        }
    }
}
