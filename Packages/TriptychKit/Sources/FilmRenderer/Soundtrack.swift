import AVFoundation

/// Only the chosen panel can contribute sound. The time range uses the video
/// edit's original PTS. The composition preserves a late audio start as a gap.
struct Soundtrack {
    typealias Sample = CMReadySampleBuffer<CMSampleBuffer.DynamicContent>
    let samples: [Sample]
    let channels: Int

    init(clip: SourceClip, edit: CMTimeRange) async throws {
        guard let track = try await clip.asset.loadTracks(withMediaType: .audio).first,
              try await track.load(.isEnabled),
              let format = try await track.load(.formatDescriptions).first,
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format) else {
            throw FilmError.missingAudio
        }
        channels = Int(stream.pointee.mChannelsPerFrame)
        let range = try await track.load(.timeRange).intersection(edit)
        guard (1...2).contains(channels), !range.isEmpty, range.duration.isNumeric,
              range.duration <= .frame(72) else { throw FilmError.missingAudio }
        let asset = AVMutableComposition()
        guard let audio = asset.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw FilmError.missingAudio }
        try audio.insertTimeRange(range, of: track, at: range.start - edit.start)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMIsFloatKey: false, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        guard reader.canAdd(output) else { throw FilmError.missingAudio }
        let provider = reader.outputProvider(for: output)
        try reader.start()
        defer { if reader.status == .reading { reader.cancelReading() } }
        // The entire ≤2.4 s clip is bounded, so video and audio can be
        // interleaved without blocking one writer input on the other.
        var result: [Sample] = []
        var bytes = 0
        while let sample = try await provider.next() {
            try Task.checkCancellation()
            guard sample.presentationTimeStamp.isNumeric, sample.presentationTimeStamp < edit.duration,
                  sample.totalSampleSize > 0, sample.totalSampleSize <= 2_000_000 - bytes,
                  result.count < 2048 else { throw FilmError.missingAudio }
            bytes += sample.totalSampleSize
            result.append(sample)
        }
        guard !result.isEmpty, reader.status == .completed else { throw reader.error ?? FilmError.missingAudio }
        samples = result
    }

    var settings: [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000,
            AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: channels * 96_000
        ]
    }
}
