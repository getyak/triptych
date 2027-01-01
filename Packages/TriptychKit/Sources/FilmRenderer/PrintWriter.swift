import AVFoundation
import CoreImage
import MediaEngine

/// One owner for the writer and all inputs. Each pump offers both tracks work
/// before yielding, so a full input cannot strand its peer. No unbounded queue.
final class PrintWriter {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput.PixelBufferReceiver
    private let markers: AVAssetWriterInput.MetadataReceiver
    private let audio: AVAssetWriterInput.SampleBufferReceiver?
    private let soundtrack: [Soundtrack.Sample]
    private var position = 0
    private let deadline = ContinuousClock.now.advanced(by: .seconds(90))

    init(pair: LivePair, sound: Soundtrack?) throws {
        let writer = try AVAssetWriter(outputURL: pair.movie, fileType: .mov)
        self.writer = writer
        writer.metadata = [LiveMetadata.identifier(pair.identifier)]
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 1080,
            AVVideoHeightKey: 1920,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 15_000_000,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 30,
                AVVideoAllowFrameReorderingKey: false
            ]
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.mediaTimeScale = CMTimeScale(Timeline.timeScale)
        guard writer.canAdd(input) else { throw FilmError.encodingFailed }
        var attributes = CVPixelBufferCreationAttributes(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                        size: .init(width: 1080, height: 1920))
        attributes.backing = .ioSurface
        video = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
        let metadata = try LiveMetadata.markerInput()
        guard writer.canAdd(metadata) else { throw FilmError.encodingFailed }
        markers = writer.inputMetadataReceiver(for: metadata)
        if let sound {
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: sound.settings)
            guard writer.canAdd(input) else { throw FilmError.encodingFailed }
            audio = writer.inputReceiver(for: input)
            soundtrack = sound.samples
        } else {
            audio = nil
            soundtrack = []
        }
    }

    func start(cover: CMTime) throws {
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        guard try markers.appendImmediately(LiveMetadata.group(cover: cover)) else {
            throw writer.error ?? FilmError.encodingFailed
        }
        markers.finish()
    }

    private func check() throws {
        try Task.checkCancellation()
        guard .now < deadline else { throw FilmError.timedOut }
        guard writer.status == .writing else { throw writer.error ?? FilmError.encodingFailed }
    }

    private func pumpAudio(through limit: CMTime) throws {
        guard let audio else { return }
        while position < soundtrack.count, soundtrack[position].presentationTimeStamp <= limit {
            guard try audio.appendImmediately(soundtrack[position]) else { return }
            position += 1
            if position == soundtrack.count { audio.finish() }
        }
    }

    func develop(_ image: CIImage, using lab: FilmLab) throws -> CVReadOnlyPixelBuffer {
        try check()
        guard let pool = video.pixelBufferPool else { throw writer.error ?? FilmError.encodingFailed }
        let buffer = try pool.makeMutablePixelBuffer()
        buffer.withUnsafeBuffer {
            lab.context.render(image, to: $0, bounds: PrintGeometry.canvas, colorSpace: FilmLab.video)
        }
        return CVReadOnlyPixelBuffer(buffer)
    }

    nonisolated(nonsending) func append(_ frame: CVReadOnlyPixelBuffer, time: CMTime) async throws {
        try check()
        try pumpAudio(through: time + .frame(1))
        while try !video.appendImmediately(frame, with: time) {
            try check()
            try pumpAudio(through: .positiveInfinity)
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    nonisolated(nonsending) func finish(duration: CMTime) async throws {
        video.finish()
        while position < soundtrack.count {
            try check()
            try pumpAudio(through: .positiveInfinity)
            if position < soundtrack.count { try await Task.sleep(for: .milliseconds(2)) }
        }
        writer.endSession(atSourceTime: duration)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? FilmError.encodingFailed }
    }

    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
    }
}
