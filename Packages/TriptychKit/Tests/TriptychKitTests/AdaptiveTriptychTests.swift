import CoreGraphics
import Foundation
import MediaEngine
import Testing
@testable import FilmRenderer

struct AdaptiveTriptychTests {
    private let full = CGRect(x: 0, y: 0, width: 1, height: 1)
    private let photo = CGSize(width: 1_440, height: 1_920)
    private let phone = CGSize(width: 1_080, height: 1_920)
    private let wide = CGSize(width: 1_920, height: 1_080)

    private func checkSafety(
        _ base: [CGRect], _ adjusted: [CGRect], _ sizes: [CGSize], _ subjects: [CGRect?]
    ) throws {
        try #require(adjusted.count == 3)
        let canvas = PrintGeometry.canvas
        for i in adjusted.indices {
            let panel = adjusted[i]
            #expect(canvas.contains(panel))
            #expect(!adjusted.prefix(i).contains { $0.intersects(panel) })
            for edge in [panel.minX, panel.maxX, panel.minY, panel.maxY] {
                #expect(edge.truncatingRemainder(dividingBy: 2) == 0)
            }

            let source = CGRect(origin: .zero, size: sizes[i])
            func placed(_ rect: CGRect) throws -> CGRect {
                let slot = CGRect(x: rect.minX, y: canvas.height - rect.maxY,
                                  width: rect.width, height: rect.height)
                let transform = try PrintGeometry.placement(source: source, slot: slot, protectedArea: subjects[i])
                #expect(transform.a == transform.d)
                return source.applying(transform)
            }
            let oldImage = try placed(base[i])
            let newImage = try placed(panel)
            let oldArea = base[i].width * base[i].height
            let newArea = panel.width * panel.height
            let oldMatte = oldArea - min(oldImage.width, base[i].width) * min(oldImage.height, base[i].height)
            let newMatte = newArea - min(newImage.width, panel.width) * min(newImage.height, panel.height)
            #expect(newMatte <= oldMatte + 0.001)
            #expect(newMatte / newArea <= oldMatte / oldArea + 0.000001)

            let before = try PrintGeometry.visibleSource(in: sizes[i], panel: base[i],
                                                         protectedArea: subjects[i], focalArea: nil)
            let after = try PrintGeometry.visibleSource(in: sizes[i], panel: panel,
                                                        protectedArea: subjects[i], focalArea: nil)
            #expect(after.width * after.height + 0.000001 >= 0.90 * before.width * before.height)
            if let group = subjects[i] {
                #expect(after.insetBy(dx: -0.000001, dy: -0.000001).contains(group))
                #expect(newImage.width + 0.001 >= oldImage.width)
            }
        }
    }

    @Test func protectedPhotoCanOccupyEitherColumnOfEitherRow() throws {
        let positions: [(Set<Int>, Int)] = [([0], 0), ([1], 1), ([1, 2], 1), ([2], 2)]
        for (tall, index) in positions {
            let base = PrintGeometry.frames(.triptych, count: 3, tall: tall)
            let first = base[0].width < base[2].width ? 0 : 1
            let single = first == 0 ? 2 : 0
            var sizes = [phone, phone, phone]
            sizes[single] = wide
            sizes[index] = photo
            var subjects: [CGRect?] = [nil, nil, nil]
            subjects[index] = full
            let result = PrintGeometry.adaptedTriptych(base, sizes: sizes, protection: subjects)
            try checkSafety(base, result, sizes, subjects)
            #expect(result == PrintGeometry.adaptedTriptych(base, sizes: sizes, protection: subjects))
            #expect(result[first].maxX + 4 == result[first + 1].minX)
            #expect(result[first].minY == result[first + 1].minY)
            #expect(result[first].height == result[first + 1].height)
            #expect(result[0].maxY + 4 == result[2].minY)
            #expect(result[single].width == 1080)
            #expect(result[single].width > result[single].height)
            #expect(result[index].width > base[index].width)
            #expect(abs(result[index].height * 0.75 - result[index].width) < 1)
        }
    }

