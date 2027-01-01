import CoreGraphics
import MediaEngine

/// All gesture math is in output pixels, independent of the proxy's resolution.
/// The same solution drives the loupe, the still and each moving frame.
public struct CropGeometry: Sendable {
    public struct Placement: Sendable {
        /// Full upright image in panel-local, top-left coordinates, before clipping.
        public let image: CGRect
        public let visible: CGRect
        public let zoom: Double
    }

    private let people: CGRect?
    private let base: CGRect
    private let margin: CGFloat
    public let maximumZoom: CGFloat
    public let panel: CGRect
    public let suggestion: TileCrop?

    public init(source: CGSize, panel: CGRect, people: CGRect?, focus: CGRect?, compose: Bool = false) throws {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard source.width.isFinite, source.height.isFinite, source.width > 0, source.height > 0,
              panel.size.width > 0, panel.size.height > 0, PrintGeometry.canvas.contains(panel) else {
            throw FilmError.invalidFrame
        }
        for case let area? in [people, focus] {
            guard area.width > 0, area.height > 0, unit.contains(area) else { throw FilmError.invalidFrame }
        }
        let slot = CGRect(origin: .zero, size: panel.size)
        let extent = CGRect(origin: .zero, size: source)
        let transform = try PrintGeometry.placement(source: extent, slot: slot, protectedArea: people, focalArea: focus)
        let upright = extent.applying(transform)
        let automatic = CGRect(x: upright.minX, y: slot.height - upright.maxY,
                               width: upright.width, height: upright.height)
        self.panel = panel
        self.base = automatic
        self.people = people
        let gap = min(panel.width, panel.height) * 0.04
        margin = gap
        // A thumbnail must not cap export zoom. Use the actual oriented movie size.
        var cap = min(1.6, 1.25 / transform.a)
        if let people {
            cap = min(cap, (slot.width - 2 * gap) / (people.width * automatic.width),
                      (slot.height - 2 * gap) / (people.height * automatic.height))
        }
        maximumZoom = max(1, cap)
        if compose, let subject = people ?? focus {
            suggestion = Self.compose(subject, image: automatic, slot: slot, portrait: people != nil)
        } else { suggestion = nil }
    }

    /// Compare center and third-line placements. Keep the original balance
    /// when scores are close. In particular, don't move a centered group.
    private static func compose(_ subject: CGRect, image: CGRect, slot: CGRect, portrait: Bool) -> TileCrop? {
        func center(_ p: CGFloat, _ span: CGFloat, _ width: CGFloat, _ length: CGFloat,
                    _ origin: CGFloat, _ vertical: Bool) -> CGFloat {
            guard length > width else { return 0.5 }
            let start = (width / 2 - origin) / length
            let fraction = width / length
            let weight = span / fraction
            guard weight < 0.84 else { return start }
            let candidates = [start, p, p - fraction / 6, p + fraction / 6]
            func cost(_ c: CGFloat) -> CGFloat {
                let location = 0.5 + (p - c) / fraction
                let edge = min(location, 1 - location) - weight / 2
                let goal: CGFloat = vertical && portrait ? 0.44 : 0.5
                let balance = min(abs(location - goal), abs(location - 1/3) + 0.035,
                                  abs(location - 2/3) + 0.035)
                return max(0, 0.09 - edge) * 4 + balance + abs(c - start) * 0.48
            }
            let options = candidates.map { min(1 - fraction / 2, max(fraction / 2, $0)) }
            return options.min { cost($0) < cost($1) } ?? start
        }
        let x = center(subject.midX, subject.width, slot.width, image.width, image.minX, false)
        let y = center(subject.midY, subject.height, slot.height, image.height, image.minY, true)
        return TileCrop(x: x, y: y, zoom: 1)
    }

    public func resolve(_ manual: TileCrop?) -> Placement {
        let edit = manual ?? suggestion
        let zoom = min(maximumZoom, max(1, edit?.zoom ?? 1))
        let w = base.width * zoom, h = base.height * zoom
        func origin(_ center: Double, _ length: CGFloat, _ span: CGFloat, _ near: CGFloat?, _ far: CGFloat?) -> CGFloat {
            guard length > span else { return (span - length) / 2 }
            var low = span - length, high: CGFloat = 0
            if let near, let far {
                low = max(low, min(margin, near * length) - near * length)
                high = min(high, span - min(margin, (1 - far) * length) - far * length)
            }
            return min(high, max(low, span / 2 - center * length))
        }
        let image: CGRect
        if let edit {
            image = CGRect(x: origin(edit.x, w, panel.width, people?.minX, people?.maxX),
                           y: origin(edit.y, h, panel.height, people?.minY, people?.maxY), width: w, height: h)
        } else { image = base }
        let bounds = image.intersection(CGRect(origin: .zero, size: panel.size))
        let visible = CGRect(x: (bounds.minX - image.minX) / w, y: (bounds.minY - image.minY) / h,
                             width: bounds.width / w, height: bounds.height / h)
        return Placement(image: image, visible: visible, zoom: zoom)
    }

    public func adjust(_ current: TileCrop?, translation: CGSize, magnification: CGFloat,
                       anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> TileCrop? {
        guard translation.width.isFinite, translation.height.isFinite,
              magnification.isFinite, magnification > 0 else { return current }
        let prior = resolve(current)
        let zoom = min(maximumZoom, max(1, prior.zoom * magnification))
        let factor = zoom / prior.zoom
        func position(_ origin: CGFloat, _ span: CGFloat, _ length: CGFloat, _ delta: CGFloat, _ anchor: CGFloat) -> Double {
            let point = span * anchor
            let start = point + (origin - point) * factor + delta
            return min(1, max(0, (span / 2 - start) / (length * factor)))
        }
        let x = position(prior.image.minX, panel.width, prior.image.width, translation.width, anchor.x)
        let y = position(prior.image.minY, panel.height, prior.image.height, translation.height, anchor.y)
        let result = resolve(TileCrop(x: x, y: y, zoom: zoom))
        let automatic = resolve(nil)
        func distance(_ other: Placement) -> CGFloat {
            max(abs(result.image.minX - other.image.minX), abs(result.image.minY - other.image.minY),
                abs(result.image.width - other.image.width), abs(result.image.height - other.image.height))
        }
        if distance(prior) < 0.01 { return current }
        if distance(automatic) < 3 { return nil }
        return TileCrop(x: result.visible.midX, y: result.visible.midY, zoom: zoom)
    }

    func mapping(_ crop: TileCrop?, extent: CGRect, slot: CGRect) -> CGAffineTransform {
        let image = resolve(crop).image
        let scale = slot.width / panel.width
        let sx = scale * image.width / extent.width
        let sy = scale * image.height / extent.height
        return CGAffineTransform(a: sx, b: 0, c: 0, d: sy,
                                 tx: slot.minX + image.minX * scale - extent.minX * sx,
                                 ty: slot.maxY - image.maxY * scale - extent.minY * sy)
    }
}
