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

    public init(pair: LivePair, peak: Double, protectedArea: CGRect?) {
        self.pair = pair
        self.peak = peak
        self.protectedArea = protectedArea
    }
}

public enum PrintGeometry {
    static let canvas = CGRect(x: 0, y: 0, width: 1080, height: 1920)

    /// Top-left coordinates in output pixels, ordered the same as the exposures.
    public static func frames(_ layout: PrintLayout, count: Int) -> [CGRect] {
        guard layout.slots.contains(count) else { return [] }
        let strips = [
            CGRect(x: 0, y: 0, width: 1080, height: 638),
            CGRect(x: 0, y: 642, width: 1080, height: 636),
            CGRect(x: 0, y: 1282, width: 1080, height: 638)
        ]
        switch layout {
        case .triptych: return strips
        case .hero:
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
                    cells.append(CGRect(x: 0, y: row.minY, width: 538, height: row.height))
                    cells.append(CGRect(x: 542, y: row.minY, width: 538, height: row.height))
                }
            }
            return cells.map { $0.insetBy(dx: 8, dy: 8) }
        }
    }

    /// Core Image source and slot have bottom-left origins. A single transform
    /// must work across the whole shot. Fall back to fit for wide groups.
    static func placement(source: CGRect, slot: CGRect, protectedArea: CGRect?) throws -> CGAffineTransform {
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
            let minX = max(slot.maxX - source.maxX * scale, slot.minX + margin - box.minX * scale)
            let maxX = min(slot.minX - source.minX * scale, slot.maxX - margin - box.maxX * scale)
            let minY = max(slot.maxY - source.maxY * scale, slot.minY + margin - box.minY * scale)
            let maxY = min(slot.minY - source.minY * scale, slot.maxY - margin - box.maxY * scale)
            if minX <= maxX && minY <= maxY {
                dx = min(max(dx, minX), maxX)
                dy = min(max(dy, minY), maxY)
            } else {
                scale = min(sx, sy)
                dx = slot.midX - source.midX * scale
                dy = slot.midY - source.midY * scale
            }
        }
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: dx, ty: dy)
    }
}

/// Choose a shared output frame so that each peak is sampled exactly at the
/// marker. Intersect the feasible intervals before shortening the print.
struct FrameWindow {
    static let ticks = Timeline.timeScale / 30
    let count: Int
    let cover: Int
    let starts: [Int]

    init(lengths: [Int], peaks: [Int]) throws {
        guard !peaks.isEmpty, peaks.count == lengths.count,
              zip(lengths, peaks).allSatisfy({ $0 > 0 && (0..<$0).contains($1) }) else {
            throw FilmError.unsupportedTiming
        }
        let before = (peaks.min() ?? 0) / Self.ticks
        let after = (zip(lengths, peaks).map(-).min() ?? 0) / Self.ticks
        let count = min(72, before + after)
        guard count >= 54, after > 0 else { throw FilmError.unsupportedTiming }
        let cover = min(before, max(count / 2, count - after))
        self.count = count
        self.cover = cover
        starts = peaks.map { $0 - cover * Self.ticks }
    }
}
