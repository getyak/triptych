import CoreGraphics
import Foundation
import Testing
@testable import AgentHarness
@testable import MediaEngine
import FilmRenderer

struct RemixTests {
    private func session(_ count: Int = 5) throws -> PrintSession {
        try PrintSession(order: [.triptych: [0,1,2], .best: [0], .hero: [1,0,2], .contact: [0,1,2]],
                         count: count, lockPanels: true)
    }

    private func shots(_ count: Int) throws -> Direction {
        try Direction(shots: (0..<count).map { i in
            Moment(peak: 1.2, duration: 3, cover: nil, protectedArea: nil, hasAudio: true,
                   score: 8200 - i * 60, people: i == 1, brightness: 118,
                   fingerprint: i == 3 ? 0 : UInt64(i) &* 0xabcdef103583ab01)
        })
    }

    @Test func locksAreLocalPersistentAndNeverChangeASavedRecipe() throws {
        var value = try session()
        let board = try shots(5)
        value.setPeak(1.3, slot: 1, duration: 3)
        value.setCrop(TileCrop(x: 0.5, y: 0.42, zoom: 1.2), slot: 1)
        let before = value.current
        value.toggleLock(1)
        #expect(value.current.printed == before.printed)
        #expect(PrintRecipe(before, in: board) == PrintRecipe(value.current, in: board))
        value.arrange([3,4,1])
        let swap = value.choose(1, slot: 0)
        let replace = value.replace(slot: 1, alternatives: [4])
        #expect(!swap && !replace)
        #expect(value.current.indices == before.indices)
        value.select(.hero)
        #expect(value.current.locks.isEmpty)
        value.select(.triptych)
        value = try JSONDecoder().decode(PrintSession.self, from: JSONEncoder().encode(value))
        #expect(value.current.locks == [1])
        value.remix([4,1,3])
        #expect(value.current.indices == [4,1,3])
        #expect(value.current.peaks == before.peaks)
        #expect(value.current.crop(slot: 1) == before.crop(slot: 1))
        #expect(value.current.framingSources == before.framingSources)
        value.undo()
        #expect(value.current.indices == before.indices && value.current.locks == [1])
        value.undo()
        #expect(value.current == before)
    }

    @Test func manualSwapAndAdditionKeepOriginalAdjustments() throws {
        var value = try session(3)
        let swapped = value.choose(2, slot: 0)
        #expect(swapped && value.current.indices == [2,1,0])
        value.toggleLock(0)
        value.setMood(.analog)
        var draft = Draft(session: value, colorPlan: [.identity,.identity,.identity])
        try draft.extend(to: 4, grades: [TileGrade(exposureEV: 0.2)])
        let restored = try Draft.restore(JSONEncoder().encode(draft))
        #expect(restored.session.current == value.current)
        #expect(restored.session.isValid(durations: [3,3,3,3]))
        #expect(restored.grade(for: 3, layout: .triptych).exposureEV == 0.2)
        #expect(throws: (any Error).self) { try draft.extend(to: 31, grades: []) }
    }

    @Test func allLayoutsRespectLocksAndPreferFreshImages() throws {
        let board = try shots(5)
        var value = try session()
        for layout in PrintLayout.allCases {
            value.select(layout)
            if value.current.indices.count > 1 { value.toggleLock(1) }
            let edit = value.current
            let options = board.remixes(for: edit)
            #expect(!options.isEmpty)
            for plan in options {
                #expect(Set(plan).count == edit.indices.count)
                #expect(plan.contains(where: { !edit.indices.contains($0) }))
                #expect(edit.locks.allSatisfy { plan[$0] == edit.indices[$0] })
            }
            for slot in edit.indices.indices where !edit.locks.contains(slot) { value.toggleLock(slot) }
            #expect(board.remixes(for: value.current).isEmpty)
        }
        let original = try session().current
        #expect(board.recommendations(for: original, slot: 2).first == 4)
    }

    @Test func canReorderOnlyThreeWithoutInventingAFourth() throws {
        var value = try session(3)
        let board = try shots(3)
        value.toggleLock(0)
        #expect(board.remixes(for: value.current) == [[0,2,1]])
        value.toggleLock(1)
        #expect(board.remixes(for: value.current).isEmpty)
    }
}

