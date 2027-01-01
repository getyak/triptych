import Foundation
import Testing
import MediaEngine
@testable import FilmRenderer
@testable import AgentHarness

@Suite struct CropEditingTests {
    private let size = CGSize(width: 1920, height: 1080)
    private let panel = CGRect(x: 0, y: 0, width: 1080, height: 638)

    private func session() throws -> PrintSession {
        try PrintSession(order: [.triptych: [0,1,2], .hero: [1,0,2], .best: [1], .contact: [0,1,2,3]], count: 4)
    }

    @Test func localTasteHasBoundedHistoryAndDoesNotAlterEarlierEdits() throws {
        var recent = MoodPreference()
        let original = try session()
        #expect(recent.suggestion == .automatic)
        recent.record(.clear)
        #expect(recent.suggestion == .automatic)
        recent.record(.clear)
        recent.record(.night)
        recent.record(.night)
        #expect(recent.suggestion == .night)
        for _ in 0..<8 { recent.record(.analog) }
        let data = try JSONEncoder().encode(recent)
        #expect(!String(decoding: data, as: UTF8.self).contains("night"))
        let restored = try JSONDecoder().decode(MoodPreference.self, from: data)
        let new = try PrintSession(order: [.triptych: [0,1,2], .hero: [1,0,2], .best: [1], .contact: [0,1,2]],
                                   count: 3, initialMood: restored.suggestion)
        #expect(!new.canUndo)
        #expect(PrintLayout.allCases.allSatisfy { new.edit(for: $0)?.mood == .analog })
        #expect(original.current.mood == .automatic)
    }

    @Test func adjustmentsFollowTheirSourceAndUndoInOneStep() throws {
        var session = try session()
        let crop = try #require(TileCrop(x: 0.41, y: 0.57, zoom: 1.24))
        session.setCrop(crop, slot: 1)
        session.setCrop(crop, slot: 1)
        #expect(session.undoKind == .crop)
        session.setPeak(1.3, slot: 1, duration: 3)
        session.replace(slot: 1, alternatives: [3])
        #expect(session.current.crop(slot: 1) == nil)
        #expect(session.current.peaks.isEmpty)
        #expect(session.current.selectedTime(for: 1) == 1.3)
        #expect(session.current.printed.selectedTime(for: 1) == nil)
        session.select(.hero)
        #expect(session.current.crop(slot: 0) == nil)
        session.select(.triptych)
        session = try JSONDecoder().decode(PrintSession.self, from: JSONEncoder().encode(session))
        #expect(session.isValid(durations: [3,3,3,3]))
        session.replace(slot: 1, alternatives: [1])
        #expect(session.current.crop(slot: 1) == crop)
        #expect(session.current.peaks[1] == 1.3)
        session.restorePanel(1)
        #expect(session.current.crop(slot: 1) == nil)
        #expect(session.current.peaks.isEmpty)
        session.undo()
        #expect(session.current.crop(slot: 1) == crop)
        #expect(session.current.peaks[1] == 1.3)
        for _ in 0..<4 { session.undo() }
        #expect(!session.canUndo)
        #expect(session.current.crop(slot: 1) == nil)
    }

    @Test func manualCropNeverLosesPeopleOrExposesEmptyEdges() throws {
        for area in [CGRect(x: 0.12, y: 0.15, width: 0.5, height: 0.47),
                     CGRect(x: 0.01, y: 0, width: 0.985, height: 1)] {
            for x in [0.0, 0.5, 1] {
                let adjustment = try #require(TileCrop(x: x, y: 1 - x, zoom: 1.6))
                let geometry = try CropGeometry(source: size, panel: panel, people: area, focus: nil)
                let result = geometry.resolve(adjustment)
                let crop = try PrintGeometry.visibleSource(in: size, panel: panel, protectedArea: area,
                                                           focalArea: nil, crop: adjustment)
                #expect(crop.insetBy(dx: -0.00001, dy: -0.00001).contains(area))
                #expect(result.visible == crop)
                if area.width < 0.9 {
                    #expect(result.image.insetBy(dx: -0.001, dy: -0.001).contains(CGRect(origin: .zero, size: panel.size)))
                }
            }
        }
        #expect(TileCrop(x: .nan, y: 0.6, zoom: 1) == nil)
        #expect(TileCrop(x: 0.4, y: 0.6, zoom: 3) == nil)
    }

