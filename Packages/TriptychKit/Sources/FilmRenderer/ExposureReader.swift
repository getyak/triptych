import AVFoundation
import CoreImage
import MediaEngine

extension CMTime {
    static func ticks(_ value: Int) -> CMTime {
        CMTime(value: Int64(value), timescale: CMTimeScale(Timeline.timeScale))
    }

    static func frame(_ index: Int) -> CMTime {
        .ticks(index * FrameWindow.ticks)
    }
}

struct SourceClip {
    let asset: AVURLAsset
    let video: AVAssetTrack
    let range: CMTimeRange
    let peak: Int
    let length: Int
    let transform: CGAffineTransform
    let hdr: Bool
    let frameBytes: Int

    init(_ input: Exposure) async throws {
        guard input.peak.isFinite, input.peak >= 0 else { throw FilmError.invalidFrame }
        asset = AVURLAsset(url: input.pair.movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw FilmError.invalidFrame
        }
        self.video = video
        hdr = try await video.load(.mediaCharacteristics).contains(.containsHDRVideo)
        let duration = try await asset.load(.duration)
        let (trackRange, transform, size) = try await video.load(.timeRange, .preferredTransform, .naturalSize)
        // 4:2:0 bi-planar playback uses 16-bit containers for HDR channels.
        let pixels = abs(size.width * size.height)
        guard pixels.isFinite, pixels > 0 else { throw FilmError.invalidFrame }
        frameBytes = Int(min(pixels, 100_000_000)) * (hdr ? 3 : 2)
        self.transform = transform
        range = CMTimeRange(start: .zero, duration: duration).intersection(trackRange)
        guard range.isValid, !range.isEmpty, range.duration.isNumeric, input.peak < range.duration.seconds else {
            throw FilmError.unsupportedTiming
        }
        let scale = CMTimeScale(Timeline.timeScale)
        length = Int(range.duration.convertScale(scale, method: .roundTowardZero).value)
        peak = min(length - 1, Int(CMTime(seconds: input.peak, preferredTimescale: scale).value))
    }

    func thumbnail(maximum: CGFloat) async throws -> CIImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.dynamicRangePolicy = .matchSource
        generator.maximumSize = CGSize(width: maximum, height: maximum)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let result = try await generator.image(at: range.start + .ticks(peak))
        try Task.checkCancellation()
        return CIImage(cgImage: result.image).mappedForPrint(hdr: hdr)
    }
}

private extension CIImage {
    /// Keep HLG/PQ precision through decode, then compress highlights once
    /// before the common SDR recipe. Unknown HDR headroom uses two stops.
    func mappedForPrint(hdr: Bool) -> CIImage {
        guard hdr else { return self }
        let headroom = contentHeadroom > 1 ? contentHeadroom : 4
        return applyingFilter("CIToneMapHeadroom", parameters: [
            "inputSourceHeadroom": headroom, "inputTargetHeadroom": 1.0
        ])
    }
}

/// Each reader owns at most the current and next sample. A VFR shot is sampled
/// by its presentation intervals, never by nominal frame number.
final class ExposureReader {
    private typealias Sample = CMReadySampleBuffer<CMSampleBuffer.DynamicContent>
    private let reader: AVAssetReader
    private let provider: AVAssetReaderOutput.Provider<Sample>
    private let transform: CGAffineTransform
    private let start: CMTime
    private let hdr: Bool
    private var current: Sample?
    private var next: Sample?
    private var ended = false
    private var interval = CMTime.frame(1)

    init(clip: SourceClip, start: CMTime, duration: CMTime) throws {
        self.start = start
        hdr = clip.hdr
        // AV track transforms are top-left, whereas Core Image is bottom-left.
        let flip = CGAffineTransform(scaleX: 1, y: -1)
        transform = flip.concatenating(clip.transform).concatenating(flip)
        reader = try AVAssetReader(asset: clip.asset)
        // A variable-rate sample may cross the artificial end of a batch.
        // Give the reader bounded lookahead for its next real PTS instead of
        // estimating the final sample duration from an earlier, faster beat.
        let end = min(clip.range.end, start + duration + .frame(3))
        reader.timeRange = CMTimeRange(start: start, end: end)
        let output = AVAssetReaderTrackOutput(track: clip.video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: hdr
                ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
                : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        guard reader.canAdd(output) else { throw FilmError.invalidFrame }
        provider = reader.outputProvider(for: output)
        try reader.start()
    }

    /// Keep the hardware decoder and its internal lookahead local to this call.
    /// The caller retains only the native samples needed by these output times.
    static func read(_ frames: Range<Int>, clip: SourceClip, start: CMTime) async throws -> [CIImage] {
        let reader = try ExposureReader(clip: clip, start: start + .frame(frames.lowerBound),
                                        duration: .frame(frames.count))
        defer { reader.cancel() }
        var images: [CIImage] = []
        for offset in 0..<frames.count {
            try Task.checkCancellation()
            images.append(try await reader.image(at: .frame(offset)))
        }
        return images
    }

    func cancel() {
        if reader.status == .reading { reader.cancelReading() }
    }

    nonisolated(nonsending) func image(at offset: CMTime) async throws -> CIImage {
        let target = start + offset
        while !ended {
            try Task.checkCancellation()
            if next == nil { next = try await provider.next() }
            guard let sample = next else {
                if let error = reader.error { throw error }
                ended = true
                break
            }
            guard case .pixelBuffer = sample.content else {
                next = nil
                continue
            }
            guard sample.presentationTimeStamp.isNumeric else { throw FilmError.invalidFrame }
            guard sample.presentationTimeStamp <= target + .ticks(1) || current == nil else { break }
            if let previous = current, sample.presentationTimeStamp > previous.presentationTimeStamp {
                interval = sample.presentationTimeStamp - previous.presentationTimeStamp
            }
            current = sample
            next = nil
        }
        guard let current, case .pixelBuffer(let buffer) = current.content,
              current.presentationTimeStamp <= target + .frame(1) else { throw FilmError.invalidFrame }
        if ended {
            // Decompressed H.264 samples may have invalid duration even with a
            // valid final PTS. Bound the tail by both the edit and last cadence.
            let span = current.duration.isNumeric && current.duration > .zero ? current.duration : interval
            guard reader.status == .completed, target < reader.timeRange.end,
                  target < current.presentationTimeStamp + span else { throw FilmError.invalidFrame }
        }
        return autoreleasepool {
            buffer.withUnsafeBuffer { CIImage(cvPixelBuffer: $0) }
                .mappedForPrint(hdr: hdr).transformed(by: transform)
        }
    }
}