struct ProofReviewTests {
    private func sample(_ light: Int) throws -> CGImage {
        let space = CGColorSpaceCreateDeviceGray()
        let bitmap = try #require(CGContext(data: nil, width: 180, height: 320, bitsPerComponent: 8,
                                            bytesPerRow: 180, space: space, bitmapInfo: 0))
        bitmap.setFillColor(gray: CGFloat(light) / 255, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 180, height: 320))
        return try #require(bitmap.makeImage())
    }

    @Test func scoresTheRenderedPixelsAndPenalizesCutAction() throws {
        let panel = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let clipped = try #require(ProofReview(image: sample(255), panels: [panel], coverage: [1]))
        let balanced = try #require(ProofReview(image: sample(124), panels: [panel], coverage: [1]))
        let cropped = try #require(ProofReview(image: sample(124), panels: [panel], coverage: [0.1]))
        #expect(balanced.improves(clipped))
        #expect(balanced.improves(cropped))
        #expect(!cropped.improves(balanced))
        #expect(!balanced.improves(balanced))
        let image = try sample(128)
        #expect(ProofReview(image: image, panels: [.zero], coverage: [1]) == nil)
    }
}

extension ProofReviewTests {
    @Test func aMatteAndSingleEdgeAreNotNestedPhotos() throws {
        let bitmap = try #require(CGContext(data: nil, width: 180, height: 320, bitsPerComponent: 8,
                                            bytesPerRow: 180, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        func paint(_ y: Int, _ height: Int, _ gray: CGFloat) {
            bitmap.setFillColor(gray: gray, alpha: 1)
            bitmap.fill(CGRect(x: 0, y: y, width: 180, height: height))
        }
        paint(0, 320, 0.7)
        paint(0, 60, 0.02)
        let plain = try #require(bitmap.makeImage())
        #expect(!InteriorRule.likely(in: plain))
        paint(152, 3, 0.02)
        let print = try #require(bitmap.makeImage())
        #expect(InteriorRule.likely(in: print))
        let panels = [CGRect(x: 0, y: 0, width: 1080, height: 1920)]
        let first = try #require(ProofReview(image: print, panels: panels, coverage: [1]))
        let next = try #require(ProofReview(image: plain, panels: panels, coverage: [1]))
        #expect(first.dividedSlots == [0])
        #expect(next.improves(first))
        let board = try Direction(shots: (0..<5).map { i in
            Moment(peak: 1.2, duration: 3, cover: nil, protectedArea: nil, hasAudio: true,
                   score: i == 0 ? 9_500 : 7_000, people: false, brightness: 118, fingerprint: UInt64(i))
        })
        var session = try PrintSession(order: [.triptych: [0,1,2], .hero: [0,1,2], .best: [0], .contact: [0,1,2]], count: 5)
        let checked = try #require(ProofReview(image: print, panels: [panels[0],panels[0],panels[0]],
                                              coverage: [1,1,1]))
        let options = board.remixes(for: session.current, checked: first)
        #expect(!options.isEmpty && options.allSatisfy { !$0.contains(0) })
        session.toggleLock(0)
        #expect(board.remixes(for: session.current, checked: first).allSatisfy { $0.first == 0 })
        #expect(!board.remixes(for: session.current, checked: checked).isEmpty)
    }

    @Test func cropAndRemixUndoTogetherAndDoNotMoveLockedOrManualPanels() throws {
        var value = try PrintSession(order: [.triptych: [0,1,2], .hero: [1,0,2], .best: [0], .contact: [0,1,2]],
                                     count: 5, lockPanels: true)
        let crop = try #require(TileCrop(x: 0.25, y: 0.5, zoom: 1))
        value.toggleLock(1)
        let before = value
        value.refine([3,1,4], crop: crop, slot: 1)
        #expect(value == before)
        value.refine([3,1,4], crop: crop, slot: 0)
        #expect(value.current.indices == [3,1,4])
        #expect(value.current.crop(slot: 0) == crop)
        value.undo()
        #expect(value.current == before.current)
        value.setPeak(1.2, slot: 0, duration: 3)
        value.refine([0,1,4], crop: crop, slot: 0)
        #expect(value.current.indices == [0,1,2])
    }
}
