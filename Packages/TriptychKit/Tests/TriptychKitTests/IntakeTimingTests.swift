import CoreMedia
import Foundation
import Testing
@testable import MediaEngine

struct IntakeTimingTests {
    private let asset = CMTime(value: 1_800, timescale: 600)

    @Test func minimumPlayableDurationIsInclusiveAndFrameAccurate() throws {
        let minimum = CMTime(value: 54, timescale: 30)
        let shorter = minimum - CMTime(value: 1, timescale: 60_000)
        try IntakeTiming.validate(duration: asset, video: .init(start: .zero, duration: minimum), position: 1)
        let issue = IntakeError.shortVideo(position: 3)
        #expect(throws: issue) {
            try IntakeTiming.validate(duration: asset, video: .init(start: .zero, duration: shorter), position: 3)
        }
        #expect(issue.localizedDescription.contains("第 3 张"))
        #expect(issue.localizedDescription.contains("1.8"))
    }

    @Test func editsCountOnlyTheIntersectionWithTheMovie() throws {
        let length = CMTime(value: 2, timescale: 1)
        // 2 seconds in the track, but either a late start or an edit before zero
        // leaves only 1.75 seconds within the movie.
        for offset: Int64 in [5, -1] {
            let video = CMTimeRange(start: CMTime(value: offset, timescale: 4), duration: length)
            #expect(throws: IntakeError.shortVideo(position: 7)) {
                try IntakeTiming.validate(duration: asset, video: video, position: 7)
            }
        }
        let boundary = CMTimeRange(start: CMTime(value: 6, timescale: 5), duration: length)
        try IntakeTiming.validate(duration: asset, video: boundary, position: 2)
    }

    @Test func invalidOrDisjointVideoDoesNotBecomeAValidPair() {
        let issue = IntakeError.unreadableVideo(position: 4)
        let video = CMTimeRange(start: .zero, duration: asset)
        for duration in [CMTime.invalid, .indefinite, .positiveInfinity, .zero] {
            #expect(throws: issue) {
                try IntakeTiming.validate(duration: duration, video: video, position: 4)
            }
        }
        for track in [CMTimeRange.invalid, .init(start: asset, duration: asset),
                      .init(start: .zero, duration: .indefinite)] {
            #expect(throws: issue) {
                try IntakeTiming.validate(duration: asset, video: track, position: 4)
            }
        }
        #expect(issue.localizedDescription.contains("第 4 张"))
    }
}
