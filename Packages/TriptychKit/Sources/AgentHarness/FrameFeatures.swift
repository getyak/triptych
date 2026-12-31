import Foundation
import MediaEngine
import Vision

struct SubjectProtection {
    static let canvas = CGRect(x: 0, y: 0, width: 1, height: 1)
    let bounds: CGRect?
    let expression: Int?
    let people: Bool

    static func face(_ box: CGRect) -> CGRect {
        // Vision's lower-left origin becomes the renderer's top-left origin.
        CGRect(x: box.minX - 0.12 * box.width, y: 1 - box.maxY - 0.2 * box.height,
               width: box.width * 1.24, height: box.height * 1.32).intersection(canvas)
    }

    static func inspect(_ image: CGImage) async throws -> Self {
        var humans = DetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        do {
            let (faces, bodies) = try await ImageRequestHandler(image).perform(
                DetectFaceCaptureQualityRequest(), humans
            )
            try Task.checkCancellation()
            var union = CGRect.null
            var scores: [Int] = []
            for observation in faces {
                union = union.union(face(observation.boundingBox.cgRect))
                let score = observation.captureQuality?.score ?? 0.5
                scores.append(score.isFinite ? Int((min(1, max(0, score)) * 100).rounded()) : 50)
            }
            for body in bodies {
                let box = body.boundingBox.verticallyFlipped().cgRect
                union = union.union(box.insetBy(dx: -0.04 * box.width, dy: -0.05 * box.height))
            }
            // Use the lower quintile, so a group is never judged by its best face.
            let expression = scores.isEmpty ? nil : scores.sorted()[(scores.count - 1) / 5]
            guard !faces.isEmpty || !bodies.isEmpty else {
                return Self(bounds: nil, expression: nil, people: false)
            }
            let bounds = union.intersection(canvas)
            guard !bounds.isEmpty, bounds.midX.isFinite, bounds.midY.isFinite else {
                return Self(bounds: canvas, expression: nil, people: false)
            }
            return Self(bounds: bounds, expression: expression, people: true)
        } catch {
            try Task.checkCancellation()
            // Absence of a measurement does not authorize a tighter crop.
            return Self(bounds: canvas, expression: nil, people: false)
        }
    }
}

/// A small luma plane per sample. Never stored outside the lifetime of a clip.
struct FrameFeatures {
    private static let width = 96
    private let luma: [UInt8]
    let detail: Int
    let exposure: Int
    let brightness: Int
    let fingerprint: UInt64

    init(_ image: CGImage) throws {
        let width = Self.width
        var pixels = [UInt8](repeating: 0, count: width * width)
        try pixels.withUnsafeMutableBytes { buffer in
            guard let bitmap = CGContext(data: buffer.baseAddress, width: width, height: width,
                                         bitsPerComponent: 8, bytesPerRow: width,
                                         space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            else { throw ImportFailure.unavailable }
            bitmap.interpolationQuality = .high
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: width, height: width))
        }
        var total = 0, clipped = 0, gradient = 0
        var tiles = [Int](repeating: 0, count: 64)
        for y in 0..<width {
            for x in 0..<width {
                let i = y * width + x
                let value = Int(pixels[i])
                total += value
                tiles[y / 12 * 8 + x / 12] += value
                if value < 5 || value > 250 { clipped += 1 }
                if x > 0 && y > 0 {
                    let dx = abs(value - Int(pixels[i - 1]))
                    let dy = abs(value - Int(pixels[i - width]))
                    gradient += min(80, max(0, dx + dy - 4))
                }
            }
        }
        luma = pixels
        detail = min(100, gradient * 5 / pixels.count)
        exposure = 100 - clipped * 100 / pixels.count
        brightness = total / pixels.count
        // A little hysteresis keeps quantization noise out of flat skies.
        fingerprint = tiles.reduce(UInt64(0)) { bits, value in
            (bits << 1) | (value * 64 > total + pixels.count * 3 ? 1 : 0)
        }
    }

    /// Estimate camera translation from the outer field before comparing the
    /// center. Large residuals and sudden cuts are less useful than small motion.
    func motion(from prior: Self?) -> Int? {
        guard let prior, detail > 4, prior.detail > 4 else { return nil }
        let width = Self.width
        var best = Int.max, offset = 0
        for dy in -3...3 {
            for dx in -3...3 {
                var cost = abs(dx) + abs(dy)
                let shift = dy * width + dx
                for y in stride(from: 6, to: width, by: 12) {
                    for x in stride(from: 6, to: width, by: 12) {
                        if (24..<72).contains(x) && (24..<72).contains(y) { continue }
                        let i = y * width + x
                        cost += abs(Int(luma[i]) - Int(prior.luma[i + shift]))
                    }
                }
                if cost < best { best = cost; offset = shift }
            }
        }
        var residual = 0
        for y in stride(from: 24, to: 72, by: 4) {
            for x in stride(from: 24, to: 72, by: 4) {
                let i = y * width + x
                residual += abs(Int(luma[i]) - Int(prior.luma[i + offset]))
            }
        }
        let drift = best / 48
        let action = max(0, residual / 144 - drift)
        return max(0, 95 - abs(action - 15) * 3 - drift)
    }
}
