/// Nine equally spaced source samples, displayed with one point between cells.
/// The center of each image, not the outer edge of its cell, is its timestamp.
public struct FrameStripScale: Sendable, Equatable {
    public let range: ClosedRange<Double>
    public static let count = 9
    private var span: Double { range.upperBound - range.lowerBound }

    public init(range: ClosedRange<Double>) { self.range = range }

    /// A director-selected CMTime can land exactly on the trailing margin
    /// even when subtracting two Doubles puts the endpoint one ULP earlier.
    /// Keep manual choices strict so they round-trip through PrintSession.
    public func accepts(_ time: Double, automatic: Bool) -> Bool {
        guard time.isFinite else { return false }
        if range.contains(time) { return true }
        guard automatic, time >= range.lowerBound else { return false }
        return Self.sameMoment(time, range.upperBound)
    }

    public static func sameMoment(_ a: Double, _ b: Double) -> Bool {
        a.isFinite && b.isFinite && abs(a - b) <= 4 * max(a.ulp, b.ulp)
    }

    public var samples: [Double] {
        (0..<Self.count).map { value(Double($0) / Double(Self.count - 1)) }
    }

    private func value(_ fraction: Double) -> Double {
        if fraction <= 0 { return range.lowerBound }
        if fraction >= 1 { return range.upperBound }
        return range.lowerBound + span * fraction
    }

    private func fraction(_ time: Double) -> Double {
        guard span > 0, time.isFinite else { return 0 }
        return min(1, max(0, (time - range.lowerBound) / span))
    }

    public func nearest(to time: Double) -> Int {
        Int((fraction(time) * Double(Self.count - 1)).rounded())
    }

    private func inset(_ width: Double) -> Double {
        max(0, ((width + 1) / Double(Self.count) - 1) / 2)
    }

    public func time(at x: Double, width: Double) -> Double {
        guard width > 0, width.isFinite, x.isFinite else { return range.lowerBound }
        let edge = inset(width)
        return value((x - edge) / (width - 2 * edge))
    }

    public func position(at time: Double, width: Double) -> Double {
        guard width > 0, width.isFinite else { return 0 }
        let edge = inset(width)
        return edge + fraction(time) * (width - 2 * edge)
    }
}
