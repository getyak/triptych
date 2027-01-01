import CoreGraphics
import MediaEngine

/// A proof, its touch map and its exported video use one immutable framing decision.
public struct PrintComposition: Sendable {
    let layout: PrintLayout
    public let exposures: [Exposure]
    let process: FilmProcess
    public let frames: [CGRect]
    public let adjustedPanels: [CGRect]?

    public init(layout: PrintLayout, exposures: [Exposure], sizes: [CGSize] = [],
                process: FilmProcess = .refined, keeping layoutGuide: PrintComposition? = nil,
                optimize: Bool = false) {
        self.process = process
        self.layout = layout
        self.exposures = exposures
        let tall = Set(exposures.indices.filter { exposures[$0].prefersPortrait })
        let base = PrintGeometry.frames(layout, count: exposures.count, tall: tall)
        if let layoutGuide, layoutGuide.layout == layout, layoutGuide.frames.count == base.count {
            frames = layoutGuide.frames
        } else if optimize, sizes.count == base.count, !base.isEmpty {
            frames = PrintGeometry.bestFrames(layout, base: base, sizes: sizes, exposures: exposures)
        } else {
            frames = layout == .triptych
                ? PrintGeometry.adaptedTriptych(base, sizes: sizes, protection: exposures.map(\.protectedArea))
                : base
        }
        adjustedPanels = frames == base ? nil : frames
    }
}

extension PrintGeometry {
    /// Score the actual visible portions, including portrait scenery without faces.
    /// Keep the default in a close call and never trade safety for a larger fill.
    fileprivate static func bestFrames(_ layout: PrintLayout, base: [CGRect], sizes: [CGSize],
                                       exposures: [Exposure]) -> [CGRect] {
        guard layout == .triptych || layout == .hero else { return base }
        let choices: [Set<Int>] = layout == .triptych ? [[], [0], [2]] : [[], [0], [1], [2], [1, 2]]
        var proposals = [base] + choices.map { frames(layout, count: exposures.count, tall: $0) }
        // A protected landscape can leave most of the tall lead empty. Keep
        // the lead visibly larger while giving wide supporting shots full width.
        if layout == .hero, sizes.allSatisfy({ $0.width > $0.height }) {
            // Try the shallowest lead first to retain movement headroom on close scores.
            for lead in [CGFloat(744), 800, 872] {
                let support = (canvas.height - lead - 8) / 2
                proposals.append([
                    CGRect(x: 0, y: 0, width: canvas.width, height: lead),
                    CGRect(x: 0, y: lead + 4, width: canvas.width, height: support),
                    CGRect(x: 0, y: canvas.height - support, width: canvas.width, height: support)
                ])
            }
        }
        var winner = base
        var least = CGFloat.infinity
        for candidate in proposals {
            let panels = layout == .triptych
                ? adaptedTriptych(candidate, sizes: sizes, protection: exposures.map(\.protectedArea))
                : candidate
            var loss: CGFloat = 0
            for (i, panel) in panels.enumerated() {
                let source = exposures[i]
                guard let g = try? CropGeometry(source: sizes[i], panel: panel, people: source.protectedArea,
                                                focus: source.focalArea, compose: true) else { return base }
                let pose = g.resolve(nil)
                let matte = 1 - min(1, pose.image.width / panel.width) * min(1, pose.image.height / panel.height)
                let cut = 1 - pose.visible.width * pose.visible.height
                var focusLoss: CGFloat = 0
                if let focus = source.focalArea, !focus.isEmpty {
                    let kept = focus.intersection(pose.visible)
                    focusLoss = kept.isNull ? 1 : 1 - kept.width * kept.height / (focus.width * focus.height)
                }
                loss += 3 * matte + cut + 0.8 * focusLoss
            }
            if loss + 0.08 < least {
                least = loss
                winner = panels
            }
        }
        return winner
    }

