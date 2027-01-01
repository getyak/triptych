import CoreImage
import Foundation
import MediaEngine
import Testing
@testable import FilmRenderer

struct ColorMatcherTests {
    private func meter(_ patches: [[UInt8]], portrait: Bool = false) -> TileMeter {
        let row: [UInt8] = patches.flatMap { $0 + [UInt8(255)] }
        var reading = TileMeter(rgba: Array(repeating: row, count: 64).flatMap { $0 })
        reading.protectPeople = portrait
        return reading
    }

    private func gray(_ value: UInt8) -> [UInt8] { [value, value, value] }

    @Test func primaryAndGroupBothInfluenceTheMidtonesWithoutEqualizingTheFrames() throws {
        let readings = [meter([gray(95)]), meter([gray(126)]), meter([gray(166)])]
        let grades = try TileMeter.grades(readings, reference: 1)
        #expect(grades[0].exposureEV > 0.08 && grades[0].exposureEV <= 0.4)
        #expect(abs(grades[1].exposureEV) < 0.04)
        #expect(grades[2].exposureEV < -0.08 && grades[2].exposureEV >= -0.4)
        let low = try TileMeter.grades(readings, reference: 0)
        let high = try TileMeter.grades(readings, reference: 2)
        #expect(low[1].exposureEV < grades[1].exposureEV)
        #expect(grades[1].exposureEV < high[1].exposureEV)
        let darkerGroup = try TileMeter.grades([readings[0], readings[1], readings[0]], reference: 1)
        #expect(darkerGroup[1].exposureEV < grades[1].exposureEV)
    }

    @Test func onlyConsistentNearNeutralsGuideWhiteBalance() throws {
        let cool: [UInt8] = [130, 137, 144]
        let warm: [UInt8] = [144, 137, 130]
        let sunset: [UInt8] = [242, 140, 48]
        let readings = [
            meter([gray(137)]), meter([cool]), meter([warm]), meter([cool], portrait: true),
            meter([cool, cool, warm]), meter([sunset, sunset, warm]), meter([[130, 143, 130]])
        ]
        let grades = try TileMeter.grades(readings, reference: 0)
        #expect(grades[1].warmthEV > 0.01 && grades[2].warmthEV < -0.01)
        #expect(grades[3].warmthEV > 0 && grades[3].warmthEV < grades[1].warmthEV)
        #expect(grades[4].warmthEV == 0 && grades[4].tintEV == 0)
        #expect(grades[5].warmthEV == 0 && grades[5].tintEV == 0)
        #expect(grades[6].tintEV > 0)
    }

    @Test func preservesNightAndSilhouettesWhileOpeningOrdinaryShadows() throws {
        let readings = [
            meter([gray(144)]), meter([gray(13), gray(35), gray(50)]),
            meter([gray(12), gray(18), gray(23), gray(249)]),
            meter([gray(38), gray(127), gray(151), gray(238)])
        ]
        let grades = try TileMeter.grades(readings, reference: 0)
        for grade in grades[1...2] {
            #expect(abs(grade.exposureEV) + abs(grade.shadowsEV) < 0.11)
        }
        #expect(grades[3].shadowsEV > 0)
        #expect(grades[3].highlightsEV < 0)
    }

