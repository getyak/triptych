import CoreImage
import Foundation
import MediaEngine

/// One pass over the selected moments. Measurements live only for this call,
/// so a new roll can safely reuse a path after the file lease ends.
public actor ColorMatcher {
    private struct Sample: Hashable {
        let movie: URL
        let peak: Double
    }

    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private var revision = UUID()

    public init() {}

    public func grades(for exposures: [Exposure], reference: Int) async throws -> [TileGrade] {
        guard exposures.indices.contains(reference), exposures.count <= Journey.size.upperBound else {
            throw FilmError.invalidPlan
        }
        let request = UUID()
        revision = request
        var cache: [Sample: TileMeter] = [:]
        var readings: [TileMeter] = []
        for exposure in exposures {
            try check(request)
            let key = Sample(movie: exposure.pair.movie, peak: exposure.peak)
            var reading: TileMeter
            if let previous = cache[key] {
                reading = previous
            } else {
                let clip = try await SourceClip(exposure)
                try check(request)
                // Use the same upright, HDR-mapped movie frame as the proof.
                let image = try await clip.thumbnail(maximum: 128)
                try check(request)
                reading = try measure(image)
                cache[key] = reading
            }
            reading.protectPeople = exposure.protectedArea != nil
            readings.append(reading)
        }
        try check(request)
        return try TileMeter.grades(readings, reference: reference)
    }

    private func check(_ request: UUID) throws {
        try Task.checkCancellation()
        guard revision == request else { throw CancellationError() }
        guard ProcessInfo.processInfo.thermalState != .critical else { throw FilmError.coolingDown }
    }

    private func measure(_ image: CIImage) throws -> TileMeter {
        let bounds = image.extent.integral
        guard (1...128).contains(bounds.width), (1...128).contains(bounds.height) else {
            throw FilmError.invalidFrame
        }
        let stride = Int(bounds.width) * 4
        var pixels = [UInt8](repeating: 0, count: stride * Int(bounds.height))
        context.render(image, toBitmap: &pixels, rowBytes: stride, bounds: bounds,
                       format: .RGBA8, colorSpace: FilmLab.paper)
        return TileMeter(rgba: pixels)
    }
}

/// A robust middle reading plus the ends of the distribution. The histogram
/// uses square-root linear luminance to retain resolution in the shadows.
struct TileMeter {
    private static let linear: [Double] = (0...255).map { value in
        let v = Double(value) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private let toe: Double
    private let middle: Double
    private let shoulder: Double
    private let balance: SIMD2<Double>?
    private let dramaticLight: Bool
    var protectPeople = false

    init(rgba: [UInt8]) {
        precondition(!rgba.isEmpty && rgba.count.isMultiple(of: 4))
        var histogram = [Int](repeating: 0, count: 256)
        let count = rgba.count / 4
        var neutralCount = 0, amberCount = 0
        var sum = SIMD2<Double>.zero, squares = SIMD2<Double>.zero
        for i in stride(from: 0, to: rgba.count, by: 4) {
            let r = Self.linear[Int(rgba[i])]
            let g = Self.linear[Int(rgba[i + 1])]
            let b = Self.linear[Int(rgba[i + 2])]
            let y = sqrt(0.2126 * r + 0.7152 * g + 0.0722 * b)
            histogram[Int((255 * y).rounded())] += 1

            // Never treat saturated subjects, deep noise, or clipped whites
            // as grey cards. A dominant amber field can be intentional light.
            let peak = max(r, g, b)
            if r > g, g >= b, r - b > 0.38 * peak { amberCount += 1 }
            guard y > 0.18, y < 0.87, peak - min(r, g, b) < 0.26 * peak else { continue }
            let chroma = SIMD2(0.5 * log2(r / b), log2(sqrt(r * b) / g))
            sum += chroma
            squares += chroma * chroma
            neutralCount += 1
        }
        func percentile(_ percent: Int) -> Double {
            var remaining = (count * percent + 99) / 100
            for (index, frequency) in histogram.enumerated() {
                remaining -= frequency
                if remaining <= 0 { return Double(index) / 255 }
            }
            return 1
        }
        let low = percentile(10), median = percentile(50), high = percentile(95)
        toe = low
        middle = (percentile(25) + 2 * median + percentile(75)) / 4
        shoulder = high
        dramaticLight = median < 0.20 || (low < 0.11 && high > 0.84)

        // Two opposing illuminants can average to an apparently good neutral.
        // Reject scattered evidence instead of shifting both sets of colours.
        let n = Double(max(1, neutralCount))
        let mean = sum / n
        let variance = squares / n - mean * mean
        let reliable = !dramaticLight && amberCount * 5 < count && neutralCount * 12 >= count
            && max(variance.x, variance.y) < 0.09 * 0.09
        balance = reliable ? mean : nil
    }

    static func grades(_ readings: [Self], reference: Int) throws -> [TileGrade] {
        guard readings.indices.contains(reference) else { throw FilmError.invalidPlan }
        func median(_ values: [Double]) -> Double {
            let sorted = values.sorted()
            return (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
        }
        // Let the lead guide the set. A night or silhouette lead should not
        // force daylight frames toward black. Retain a small 18% grey prior.
        let lead = readings[reference]
        let ordinary = readings.filter { !$0.dramaticLight }
        let group = median((ordinary.isEmpty ? readings : ordinary).map(\.middle))
        let primary = lead.dramaticLight ? group : lead.middle
        let target = min(0.64, max(0.28, 0.55 * primary + 0.35 * group + 0.10 * sqrt(0.18)))
        let neutrals = readings.compactMap(\.balance)
        let average = neutrals.isEmpty ? SIMD2<Double>.zero
            : SIMD2(median(neutrals.map(\.x)), median(neutrals.map(\.y)))
        let white = (lead.balance ?? average) * 0.50 + average * 0.25

        return readings.map { tile in
            let strength = tile.dramaticLight ? 0.13 : (tile.protectPeople ? 0.55 : 1)
            // Values are square roots of linear light. Correct only 27% of
            // the measured difference in stops, preserving the lighting ratio.
            let delta = 0.54 * log2(target / max(0.01, tile.middle))
            let lift = min(0.15, max(0, 0.23 - tile.toe))
            let roll = min(0.25, max(0, (tile.shoulder - 0.80) * 1.25))
            let cast = white - (tile.balance ?? white)
            return TileGrade(exposureEV: strength * min(0.40, max(-0.40, delta)),
                             shadowsEV: strength * lift, highlightsEV: -roll,
                             warmthEV: strength * 0.42 * cast.x, tintEV: strength * 0.30 * cast.y)
        }
    }
}
