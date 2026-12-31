import CoreImage
import Foundation
import MediaEngine
import Metal

/// One Metal-backed graph for both the proof and encoded frames. This is an
/// original SDR recipe. It needs no downloaded LUTs, fonts or film scans.
struct FilmLab {
    let context: CIContext
    static let paper = CGColorSpace(name: CGColorSpace.sRGB)!
    static let video = CGColorSpace(name: CGColorSpace.itur_709)!
    private let grain: CIImage

    init() {
        let options: [CIContextOption: Any] = [
            .workingFormat: CIFormat.RGBAh,
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
            .cacheIntermediates: false
        ]
        if let device = MTLCreateSystemDefaultDevice() {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }

        // A fixed, zero-centred texture. Using two samples gives a triangular
        // density distribution with quieter tails than uniform white noise.
        var state: UInt32 = 0x1f31a209
        func random() -> Int {
            state ^= state << 13
            state ^= state >> 17
            state ^= state << 5
            return Int(state & 255)
        }
        let texture = Data((0..<(512 * 512)).map { _ in UInt8((random() + random()) >> 1) })
        grain = CIImage(bitmapData: texture, bytesPerRow: 512, size: CGSize(width: 512, height: 512),
                        format: .L8, colorSpace: nil)
            .applyingFilter("CIAffineTile")
    }

    func image(_ sources: [CIImage], frames: [CGRect], exposures: [Exposure],
               mood: Mood, phase: Int, halo: Bool, scale: CGFloat = 1) throws -> CIImage {
        let size = CGAffineTransform(scaleX: scale, y: scale)
        let canvas = PrintGeometry.canvas.applying(size)
        var print = CIImage(color: CIColor(red: 0.006, green: 0.006, blue: 0.007)).cropped(to: canvas)
        for index in frames.indices {
            let box = frames[index].applying(size)
            let slot = CGRect(x: box.minX, y: canvas.height - box.maxY, width: box.width, height: box.height)
            let source = sources[index]
            let mapping = try PrintGeometry.placement(source: source.extent, slot: slot,
                                                       protectedArea: exposures[index].protectedArea)
            let bounds = source.extent.applying(mapping).intersection(slot)
            let crop = source.clampedToExtent().transformed(by: mapping).cropped(to: bounds)
            let layer = grade(crop, mood: mood, glow: halo, scale: scale).cropped(to: bounds)
            print = layer.composited(over: print)
        }
        let strength: CGFloat = switch mood {
        case .analog: 0.075
        case .monochrome: 0.055
        case .night: 0.028
        case .automatic, .clear: 0
        }
        if strength > 0 {
            let noise = grain.transformed(by: CGAffineTransform(translationX: CGFloat(phase * 73),
                                                               y: CGFloat(phase * 131)))
                .transformed(by: size).cropped(to: canvas)
                .applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: strength)
                ])
            print = noise.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: print])
        }
        return print.cropped(to: canvas)
    }

    private func grade(_ source: CIImage, mood: Mood, glow: Bool, scale: CGFloat) -> CIImage {
        let base: CIImage
        let saturation: Double
        let levels: [CGFloat]
        let gains: (CGFloat, CGFloat, CGFloat)
        switch mood {
        case .automatic:
            return source
        case .clear:
            base = source
            saturation = 0.87
            levels = [0.025, 0.29, 0.555, 0.8, 1]
            gains = (0.992, 1.015, 1.032)
        case .analog:
            base = glow ? halation(source, scale: scale) : source
            saturation = 0.91
            levels = [0.077, 0.238, 0.516, 0.776, 0.953]
            gains = (1.064, 1.006, 0.917)
        case .night:
            base = glow ? halation(source, scale: scale) : source
            saturation = 0.82
            levels = [0.028, 0.212, 0.465, 0.747, 0.945]
            gains = (0.909, 0.984, 1.10)
        case .monochrome:
            let mix = CIVector(x: 0.32, y: 0.59, z: 0.09, w: 0)
            base = source.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": mix, "inputGVector": mix, "inputBVector": mix
            ])
            saturation = 1
            levels = [0.043, 0.207, 0.49, 0.808, 0.989]
            gains = (1, 1, 1)
        }
        let points = Dictionary(uniqueKeysWithValues: levels.enumerated().map { i, value in
            ("inputPoint\(i)", CIVector(x: CGFloat(i) / 4, y: value))
        })
        return base.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation])
            .applyingFilter("CIToneCurve", parameters: points)
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: gains.0, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: gains.1, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: gains.2, w: 0)
            ])
    }

    /// Soften only the light that escapes a highlight. Clamp each strip before
    /// blurring so a lamp in one frame never leaks into another.
    private func halation(_ image: CIImage, scale: CGFloat) -> CIImage {
        let luminance = CIVector(x: 0.4252, y: 1.4304, z: 0.1444, w: 0)
        let highlights = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": luminance, "inputGVector": luminance, "inputBVector": luminance,
            "inputBiasVector": CIVector(x: -1.12, y: -1.12, z: -1.12, w: 0)
        ]).applyingFilter("CIColorClamp")
        let blur = highlights.clampedToExtent().transformed(by: .init(scaleX: 0.5, y: 0.5))
            .applyingGaussianBlur(sigma: 5.5 * scale)
            .transformed(by: .init(scaleX: 2, y: 2)).cropped(to: image.extent)
        let ring = highlights.applyingFilter("CISubtractBlendMode", parameters: [kCIInputBackgroundImageKey: blur])
            .applyingFilter("CIColorClamp")
            .applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: 0.105, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: 0.037, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: 0.013, w: 0)
            ])
        return ring.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: image])
    }
}
