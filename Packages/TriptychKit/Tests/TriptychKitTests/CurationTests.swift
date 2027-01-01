import CoreGraphics
import Foundation
import MediaEngine
import Testing
@testable import AgentHarness

@Suite struct CurationTests {
    @Test func sparseDatesAndThumbnailBudgetCoverTheRoll() throws {
        let indices = QuickSelection.metadataIndices(count: 1_000_000)
        #expect(indices.count <= 480)
        #expect(indices.first == 0)
        #expect(indices.last == 999_999)
        #expect(indices == Set(indices).sorted())
        #expect(QuickSelection.metadataIndices(count: 0).isEmpty)
        #expect(QuickSelection.metadataIndices(count: 30) == Array(0..<30))
        // The most recent burst must not displace either earlier event.
        let dates = Dictionary(uniqueKeysWithValues: indices.map { i in
            let t = i < 900_000 ? 55_000.0 : i < 999_990 ? 40_000.0 : 5_000.0
            return (i, Date(timeIntervalSinceReferenceDate: t - Double(i) / 1_000))
        })
        for economy in [true, false] {
            let plan = QuickSelection(dates: dates, economy: economy)
            #expect(plan.probes.count <= (economy ? 45 : 90))
            #expect(plan.probes.count == Set(plan.probes).count)
            let picked = plan.selected(previews: [:])
            #expect(picked.count == 30)
            #expect(Set(picked).isSubset(of: Set(plan.probes)))
            #expect(picked == picked.sorted(by: >))
            let first = try #require(picked.first)
            let last = try #require(picked.last)
            #expect(first >= 999_990)
            #expect(last < 900_000)
            #expect(picked.contains(where: { (900_000..<999_990).contains($0) }))
            #expect(picked == QuickSelection(dates: dates, economy: economy).selected(previews: [:]))
        }
    }

    @Test func favoritesMissingDatesAreNotLostOrGivenMadeUpTimestamps() {
        let plan = QuickSelection(dates: [0: Date(timeIntervalSince1970: 20), 1: Date(timeIntervalSince1970: 10)])
        #expect(plan.selected(previews: [:], undated: [2, 3]) == [1, 0, 2, 3])
        let missing = QuickSelection(dates: [:])
        #expect(missing.selected(previews: [:], undated: Array(0..<48)) == Array(0..<30))
    }

    @Test func picksDetailedRepresentativesAndDefersMissingPreviewsAndCopies() {
        let dates = Dictionary(uniqueKeysWithValues: (0..<66).map { i in
            (i, Date(timeIntervalSinceReferenceDate: Double(66 - i)))
        })
        let plan = QuickSelection(dates: dates)
        var views = [Int: QuickSelection.Preview]()
        for index in 0..<65 {
            // One recent repeated view, then a set of distinct older views.
            let hash: UInt64 = index < 35 ? 0 : UInt64(index) &* 0x9e37_79b9_7f4a_7c15
            views[index] = .init(fingerprint: hash, brightness: 125, warmth: 0,
                                 quality: index == 34 ? 100 : 70)
        }
        let picks = plan.selected(previews: views)
        #expect(picks.count == 30)
        #expect(picks.filter { $0 < 35 } == [34])
        #expect(!picks.contains(65))
        // A local thumbnail is only a hint. Never fail a small import for its absence.
        let small = QuickSelection(dates: dates.filter { $0.key < 3 })
        #expect(small.selected(previews: [:]) == [2, 1, 0])
    }

