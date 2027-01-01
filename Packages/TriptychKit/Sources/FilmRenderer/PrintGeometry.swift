import CoreGraphics
import Foundation
import MediaEngine

public enum FilmError: Error, Equatable {
    case invalidPlan, unsupportedTiming, missingAudio, invalidFrame
    case encodingFailed, invalidPair, coolingDown, timedOut
}

/// Coordinates refer to the upright video, with a top-left origin.
public struct Exposure: Sendable {
    public let pair: LivePair
    /// Seconds relative to the start of the effective video range.
    public let peak: Double
    /// Union of all protected subjects in the clip, normalized to 0 ... 1.
    public let protectedArea: CGRect?

    public let prefersPortrait: Bool
    public let focalArea: CGRect?
    public let grade: TileGrade
    public let crop: TileCrop?
    public let geometry: CropGeometry?

    public init(pair: LivePair, peak: Double, protectedArea: CGRect?, prefersPortrait: Bool = false,
                focalArea: CGRect? = nil, grade: TileGrade = .identity,
                crop: TileCrop? = nil, geometry: CropGeometry? = nil) {
        self.grade = grade
        self.crop = crop
        self.geometry = geometry
        self.focalArea = focalArea
        self.prefersPortrait = prefersPortrait
        self.pair = pair
        self.peak = peak
        self.protectedArea = protectedArea
    }
}

public enum PrintGeometry {
    static let canvas = CGRect(x: 0, y: 0, width: 1080, height: 1920)

    /// Top-left coordinates in output pixels, ordered the same as the exposures.
    public static func frames(_ layout: PrintLayout, count: Int, tall: Set<Int> = []) -> [CGRect] {
        guard layout.slots.contains(count) else { return [] }
        let strips = [
            CGRect(x: 0, y: 0, width: 1080, height: 638),
            CGRect(x: 0, y: 642, width: 1080, height: 636),
            CGRect(x: 0, y: 1282, width: 1080, height: 638)
        ]
        switch layout {
        case .triptych:
            // Preserve the story order. A full-height subject in a narrow strip
            // otherwise occupies only a third of the canvas width.
            // Consecutive closing portraits belong on the lower row together.
            if tall.contains(0) || (tall.contains(1) && !tall.contains(2)) {
                return [
                    CGRect(x: 0, y: 0, width: 538, height: 956),
                    CGRect(x: 542, y: 0, width: 538, height: 956),
                    CGRect(x: 0, y: 960, width: 1080, height: 960)
                ]
            } else if tall.contains(2) {
                return [
                    CGRect(x: 0, y: 0, width: 1080, height: 960),
                    CGRect(x: 0, y: 964, width: 538, height: 956),
                    CGRect(x: 542, y: 964, width: 538, height: 956)
                ]
            }
            return strips
        case .hero:
            if tall.contains(0) {
                return [
                    CGRect(x: 0, y: 0, width: 1080, height: 1436),
                    CGRect(x: 0, y: 1440, width: 538, height: 480),
                    CGRect(x: 542, y: 1440, width: 538, height: 480)
                ]
            }
            if tall.contains(1) || tall.contains(2) {
                // A full-height opening opposite two smaller beats. The right
                // column grows when both subjects require an upright frame.
                let both = tall.contains(1) && tall.contains(2)
                let width: CGFloat = both ? 538 : 448
                let top: CGFloat = both ? 958 : (tall.contains(1) ? 796 : 1120)
                return [
                    CGRect(x: 0, y: 0, width: 1076 - width, height: 1920),
                    CGRect(x: 1080 - width, y: 0, width: width, height: top),
                    CGRect(x: 1080 - width, y: top + 4, width: width, height: 1916 - top)
                ]
            }
            return [
                CGRect(x: 0, y: 0, width: 1080, height: 1150),
                CGRect(x: 0, y: 1154, width: 538, height: 766),
                CGRect(x: 542, y: 1154, width: 538, height: 766)
            ]
        case .best: return [canvas]
        case .contact:
            let rows = count == 4 ? [
                CGRect(x: 0, y: 0, width: 1080, height: 958),
                CGRect(x: 0, y: 962, width: 1080, height: 958)
            ] : strips
            var cells: [CGRect] = []
            for row in rows {
                if count == 3 || count - cells.count == 1 {
                    cells.append(row)
                } else {
                    let left = tall.contains(cells.count)
                    let right = tall.contains(cells.count + 1)
                    // Account for 4px paper on each side before snapping the
                    // protected column to even pixels in the video plane.
                    let narrow = ((row.height - 8) * 9 / 32).rounded() * 2 + 8
                    let split = left == right ? 538 : (left ? narrow : 1076 - narrow)
                    cells.append(CGRect(x: 0, y: row.minY, width: split, height: row.height))
                    cells.append(CGRect(x: split + 4, y: row.minY, width: 1076 - split, height: row.height))
                }
            }
            return cells.map { $0.insetBy(dx: 4, dy: 4) }
        }
    }

