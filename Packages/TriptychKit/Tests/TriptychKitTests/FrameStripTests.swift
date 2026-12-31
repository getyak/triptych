import MediaEngine
import Testing

@Suite struct FrameStripTests {
    @Test func everyThumbnailCenterRecallsItsDecodedTimeIncludingTheEnds() {
        for width in [149.0, 240.0, 308.5] {
            let scale = FrameStripScale(range: 0.9...2.1)
            let stride = (width + 1) / 9
            for i in 0..<9 {
                let x = (Double(i) + 0.5) * stride - 0.5
                let t = scale.time(at: x, width: width)
                #expect(abs(t - scale.samples[i]) < 0.000001)
                #expect(abs(scale.position(at: t, width: width) - x) < 0.000001)
                #expect(scale.nearest(to: t) == i)
            }
            #expect(scale.time(at: -20, width: width) == 0.9)
            #expect(scale.time(at: width + 10, width: width) == 2.1)
        }
    }

    @Test func exactAutomaticPeakSurvivesRoundingAtTheTrailingMargin() {
        for frames in [55, 57, 58, 59, 73] {
            let duration = Double(frames) / 30
            let peak = Double(frames - 27) / 30
            let scale = FrameStripScale(range: 0.9...(duration - 0.9))
            #expect(scale.accepts(peak, automatic: true))
            let clamped = min(peak + 1 / 30.0, scale.range.upperBound)
            #expect(FrameStripScale.sameMoment(peak, clamped))
            #expect(!FrameStripScale.sameMoment(peak, peak - 1 / 60_000.0))
            #expect(scale.accepts(peak, automatic: false) == scale.range.contains(peak))
            #expect(!scale.accepts(peak + 1 / 60_000.0, automatic: true))
            #expect(!scale.accepts(.nan, automatic: true))
        }
    }

    @Test func aShortClipAndCollapsedLayoutNeverLeaveTheSource() {
        let fixed = FrameStripScale(range: 0.9...0.9)
        #expect(fixed.samples == Array(repeating: 0.9, count: 9))
        #expect(fixed.time(at: 9, width: 0) == 0.9)
        #expect(fixed.position(at: 0.9, width: 0) == 0)
        #expect(fixed.nearest(to: 0.9) == 0)
        let scale = FrameStripScale(range: 0.9...2.1)
        #expect(scale.nearest(to: 1.44) == 4)
        #expect(scale.nearest(to: 1.40) == 3)
        #expect(scale.nearest(to: -1) == 0)
        #expect(scale.nearest(to: 2.7) == 8)
    }
}