    @Test func motionAndZoomAreBoundedAndResolutionAware() throws {
        let large = try CropGeometry(source: size, panel: panel, people: nil, focus: nil)
        let tiny = try CropGeometry(source: CGSize(width: 350, height: 200), panel: panel, people: nil, focus: nil)
        let shift = large.adjust(nil, translation: CGSize(width: 200, height: 0), magnification: 1.5)
        let result = large.resolve(shift)
        #expect(result.visible.midX < 0.5)
        #expect(result.visible.width < large.resolve(nil).visible.width)
        #expect(tiny.resolve(shift).visible.width == tiny.resolve(nil).visible.width)
        let reverted = large.adjust(shift, translation: .zero, magnification: 0.1)
        #expect(large.resolve(reverted).visible.width == large.resolve(nil).visible.width)
    }

    @Test func wideStoryKeepsTheProtectedLeadWithoutDeepEmptyBands() throws {
        let pair = try LivePair(still: URL(fileURLWithPath: "/x.jpg"), movie: URL(fileURLWithPath: "/x.mov"),
                                identifier: "wide")
        let wide = CGSize(width: 760, height: 334)
        let lead = Exposure(pair: pair, peak: 1.5, protectedArea: CGRect(x: 0.22, y: 0, width: 0.56, height: 1))
        let background = Exposure(pair: pair, peak: 1.5, protectedArea: nil)
        let plan = PrintComposition(layout: .hero, exposures: [lead, background, lead],
                                    sizes: [wide, wide, wide], optimize: true)
        #expect(plan.frames.count == 3)
        #expect(plan.frames.allSatisfy { $0.width == 1080 })
        #expect(plan.frames[0].height > 1.25 * plan.frames[1].height)
        #expect(plan.frames[2].maxY == 1920)
        for (i, panel) in plan.frames.enumerated() {
            let geometry = try CropGeometry(source: wide, panel: panel, people: plan.exposures[i].protectedArea,
                                            focus: nil, compose: true)
            #expect(geometry.resolve(nil).image.height >= panel.height * 0.95)
        }
    }

    @Test func portraitSceneryAndWideLandscapesGetDifferentGuides() throws {
        let pair = try LivePair(still: URL(fileURLWithPath: "/x.jpg"), movie: URL(fileURLWithPath: "/x.mov"),
                                identifier: "test")
        let shot = Exposure(pair: pair, peak: 1.5, protectedArea: nil)
        let tall = CGSize(width: 1080, height: 1920)
        let shots = [shot, shot, shot]
        let wide = PrintComposition(layout: .triptych, exposures: shots, sizes: [size, size, size], optimize: true)
        let mixed = PrintComposition(layout: .triptych, exposures: shots, sizes: [tall, tall, size], optimize: true)
        #expect(wide.frames == PrintGeometry.frames(.triptych, count: 3))
        #expect(mixed.frames[0].width < 1080 && mixed.frames[1].width < 1080)
        let replaced = PrintComposition(layout: .triptych, exposures: shots, keeping: mixed)
        #expect(replaced.frames == mixed.frames)
    }

    @Test func choosingAnArrangementIsAtomicAndDoesNotEraseThePreviousEdit() throws {
        var session = try session()
        session.setMood(.analog)
        session.setCrop(TileCrop(x: 0.4, y: 0.6, zoom: 1.4), slot: 0)
        let first = session.current
        session.arrange([0,0,2])
        session.arrange([1,2,4])
        #expect(session.current == first)
        session.arrange([1,2,3])
        #expect(session.current.indices == [1,2,3] && session.current.mood == .analog)
        session.undo()
        #expect(session.current == first)
    }
}