    /// Normalized top-left crop of the upright source actually printed inside
    /// a panel from frames(). Matte surrounding protected subjects is excluded.
    public static func visibleSource(in source: CGSize, panel: CGRect, protectedArea: CGRect?,
                                     focalArea: CGRect?, crop: TileCrop? = nil) throws -> CGRect {
        if let crop {
            return try CropGeometry(source: source, panel: panel, people: protectedArea,
                                    focus: focalArea).resolve(crop).visible
        }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard source.width.isFinite, source.height.isFinite, source.width > 0, source.height > 0,
              panel.size.width > 0, panel.size.height > 0, canvas.contains(panel) else {
            throw FilmError.invalidFrame
        }
        for case let area? in [protectedArea, focalArea] {
            guard area.size.width > 0, area.size.height > 0, unit.contains(area) else {
                throw FilmError.invalidFrame
            }
        }

        // Match FilmLab.image's bottom-left slot, placement and intersection.
        let slot = CGRect(x: panel.minX, y: canvas.height - panel.maxY,
                          width: panel.width, height: panel.height)
        let extent = CGRect(origin: .zero, size: source)
        let mapping = try placement(source: extent, slot: slot, protectedArea: protectedArea,
                                    focalArea: focalArea)
        let image = extent.applying(mapping)
        guard image.width.isFinite, image.height.isFinite, image.intersects(slot) else {
            throw FilmError.invalidFrame
        }
        let bounds = image.intersection(slot)
        // Placement is a uniform zoom and translation, so distances relative
        // to the placed image are the corresponding source fractions.
        let crop = CGRect(x: (bounds.minX - image.minX) / image.width,
                          y: (image.maxY - bounds.maxY) / image.height,
                          width: bounds.width / image.width, height: bounds.height / image.height)
        return crop.intersection(unit)
    }

    /// Core Image source and slot have bottom-left origins. A single transform
    /// must work across the whole shot. Fall back to fit for wide groups.
    static func placement(source: CGRect, slot: CGRect, protectedArea: CGRect?,
                          focalArea: CGRect? = nil) throws -> CGAffineTransform {
        guard !source.isEmpty, !source.isInfinite, !slot.isEmpty else { throw FilmError.invalidFrame }
        let sx = slot.width / source.width, sy = slot.height / source.height
        var scale = max(sx, sy)
        var dx = slot.midX - source.midX * scale
        var dy = slot.midY - source.midY * scale
        if let area = protectedArea {
            guard !area.isEmpty, CGRect(x: 0, y: 0, width: 1, height: 1).contains(area) else {
                throw FilmError.invalidFrame
            }
            let box = CGRect(x: source.minX + area.minX * source.width,
                             y: source.minY + (1 - area.maxY) * source.height,
                             width: area.width * source.width, height: area.height * source.height)
            let margin = min(slot.width, slot.height) * 0.04
            let fit = min(sx, sy)
            // There is a continuum between fit and fill. Use the largest zoom
            // that leaves the whole protected union in frame. Very wide groups
            // already touching both edges keep their original framing.
            let safeX = area.width >= 0.9 ? sx : (slot.width - margin * 2) / box.width
            let safeY = area.height >= 0.9 ? sy : (slot.height - margin * 2) / box.height
            scale = max(fit, min(scale, safeX, safeY))
            func offset(_ origin: CGFloat, _ length: CGFloat, _ near: CGFloat, _ far: CGFloat,
                        _ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
                let size = length * scale
                let center = (lower + upper - size) / 2 - origin * scale
                guard size > upper - lower else { return center }
                // At a source edge the available headroom can be less than 4%.
                let start = lower + min(margin, (near - origin) * scale) - near * scale
                let end = upper - min(margin, (origin + length - far) * scale) - far * scale
                let lo = max(upper - (origin + length) * scale, start)
                let hi = min(lower - origin * scale, end)
                return min(max(center, lo), hi)
            }
            dx = offset(source.minX, source.width, box.minX, box.maxX, slot.minX, slot.maxX)
            dy = offset(source.minY, source.height, box.minY, box.maxY, slot.minY, slot.maxY)
        } else if let area = focalArea, !area.isEmpty, CGRect(x: 0, y: 0, width: 1, height: 1).contains(area) {
            // Keep the attention region visible with breathing room if possible.
            // When it is too large, favour its midpoint without leaving a matte.
            func align(_ origin: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat,
                       _ start: CGFloat, _ end: CGFloat) -> CGFloat {
                let scaled = length * scale
                let left = (origin + low * length) * scale
                let right = (origin + high * length) * scale
                let margin = (end - start) * 0.04
                let minimum = start + margin - left, maximum = end - margin - right
                let center = (start + end - scaled) / 2 - origin * scale
                let candidate = minimum <= maximum ? min(max(center, minimum), maximum)
                    : (start + end - left - right) / 2
                return min(start - origin * scale, max(end - scaled - origin * scale, candidate))
            }
            dx = align(source.minX, source.width, area.minX, area.maxX, slot.minX, slot.maxX)
            dy = align(source.minY, source.height, 1 - area.maxY, 1 - area.minY, slot.minY, slot.maxY)
        }
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: dx, ty: dy)
    }
}

/// Choose a shared output frame so that each peak is sampled exactly at the
/// marker. Intersect the feasible intervals before shortening the print.
struct FrameWindow {
    static let ticks = MovieWindow.ticks
    let count: Int
    let cover: Int
    let starts: [Int]

    init(lengths: [Int], peaks: [Int]) throws {
        guard let window = MovieWindow(lengths: lengths, peaks: peaks) else { throw FilmError.unsupportedTiming }
        count = window.count
        cover = window.cover
        starts = window.starts
    }
}
