import CoreImage
import Foundation
import MediaEngine

/// Red-fastest, linear-light cubes. A FilmLab retains at most one full contact
/// sheet's worth of tables across frames, never image samples or file URLs.
struct TileCorrection {
    private static let side = 33
    private var tables: [(grade: TileGrade, data: Data)] = []

    mutating func apply(_ grade: TileGrade, to image: CIImage) -> CIImage {
        // Preserve the old graph exactly for drafts predating local matching.
        guard grade != .identity else { return image }
        let data: Data
        if let index = tables.firstIndex(where: { $0.grade == grade }) {
            data = tables.remove(at: index).data
        } else {
            if tables.count == PrintLayout.contact.slots.upperBound { tables.removeFirst() }
            data = Self.cube(grade)
        }
        tables.append((grade, data))
        return image.applyingFilter("CIColorCube", parameters: [
            "inputCubeDimension": Self.side, "inputCubeData": data, "inputExtrapolate": true
        ])
    }

    private static func cube(_ grade: TileGrade) -> Data {
        let mid = Float(exp2(grade.exposureEV) - 1)
        let toe = Float(exp2(grade.shadowsEV) - 1)
        let shoulder = Float(exp2(grade.highlightsEV) - 1)
        let red = Float(exp2(grade.warmthEV + grade.tintEV / 2))
        let green = Float(exp2(-grade.tintEV / 2))
        let blue = Float(exp2(-grade.warmthEV + grade.tintEV / 2))
        // Keep the luminance of a neutral patch stable during adaptation.
        let white = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        let balance = SIMD3(red, green, blue) / white - 1
        let axis = (0..<side).map { Float($0) / Float(side - 1) }
        var voxels = [SIMD4<Float>]()
        voxels.reserveCapacity(side * side * side)
        for b in axis {
            for g in axis {
                for r in axis {
                    let y = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    let peak = max(r, g, b)
                    let low = max(0, 1 - 5 * y)
                    let high = min(1, max(0, (y - 0.36) / 0.48))
                    // Retain channel ratios for tone changes. Fade the lift
                    // before the shoulder and the whole correction at white.
                    let tone = mid + toe * low * low + (shoulder - max(0, mid)) * high
                    // Give warm skin and amber hues less chromatic shift,
                    // including people outside detected subject rectangles.
                    let warm = max(0, min(1, min(r - g, g - b) / (0.12 * peak + 0.005)))
                    let shift = balance * (1 - 0.8 * warm)
                    let gain = 1 + (tone + shift) * (1 - peak)
                    let rgb = SIMD3(r, g, b) * gain
                    voxels.append(SIMD4(rgb, 1))
                }
            }
        }
        return voxels.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}