    @Test func protectedNeighborsCannotPayForAnotherPortrait() throws {
        let base = PrintGeometry.frames(.triptych, count: 3, tall: [0, 1])
        let locked = PrintGeometry.adaptedTriptych(base, sizes: [photo, phone, wide],
                                                   protection: [full, full, nil])
        #expect(locked == base)
        let subjects: [CGRect?] = [full, CGRect(x: 0, y: 0.08, width: 1, height: 0.87), nil]
        let sizes = [photo, photo, wide]
        let result = PrintGeometry.adaptedTriptych(base, sizes: sizes, protection: subjects)
        try checkSafety(base, result, sizes, subjects)
        #expect(result[0].height < base[0].height)
        #expect(result[0].width == result[1].width)
    }

    @Test func noReflowForStripsAlreadyFilledOrUnprotectedImages() {
        let strips = PrintGeometry.frames(.triptych, count: 3)
        let paired = PrintGeometry.frames(.triptych, count: 3, tall: [0])
        #expect(PrintGeometry.adaptedTriptych(strips, sizes: [photo, phone, wide],
                                             protection: [full, nil, nil]) == strips)
        #expect(PrintGeometry.adaptedTriptych(paired, sizes: [phone, phone, wide],
                                             protection: [full, nil, nil]) == paired)
        #expect(PrintGeometry.adaptedTriptych(paired, sizes: [photo, phone, wide],
                                             protection: [nil, nil, nil]) == paired)
        let narrow = CGRect(x: 0.25, y: 0.05, width: 0.5, height: 0.9)
        #expect(PrintGeometry.adaptedTriptych(paired, sizes: [photo, phone, wide],
                                             protection: [narrow, nil, nil]) == paired)
    }

    @Test func compositionCarriesTheSamePanelsIntoPreviewAndExport() throws {
        let exposures = try (0..<3).map { i in
            let pair = try LivePair(still: URL(fileURLWithPath: "/\(i).jpg"),
                                    movie: URL(fileURLWithPath: "/\(i).mov"), identifier: "sample-\(i)")
            return Exposure(pair: pair, peak: 1, protectedArea: i == 1 ? full : nil, prefersPortrait: i == 1)
        }
        let sizes = [phone, photo, wide]
        let fixed = PrintComposition(layout: .triptych, exposures: exposures)
        #expect(fixed.adjustedPanels == nil)
        let plan = PrintComposition(layout: .triptych, exposures: exposures, sizes: sizes)
        #expect(plan.frames != fixed.frames)
        #expect(plan.adjustedPanels == plan.frames)
        try checkSafety(fixed.frames, plan.frames, sizes, [nil, full, nil])
        let poster = PrintComposition(layout: .hero, exposures: exposures, sizes: sizes)
        #expect(poster.adjustedPanels == nil)
    }

    @Test func invalidInputsReturnTheOriginalPanels() {
        let base = PrintGeometry.frames(.triptych, count: 3, tall: [0])
        let valid = [photo, phone, wide]
        let boxes: [CGRect?] = [full, nil, nil]
        let short = Array(base.prefix(2))
        #expect(PrintGeometry.adaptedTriptych(short, sizes: valid, protection: boxes) == short)
        #expect(PrintGeometry.adaptedTriptych(base, sizes: valid, protection: [full]) == base)
        #expect(PrintGeometry.adaptedTriptych(base, sizes: [photo], protection: boxes) == base)
        let badSizes: [CGSize] = [.zero, CGSize(width: CGFloat.nan, height: 1),
                                  CGSize(width: 1, height: CGFloat.infinity), CGSize(width: -1, height: 1)]
        for size in badSizes {
            #expect(PrintGeometry.adaptedTriptych(base, sizes: [photo, size, wide], protection: boxes) == base)
        }
        let badAreas: [CGRect] = [.null, .infinite, .zero, CGRect(x: 0.6, y: 0, width: 0.5, height: 1)]
        for area in badAreas {
            #expect(PrintGeometry.adaptedTriptych(base, sizes: valid, protection: [full, area, nil]) == base)
        }
    }
}