    /// Refine an existing paired triptych row using upright movie dimensions
    /// in visual order. Resolve once for the preview, hit targets and print.
    static func adaptedTriptych(_ base: [CGRect], sizes: [CGSize], protection: [CGRect?]) -> [CGRect] {
        guard base.count == 3, sizes.count == 3, protection.count == 3 else { return base }
        let left: Int
        if base == frames(.triptych, count: 3, tall: [0]) {
            left = 0
        } else if base == frames(.triptych, count: 3, tall: [2]) {
            left = 1
        } else {
            return base
        }
        let right = left + 1
        let single = left == 0 ? 2 : 0
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        for size in sizes {
            guard size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite,
                  (size.width / size.height).isFinite else { return base }
        }
        for case let area? in protection {
            guard area.size.width > 0, area.size.height > 0, unit.contains(area) else { return base }
        }
        let original = base.indices.compactMap {
            TriptychFit(panel: base[$0], size: sizes[$0], group: protection[$0])
        }
        guard original.count == 3 else { return base }
        let needsRoom = [left, right].filter {
            protection[$0] != nil && original[$0].verticalMatte > 1
        }
        guard !needsRoom.isEmpty else { return base }

        let seam: CGFloat = 4
        let span = canvas.width - seam
        let half = span / 2
        let minWidth = canvas.width * 0.4
        let ceiling = Int(base[left].height)
        // Keep the other row horizontal. Up to 15 heights and 5 widths on
        // the 1080 x 1920 print. Equal columns win equal scores at each height.
        let floorHeight = Int(canvas.height - canvas.width + seam * 2)
        var heights = Array(stride(from: floorHeight, to: ceiling, by: 8))
        heights.append(ceiling)
        var best = base
        var leastMatte = original.reduce(CGFloat.zero) { $0 + $1.matte }

        func cost(_ panels: [CGRect]) -> CGFloat? {
            var total: CGFloat = 0
            for i in panels.indices {
                let old = original[i]
                guard let fit = TriptychFit(panel: panels[i], size: sizes[i], group: protection[i]),
                      fit.matte <= old.matte + 0.0001,
                      fit.matteFraction <= old.matteFraction + 1e-9,
                      fit.visibleFraction + 1e-9 >= old.visibleFraction * 0.90,
                      protection[i] == nil || fit.imageWidth + 0.0001 >= old.imageWidth else {
                    return nil
                }
                total += fit.matte
            }
            return total
        }

        for height in heights {
            let h = CGFloat(height)
            let otherHeight = canvas.height - seam - h
            let y = left == 0 ? 0 : otherHeight + seam
            let otherY = left == 0 ? h + seam : 0
            var widths = [half]
            for i in needsRoom {
                let desired = h * (sizes[i].width / sizes[i].height)
                let split = min(span - minWidth, max(minWidth, i == left ? desired : span - desired))
                for candidate in [split, (half + split) / 2] {
                    let even = (candidate / 2).rounded() * 2
                    if !widths.contains(even) { widths.append(even) }
                }
            }
            for width in widths {
                var panels = base
                panels[left] = CGRect(x: 0, y: y, width: width, height: h)
                panels[right] = CGRect(x: width + seam, y: y, width: span - width, height: h)
                panels[single] = CGRect(x: 0, y: otherY, width: canvas.width, height: otherHeight)
                guard let matte = cost(panels), matte + 1 < leastMatte else { continue }
                best = panels
                leastMatte = matte
                if matte < 1 { return best }
            }
        }
        return best
    }

    private struct TriptychFit {
        let matte: CGFloat
        let matteFraction: CGFloat
        let visibleFraction: CGFloat
        let verticalMatte: CGFloat
        let imageWidth: CGFloat

        init?(panel: CGRect, size: CGSize, group: CGRect?) {
            // Match FilmLab's bottom-left coordinates. Focus can translate an
            // unprotected fill, but cannot change its zoom or visible area.
            let slot = CGRect(x: panel.minX, y: PrintGeometry.canvas.height - panel.maxY,
                              width: panel.width, height: panel.height)
            let source = CGRect(origin: .zero, size: size)
            guard let map = try? PrintGeometry.placement(source: source, slot: slot, protectedArea: group),
                  map.a.isFinite, map.a > 0 else { return nil }
            let image = source.applying(map)
            let visible = image.intersection(slot)
            let imageArea = image.width * image.height
            guard imageArea.isFinite, imageArea > 0, !visible.isEmpty else { return nil }
            if let group {
                let people = CGRect(x: group.minX * size.width, y: (1 - group.maxY) * size.height,
                                    width: group.width * size.width, height: group.height * size.height)
                guard slot.insetBy(dx: -0.00001, dy: -0.00001).contains(people.applying(map)) else { return nil }
            }
            let covered = visible.width * visible.height
            let panelArea = slot.width * slot.height
            matte = max(0, panelArea - covered)
            matteFraction = matte / panelArea
            visibleFraction = covered / imageArea
            verticalMatte = slot.height - visible.height
            imageWidth = image.width
        }
    }
}