    @Test func gradeSurvivesRoundTripAndRejectsOutOfRangeEdits() throws {
        let grade = TileGrade(exposureEV: -0.32, shadowsEV: 0.05, highlightsEV: -0.12,
                              warmthEV: 0.04, tintEV: -0.03)
        let data = try JSONEncoder().encode(grade)
        #expect(try JSONDecoder().decode(TileGrade.self, from: data) == grade)
        let values = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Double])
        for key in values.keys {
            var corrupt = values
            corrupt[key] = 2
            let badData = try JSONSerialization.data(withJSONObject: corrupt)
            #expect(throws: DecodingError.self) { try JSONDecoder().decode(TileGrade.self, from: badData) }
        }
    }

    @Test func linearCorrectionPreservesEndpointsAndShiftsSkinLessThanNeutralGrey() {
        let chart: [[UInt8]] = [gray(0), gray(70), gray(128), gray(220), gray(255), [198, 138, 88]]
        let pixels: [UInt8] = chart.flatMap { $0 + [UInt8(255)] }
        let source = CIImage(bitmapData: Data(pixels), bytesPerRow: pixels.count,
                             size: CGSize(width: chart.count, height: 1), format: .RGBA8,
                             colorSpace: FilmLab.paper)
        let lab = FilmLab()
        var correction = TileCorrection()
        #expect(correction.apply(.identity, to: source) === source)
        func sample(_ grade: TileGrade) -> [Int] {
            let result = correction.apply(grade, to: source)
            var bytes = [UInt8](repeating: 0, count: pixels.count)
            lab.context.render(result, toBitmap: &bytes, rowBytes: pixels.count, bounds: source.extent,
                               format: .RGBA8, colorSpace: FilmLab.paper)
            return bytes.map(Int.init)
        }
        let tones = sample(TileGrade(shadowsEV: 0.15, highlightsEV: -0.25))
        #expect(tones[0] == 0 && tones[16] == 255)
        #expect(tones[4] > 70 && tones[8] == 128 && tones[12] < 220)
        let warm = sample(TileGrade(warmthEV: 0.08))
        #expect(warm[8] > 128 && warm[10] < 128)
        let skinShift = abs(warm[20] - 198) + abs(warm[22] - 88)
        #expect(skinShift < warm[8] - warm[10])
    }

    @Test func sharedFilmGraphAppliesEachCorrectionBeforeEveryMoodAndAtEveryPhase() throws {
        let lab = FilmLab()
        let pair = try LivePair(still: URL(fileURLWithPath: "/sample.jpg"),
                                movie: URL(fileURLWithPath: "/sample.mov"), identifier: "synthetic")
        let original = Exposure(pair: pair, peak: 1, protectedArea: nil)
        #expect(original.grade == .identity)
        let light = TileGrade(exposureEV: 0.38)
        let dark = TileGrade(exposureEV: -0.38)
        let exposures = [light, .identity, dark].map { Exposure(pair: pair, peak: 1, protectedArea: nil, grade: $0) }
        let frames = PrintGeometry.frames(.triptych, count: 3)
        let flat = CIImage(color: CIColor(red: 0.48, green: 0.48, blue: 0.48)).cropped(to: PrintGeometry.canvas)
        let sources = Array(repeating: flat, count: 3)
        func values(_ mood: Mood, phase: Int, scale: CGFloat) throws -> [Int] {
            let print = try lab.image(sources, frames: frames, exposures: exposures,
                                      mood: mood, phase: phase, halo: false, scale: scale)
            return frames.map { frame in
                var pixel = [UInt8](repeating: 0, count: 4)
                let y = floor((PrintGeometry.canvas.height - frame.midY) * scale)
                lab.context.render(print, toBitmap: &pixel, rowBytes: 4,
                                   bounds: CGRect(x: 16, y: y, width: 1, height: 1),
                                   format: .RGBA8, colorSpace: FilmLab.paper)
                return Int(pixel[1])
            }
        }
        for mood in Mood.allCases {
            let actual = try values(mood, phase: 0, scale: 1)
            #expect(actual[0] > actual[1] && actual[1] > actual[2])
        }
        let preview = try values(.automatic, phase: 0, scale: 0.5)
        #expect(try values(.automatic, phase: 0, scale: 1) == preview)
        #expect(try values(.automatic, phase: 33, scale: 1) == preview)
    }

    @Test func invalidReferenceFailsBeforeVideoAccess() async {
        await #expect(throws: FilmError.invalidPlan) {
            try await ColorMatcher().grades(for: [], reference: 0)
        }
    }
}
