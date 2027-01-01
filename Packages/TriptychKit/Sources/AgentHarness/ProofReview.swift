import CoreGraphics
import Foundation
import ImageIO

/// A technical check of the composited output, not a rating of the people in it.
/// Measure after cropping and grading. Frames are top-left output pixel rects.
public struct ProofReview: Equatable, Sendable {
    public let score: Int
    public let exposure: Int
    public let framing: Int
    public let harmony: Int
    public let detail: Int
    public let dividedSlots: [Int]

    public init?(file: URL, panels: [CGRect], coverage: [Double]) {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 960] as CFDictionary
        guard let file = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(file, 0, options) else { return nil }
        self.init(image: image, panels: panels, coverage: coverage)
    }

    public init?(image: CGImage, panels: [CGRect], coverage: [Double]) {
        guard (1...6).contains(panels.count), panels.count == coverage.count,
              coverage.allSatisfy({ (0...1).contains($0) }) else { return nil }
        var lights = [Int](), temperatures = [Int](), clarity = [Int](), exposures = [Int]()
        let canvas = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let scale = CGAffineTransform(scaleX: CGFloat(image.width) / canvas.width,
                                      y: CGFloat(image.height) / canvas.height)
        var dividers = [Int]()
        for (index, panel) in panels.enumerated() {
            guard !panel.isEmpty, canvas.contains(panel),
                  let tile = image.cropping(to: panel.applying(scale).integral),
                  let features = try? FrameFeatures(tile), let sample = ColorSample(tile) else { return nil }
            if InteriorRule.likely(in: tile) { dividers.append(index) }
            lights.append(features.brightness)
            temperatures.append(sample.warmth)
            clarity.append(features.detail)
            exposures.append(features.exposure)
        }
        func spread(_ values: [Int]) -> Int { (values.max() ?? 0) - (values.min() ?? 0) }
        exposure = ((exposures.min() ?? 0) + exposures.reduce(0,+) / panels.count) / 2
        framing = Int(((coverage.min() ?? 0) * 100).rounded())
        harmony = max(0, 100 - max(0, spread(lights) - 32) / 2 - max(0, spread(temperatures) - 20))
        detail = clarity.reduce(0,+) / panels.count
        dividedSlots = dividers
        let base = (30 * exposure + 35 * framing + 20 * harmony + 15 * detail + 50) / 100
        score = max(0, base - min(30, 18 * dividers.count))
    }

    public func improves(_ original: Self) -> Bool {
        dividedSlots.count <= original.dividedSlots.count && score >= original.score + 3 && framing >= original.framing && exposure >= original.exposure - 3
    }
}

/// A thin interior dark rule with brighter content on both sides is weak
/// evidence of a print inside a panel. A matte or one contrast edge is not.
enum InteriorRule {
    static func likely(in image: CGImage) -> Bool {
        guard image.width > 48, image.height > 48 else { return false }
        return test(image, vertical: false) || test(image, vertical: true)
    }

    private static func test(_ image: CGImage, vertical: Bool) -> Bool {
        let line = 48, rows = min(960, vertical ? image.width : image.height)
        let width = vertical ? rows : line, height = vertical ? line : rows
        var pixels = [UInt8](repeating: 0, count: width * height)
        let read = pixels.withUnsafeMutableBytes { bytes in
            guard let ctx = CGContext(data: bytes.baseAddress, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard read else { return false }
        let step = vertical ? 1 : width
        let stride = vertical ? width : 1
        for row in (rows / 8)..<(rows - rows / 8) {
            var votes = 0
            for x in 0..<line {
                let i = row * step + x * stride
                let value = Int(pixels[i])
                if value < 64, Int(pixels[i-4*step]) - value > 27,
                   Int(pixels[i+4*step]) - value > 27 { votes += 1 }
            }
            if votes >= 33 { return true }
        }
        return false
    }
}
