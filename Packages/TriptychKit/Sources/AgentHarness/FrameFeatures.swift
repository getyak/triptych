import CoreGraphics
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

    private static let unmeasured = Self(bounds: canvas, expression: nil, people: false)

    /// The motion pass needs only geometry. Do not repeat the quality model.
    static func motionBounds(_ image: CGImage) async throws -> CGRect? {
        try Task.checkCancellation()
        var humans = DetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        do {
            let (faces, bodies) = try await ImageRequestHandler(image).perform(
                DetectFaceRectanglesRequest(), humans
            )
            try Task.checkCancellation()
            return measured(faces, bodies, scoreFaces: false).bounds
        } catch {
            try Task.checkCancellation()
            #if targetEnvironment(simulator)
            return try await retryOnCPU(image).bounds
            #else
            return canvas
            #endif
        }
    }

    static func inspect(_ image: CGImage) async throws -> Self {
        try Task.checkCancellation()
        var humans = DetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        do {
            let (faces, bodies) = try await ImageRequestHandler(image).perform(
                DetectFaceCaptureQualityRequest(), humans
            )
            try Task.checkCancellation()
            return measured(faces, bodies, scoreFaces: true)
        } catch {
            try Task.checkCancellation()
            #if targetEnvironment(simulator)
            // A simulator may lack the default inference backend. Retry both
            // detectors together once, with no quality model or partial results.
            return try await retryOnCPU(image)
            #else
            return unmeasured
            #endif
        }
    }

    #if targetEnvironment(simulator) || os(macOS)
    static func cpuRequests() -> (DetectFaceRectanglesRequest, DetectHumanRectanglesRequest)? {
        func configure<R: VisionRequest>(_ request: inout R) -> Bool {
            let stages = request.supportedComputeStageDevices
            guard stages[.main] != nil else { return false }
            for (stage, devices) in stages {
                guard let cpu = devices.first(where: {
                    if case .cpu = $0 { return true }
                    return false
                }) else { return false }
                request.setComputeDevice(cpu, for: stage)
            }
            return true
        }
        guard DetectFaceRectanglesRequest.supportedRevisions.contains(.revision3),
              DetectHumanRectanglesRequest.supportedRevisions.contains(.revision2) else { return nil }
        var faces = DetectFaceRectanglesRequest(.revision3)
        var bodies = DetectHumanRectanglesRequest(.revision2)
        bodies.upperBodyOnly = false
        guard configure(&faces), configure(&bodies) else { return nil }
        return (faces, bodies)
    }

    static func retryOnCPU(_ image: CGImage) async throws -> Self {
        try Task.checkCancellation()
        guard let (faces, bodies) = cpuRequests() else { return unmeasured }
        do {
            let (foundFaces, foundBodies) = try await ImageRequestHandler(image).perform(faces, bodies)
            try Task.checkCancellation()
            return measured(foundFaces, foundBodies, scoreFaces: false)
        } catch {
            try Task.checkCancellation()
            return unmeasured
        }
    }
    #endif

    private static func measured(_ faces: [FaceObservation], _ bodies: [HumanObservation],
                                 scoreFaces: Bool) -> Self {
        guard !faces.isEmpty || !bodies.isEmpty else {
            return Self(bounds: nil, expression: nil, people: false)
        }
        var union = CGRect.null
        var scores: [Int] = []
        for observation in faces {
            union = union.union(face(observation.boundingBox.cgRect))
            if scoreFaces {
                let score = observation.captureQuality?.score ?? 0.5
                scores.append(score.isFinite ? Int((min(1, max(0, score)) * 100).rounded()) : 50)
            }
        }
        for body in bodies {
            let box = body.boundingBox.verticallyFlipped().cgRect
            union = union.union(box.insetBy(dx: -0.04 * box.width, dy: -0.05 * box.height))
        }
        // Use the lower quintile, so a group is never judged by its best face.
        let expression = scores.isEmpty ? nil : scores.sorted()[(scores.count - 1) / 5]
        let bounds = union.intersection(canvas)
        guard !bounds.isEmpty, bounds.midX.isFinite, bounds.midY.isFinite else { return unmeasured }
        return Self(bounds: bounds, expression: expression, people: true)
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

    struct Movement {
        let drift: Int
        let action: Int
        let horizontal: Int
        var subject: CGRect? = nil

        // Preserve the original peak scoring for old and new drafts alike.
        var score: Int { max(0, 95 - abs(action - 15) * 3 - drift) }
    }

    /// Estimate camera translation from the outer field before comparing the
    /// center. Large residuals and sudden cuts are less useful than small motion.
    func motion(from prior: Self?) -> Movement? {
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
        let direction = drift <= 16 && (6...55).contains(action)
            ? horizontalDirection(from: prior, camera: offset, baseline: residual) : 0
        var movement = Movement(drift: drift, action: action, horizontal: direction)
        // Local motion can be outside the central scoring region. Discard
        // global motion, low contrast noise and isolated flickering pixels.
        if drift <= 12 {
            var columns = [Int](repeating: 0, count: 12)
            var rows = columns
            for y in stride(from: 4, to: 92, by: 2) {
                for x in stride(from: 4, to: 92, by: 2) {
                    let i = y * width + x
                    if abs(Int(luma[i]) - Int(prior.luma[i + offset])) > 22 + drift * 2 {
                        columns[x / 8] += 1
                        rows[y / 8] += 1
                    }
                }
            }
            let total = rows.reduce(0,+)
            if (32...540).contains(total) {
                func span(_ histogram: [Int]) -> (CGFloat, CGFloat) {
                    var lo = 0, hi = 11, n = 0, m = 0
                    while n + histogram[lo] < total / 10 { n += histogram[lo]; lo += 1 }
                    while m + histogram[hi] < total / 10 { m += histogram[hi]; hi -= 1 }
                    return (CGFloat(lo) / 12, CGFloat(hi - lo + 1) / 12)
                }
                let (x,w) = span(columns), (y,h) = span(rows)
                if w*h <= 0.32 { movement.subject = CGRect(x: x, y: y, width: w, height: h) }
            }
        }
        return movement
    }

    /// Compare the center after camera compensation. Keep the direction
    /// unknown on a weak match, ambiguous texture, or mainly vertical motion.
    private func horizontalDirection(from prior: Self, camera: Int, baseline: Int) -> Int {
        let width = Self.width
        var left = baseline, right = baseline
        for dx in [-4, -3, -2, -1, 1, 2, 3, 4] {
            for dy in -1...1 {
                let shift = camera + dy * width + dx
                var cost = 0
                for y in stride(from: 24, to: 72, by: 4) {
                    for x in stride(from: 24, to: 72, by: 4) {
                        let i = y * width + x
                        cost += abs(Int(luma[i]) - Int(prior.luma[i + shift]))
                    }
                }
                // A match further left in the prior frame is rightward movement.
                if dx < 0 { right = min(right, cost) } else { left = min(left, cost) }
            }
        }
        guard min(left, right) * 4 < baseline * 3, abs(left - right) * 8 > baseline else { return 0 }
        return left < right ? -1 : 1
    }
}
