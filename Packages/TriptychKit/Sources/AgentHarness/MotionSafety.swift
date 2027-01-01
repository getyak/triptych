import Foundation
import MediaEngine

enum MotionSafety {
    /// Include both displayed endpoints. Review up to twelve frames of a
    /// moving panel, reusing samples already observed within one output tick
    /// interval. A still contact-sheet panel has no window to inspect.
    static func samples(start: Int, count: Int, inspected: Set<Int>, highRisk: Bool) -> [Int] {
        guard (54...72).contains(count) else { return [] }
        let intervals = highRisk ? 11 : 8
        return (0...intervals).compactMap { i in
            let frame = (i * (count - 1) + intervals / 2) / intervals
            let tick = start + frame * MovieWindow.ticks
            let tolerance = frame == 0 || frame == count - 1 ? 0 : MovieWindow.ticks
            return inspected.contains(where: { abs($0 - tick) <= tolerance }) ? nil : tick
        }
    }

    static func padded(_ box: CGRect, highRisk: Bool) -> CGRect {
        let inset: CGFloat = highRisk ? 0.04 : 0.02
        return box.insetBy(dx: -inset, dy: -inset).intersection(SubjectProtection.canvas)
    }
}
