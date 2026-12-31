import CoreMedia

enum IntakeTiming {
    /// Use the same presentation range as LocalDirector and ExposureReader.
    /// Audio padding and edits outside the movie cannot extend a video track.
    static func validate(duration: CMTime, video: CMTimeRange, position: Int) throws {
        let unreadable = IntakeError.unreadableVideo(position: position)
        guard duration.isNumeric, duration.epoch == 0, duration > .zero,
              video.isValid, video.start.isNumeric, video.start.epoch == 0,
              video.duration.isNumeric, video.duration > .zero, video.end.isNumeric
        else { throw unreadable }
        let range = CMTimeRange(start: .zero, duration: duration).intersection(video)
        guard range.isValid, !range.isEmpty, range.start.isNumeric, range.duration.isNumeric
        else { throw unreadable }
        // Exactly 54 frames at the 30 fps output rate, without rounding to Double.
        guard range.duration >= CMTime(value: 54, timescale: 30)
        else { throw IntakeError.shortVideo(position: position) }
    }
}