    @Test func motionSamplesAreOnTheActualOutputWindowAndRemainBounded() throws {
        let tick = MovieWindow.ticks
        let window = try #require(MovieWindow(lengths: [90 * tick, 90 * tick], peaks: [30 * tick, 48 * tick]))
        #expect(window.count == 72)
        #expect(window.cover == 30)
        #expect(window.starts == [0, 18 * tick])
        #expect(MovieWindow(lengths: [53 * tick], peaks: [26 * tick]) == nil)
        let start = window.starts[1]
        let end = start + 71 * tick
        for highRisk in [false, true] {
            let samples = MotionSafety.samples(start: start, count: window.count,
                                               inspected: [], highRisk: highRisk)
            #expect(samples.count <= 12)
            #expect(samples.first == start)
            #expect(samples.last == end)
            #expect(samples.allSatisfy { (start...end).contains($0) && ($0 - start) % tick == 0 })
            #expect(samples == Set(samples).sorted())
            #expect(MotionSafety.samples(start: start, count: window.count,
                                          inspected: Set(samples), highRisk: highRisk).isEmpty)
        }
    }

    private func shot(_ fingerprint: UInt64, score: Int = 8_000, people: Bool = false,
                      subject: CGRect? = nil, motion: MotionCue? = nil,
                      warmth: Int? = nil, sound: Int? = nil) -> Moment {
        var result = Moment(peak: 1.5, duration: 3, cover: nil, protectedArea: people ? subject : nil,
                            hasAudio: sound != nil, score: score, focalArea: people ? nil : subject,
                            people: people, brightness: 128, fingerprint: fingerprint)
        result.cues.subject = subject
        result.cues.motion = motion
        result.cues.warmth = warmth
        result.cues.sound = sound
        return result
    }

    @Test func noReorderingOrNearCopyCountsAsAnotherPrint() throws {
        let copies = (0..<20).map { shot(UInt64($0)) }
        let direction = try Direction(shots: copies)
        #expect(direction.triptychOptions == [direction.indices(for: .triptych)])
        let distinct = [shot(0), shot(.max), shot(0xaaaa_aaaa_aaaa_aaaa)]
        #expect(try Direction(shots: distinct).triptychOptions.count == 1)
        let more = distinct + [shot(0x3333_3333_3333_3333), shot(0x0f0f_0f0f_0f0f_0f0f),
                               shot(0x00ff_00ff_00ff_00ff)]
        let options = try Direction(shots: more).triptychOptions
        #expect(options.count == 3)
        #expect(options == (try Direction(shots: more)).triptychOptions)
        #expect(Set(options.map { $0.sorted() }).count == options.count)
        #expect(options.allSatisfy { $0.count == 3 && Set($0).count == 3 })
        let weak = distinct + [shot(0x3333_3333_3333_3333, score: 100)]
        #expect(try Direction(shots: weak).triptychOptions.count == 1)
    }

    @Test func anotherCaptureDateAloneIsNotAnotherStory() throws {
        var shots = (0..<6).map { _ in shot(0) }
        for i in shots.indices {
            shots[i].cues.captured = Date(timeIntervalSinceReferenceDate: Double(7_200 * i))
        }
        let direction = try Direction(shots: shots)
        #expect(direction.alternatives(for: 0).isEmpty)
        #expect(direction.triptychOptions.count == 1)
    }

    @Test func realignedActionsNeedNearbyReliableMeasurements() throws {
        let distant = MotionCue.Sample(time: 0.2, measurement: .init(drift: 2, action: 20, horizontal: 1))
        let shake = MotionCue.Sample(time: 1.5, measurement: .init(drift: 50, action: 25, horizontal: -1))
        let cut = MotionCue.Sample(time: 1.7, measurement: .init(drift: 2, action: 90, horizontal: 0))
        let action = MotionCue.Sample(time: 1.8, measurement: .init(drift: 2, action: 17, horizontal: 1))
        #expect(MotionCue.strongest(in: [distant, shake, cut], peak: 1.5) == nil)
        let cue = try #require(MotionCue.strongest(in: [distant, shake, cut, action], peak: 1.5))
        #expect(cue.offsetMS == 300)
        #expect(cue.horizontal == 1)
        #expect(cue.strength >= 30)
    }

    @Test func onlyMovingContactPanelRequiresExtraChecksAndOnlyForNewPrints() async throws {
        let edge = CGRect(x: 0.01, y: 0.2, width: 0.28, height: 0.55)
        var moving = shot(0, people: true, subject: edge)
        let tick = MovieWindow.ticks
        moving.inspectedTicks = Set(MotionSafety.samples(start: 9 * tick, count: 72,
                                                        inspected: [], highRisk: true))
        let shots = [moving, shot(.max), shot(0xaaaa_aaaa_aaaa_aaaa)]
        let direction = try Direction(shots: shots)
        let order = Dictionary(uniqueKeysWithValues: PrintLayout.allCases.map { ($0, direction.indices(for: $0)) })
        var session = try PrintSession(order: order, count: 3)
        session.select(.contact)
        let pairs = try shots.indices.map { i in
            try LivePair(still: URL(fileURLWithPath: "/unused.jpg"),
                         movie: URL(fileURLWithPath: "/unused.mov"), identifier: String(i))
        }
        let director = LocalDirector()
        let old = try await director.reframed(direction, for: session.current, pairs: pairs)
        #expect(old.shots[0].protectedArea == edge)
        let new = try await director.reframed(direction, for: session.current, pairs: pairs, checkMotion: true)
        let area = try #require(new.shots[0].protectedArea)
        #expect(area.contains(edge))
        #expect(area.minX == 0)
        #expect(new.shots[1].protectedArea == nil)
        #expect(new.shots[2].protectedArea == nil)
        #expect(new.shots.map(\.peak) == old.shots.map(\.peak))
        #expect(new.triptychOptions == old.triptychOptions)
    }

    @Test func decisiveReframingSurvivesAShortlistOfScenes() throws {
        let hashes: [UInt64] = (1...14).map { UInt64($0) &* 0x9e37_79b9_7f4a_7c15 }
        var shots = hashes.map { shot($0) }
        let lead = shot(hashes[0] ^ 3, score: 7_950, people: true,
                        subject: CGRect(x: 0.2, y: 0.1, width: 0.6, height: 0.8))
        shots.insert(lead, at: 5)
        let direction = try Direction(shots: shots)
        #expect(direction.alternatives(for: 0).contains(5))
        #expect(direction.indices(for: .triptych)[1] == 5)
    }

    @Test func movementAndSoundBreakTiesWithoutRetimingTheCover() throws {
        let a = shot(0, motion: .init(strength: 70, offsetMS: -225, horizontal: 1))
        let b = shot(0xaaaa_aaaa_aaaa_aaaa, people: true,
                     motion: .init(strength: 75, offsetMS: 0, horizontal: 1), sound: 0)
        let c = shot(0x3333_3333_3333_3333, people: true,
                     motion: .init(strength: 75, offsetMS: 0, horizontal: 1), sound: 100)
        let d = shot(.max, motion: .init(strength: 64, offsetMS: 225, horizontal: 1))
        let direction = try Direction(shots: [a, b, c, d])
        #expect(direction.indices(for: .triptych) == [0, 2, 3])
        #expect(direction.shots.map(\.peak) == [1.5, 1.5, 1.5, 1.5])
        #expect(StorySearch.rhythm(of: [a, c, d]) == .cascade)
        #expect(StorySearch.rhythm(of: [a, c, b]) != .cascade)
        #expect(StorySearch.rhythm(of: [b, c, b]) == .aligned)
    }

    @Test func toneProtectsTheSequenceFromAColorJump() throws {
        let shots = [shot(0, warmth: 28), shot(0xaaaa_aaaa_aaaa_aaaa, people: true, warmth: -80),
                     shot(0x3333_3333_3333_3333, people: true, warmth: 25), shot(.max, warmth: 22)]
        #expect(try Direction(shots: shots).indices(for: .triptych) == [0, 2, 3])
    }

    @Test func previewRejectsAColorMismatchEvenWithAnIdenticalLumaPattern() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let canvas = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                            bytesPerRow: 256, space: space,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        func preview(_ red: CGFloat, _ blue: CGFloat) throws -> QuickSelection.Preview {
            canvas.setFillColor(red: red, green: 0.5, blue: blue, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            let image = try #require(canvas.makeImage())
            return try QuickSelection.Preview(image)
        }
        let warm = try preview(0.75, 0.25)
        let cold = try preview(0.25, 0.75)
        #expect(warm.fingerprint == cold.fingerprint)
        #expect(warm.warmth > 0 && cold.warmth < 0)
        #expect(!warm.resembles(cold))
    }

    @Test func clippingAndSilenceDoNotWinTheAudioTiebreak() {
        var silent = SoundMeter(), clipped = SoundMeter(), ambient = SoundMeter(), constant = SoundMeter()
        silent.add(Data(repeating: 0, count: 2_048))
        clipped.add(Data(Array(repeating: [UInt8(255), 127, 0, 128], count: 512).joined()))
        ambient.add(Data(Array(repeating: [UInt8(64), 3, 192, 252], count: 512).joined()))
        constant.add(Data(Array(repeating: [UInt8(64), 3], count: 1_024).joined()))
        #expect(ambient.score > silent.score)
        #expect(ambient.score > clipped.score)
        #expect(ambient.score > constant.score)
    }
}
