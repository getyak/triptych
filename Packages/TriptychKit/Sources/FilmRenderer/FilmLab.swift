import CoreImage
import Foundation
import MediaEngine
import Metal

/// One Metal-backed graph for both the proof and encoded frames. This is an
/// original SDR recipe. It needs no downloaded LUTs, fonts or film scans.
final class FilmLab {
    let context: CIContext
    static let paper = CGColorSpace(name: CGColorSpace.sRGB)!
    static let video = CGColorSpace(name: CGColorSpace.itur_709)!
    private let device: (any MTLDevice)?
    private lazy var grain = Emulsion.image(device: device)
    private var correction = TileCorrection()

    init() {
        let options: [CIContextOption: Any] = [
            .workingFormat: CIFormat.RGBAh,
            .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!,
            .cacheIntermediates: false
        ]
        device = MTLCreateSystemDefaultDevice()
        if let device {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }
    }

    func image(_ sources: [CIImage], frames: [CGRect], exposures: [Exposure],
               mood: Mood, process: FilmProcess = .refined, phase: Int, halo: Bool, scale: CGFloat = 1) throws -> CIImage {
        let size = CGAffineTransform(scaleX: scale, y: scale)
        let canvas = PrintGeometry.canvas.applying(size)
        var print = CIImage(color: CIColor(red: 0.006, green: 0.006, blue: 0.007)).cropped(to: canvas)
        for index in frames.indices {
            let box = frames[index].applying(size)
            let slot = CGRect(x: box.minX, y: canvas.height - box.maxY, width: box.width, height: box.height)
            let source = sources[index]
            let exposure = exposures[index]
            let mapping: CGAffineTransform
            if let geometry = exposure.geometry {
                guard geometry.panel == frames[index] else { throw FilmError.invalidPlan }
                mapping = geometry.mapping(exposure.crop, extent: source.extent, slot: slot)
            } else {
                guard exposure.crop == nil else { throw FilmError.invalidPlan }
                mapping = try PrintGeometry.placement(source: source.extent, slot: slot,
                                                      protectedArea: exposure.protectedArea,
                                                      focalArea: exposure.focalArea)
            }
            let bounds = source.extent.applying(mapping).intersection(slot)
            let crop = source.clampedToExtent().transformed(by: mapping).cropped(to: bounds)
            let layer = grade(crop, tile: exposure.grade, mood: mood, process: process,
                              glow: halo, scale: scale).cropped(to: bounds)
            print = layer.composited(over: print)
        }
        let strength: CGFloat = switch mood {
        case .analog: 0.115
        case .monochrome: 0.09
        case .night: 0.048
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

    func grade(_ image: CIImage, tile: TileGrade, mood: Mood, process: FilmProcess,
               glow: Bool, scale: CGFloat) -> CIImage {
        let source = correction.apply(tile, to: image)
        let base: CIImage
        let saturation: Double
        let levels: [CGFloat]
        let gains: (CGFloat, CGFloat, CGFloat)
        switch mood {
        case .automatic:
            return source
        case .clear:
            base = source
            if process == .original {
                saturation = 0.80
                levels = [0.045, 0.318, 0.586, 0.805, 0.989]
                gains = (0.947, 1.022, 1.062)
            } else {
                saturation = 0.865
                levels = [0.014, 0.288, 0.553, 0.801, 0.993]
                gains = (0.964, 1.014, 1.044)
            }
        case .analog:
            base = glow ? halation(source, scale: scale) : source
            saturation = 0.91
            levels = [0.072, 0.223, 0.511, 0.816, 0.948]
            gains = (1.105, 1.003, 0.851)
        case .night:
            base = glow ? halation(source, scale: scale) : source
            if process == .original {
                saturation = 0.71
                levels = [0.015, 0.155, 0.406, 0.711, 0.952]
                gains = (0.816, 0.974, 1.155)
            } else {
                saturation = 0.85
                levels = [0.015, 0.185, 0.440, 0.738, 0.976]
                gains = (0.847, 0.967, 1.136)
            }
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
        let toned = base.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: saturation])
            .applyingFilter("CIToneCurve", parameters: points)
        if mood == .night && process == .refined {
            // Work in linear RGB. At low light the linear term keeps shadows
            // cool. The quadratic term returns bright channels toward neutral.
            return toned.applyingFilter("CIColorPolynomial", parameters: [
                "inputRedCoefficients": CIVector(x: 0, y: gains.0, z: 0.172, w: 0),
                "inputGreenCoefficients": CIVector(x: 0, y: gains.1, z: 0.023, w: 0),
                "inputBlueCoefficients": CIVector(x: 0, y: gains.2, z: -0.147, w: 0)
            ])
        }
        return toned.applyingFilter("CIColorMatrix", parameters: [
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

/// One density plate, larger than the longest output edge. Prepare the plate
/// only for a grain-bearing stock. The GPU sees no photo or user-supplied code.
/// The same integer arithmetic on the CPU keeps the fallback reproducible.
enum Emulsion {
    static let side = 2048

    static func image(device: (any MTLDevice)?) -> CIImage {
        let data = device.flatMap(metal) ?? software()
        return CIImage(bitmapData: data, bytesPerRow: side, size: CGSize(width: side, height: side),
                       format: .L8, colorSpace: nil).applyingFilter("CIAffineTile")
    }

    static func metal(_ device: any MTLDevice) -> Data? {
        let source = """
        #include <metal_stdlib>
        using namespace metal;

        // A triangular density sample plus a small part of its four neighbours.
        // Wrap at the plate edge. Uniform patches should have no tile boundary.
        inline uint grains(uint x, uint y) {
            uint n = ((x & 2047u) | ((y & 2047u) << 11u)) + 0x1f31a209u;
            n ^= n >> 16u;
            n *= 0x7feb352du;
            n ^= n >> 15u;
            n *= 0x846ca68bu;
            n ^= n >> 16u;
            return (n & 255u) + ((n >> 8u) & 255u);
        }

        kernel void developGrain(device uchar *plate [[buffer(0)]],
                                 uint2 p [[thread_position_in_grid]]) {
            uint x = p.x, y = p.y;
            uint fine = grains(x, y) * 12u;
            uint soft = grains(x - 1u, y) + grains(x + 1u, y)
                      + grains(x, y - 1u) + grains(x, y + 1u);
            plate[y * 2048u + x] = uchar((fine + soft + 16u) >> 5u);
        }
        """
        guard let library = try? device.makeLibrary(source: source, options: nil),
              let function = library.makeFunction(name: "developGrain"),
              let pipeline = try? device.makeComputePipelineState(function: function),
              let buffer = device.makeBuffer(length: side * side, options: .storageModeShared),
              let queue = device.makeCommandQueue(), let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { return nil }
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.dispatchThreadgroups(MTLSize(width: side / 16, height: side / 16, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        guard command.status == .completed else { return nil }
        return Data(bytes: buffer.contents(), count: buffer.length)
    }

    static func software() -> Data {
        let mask = side - 1
        var grains = [UInt16](repeating: 0, count: side * side)
        for index in grains.indices {
            var n = UInt32(index) &+ 0x1f31a209
            n = (n ^ (n >> 16)) &* 0x7feb352d
            n = (n ^ (n >> 15)) &* 0x846ca68b
            n ^= n >> 16
            grains[index] = UInt16((n & 255) + ((n >> 8) & 255))
        }
        var data = Data(count: side * side)
        data.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            for y in 0..<side {
                let above = ((y - 1) & mask) * side
                let below = ((y + 1) & mask) * side
                let row = y * side
                for x in 0..<side {
                    let fine = grains[row + x] * 12
                    let a = grains[row + ((x - 1) & mask)] + grains[row + ((x + 1) & mask)]
                    let b = grains[above + x] + grains[below + x]
                    bytes[row + x] = UInt8((fine + a + b + 16) >> 5)
                }
            }
        }
        return data
    }
}
