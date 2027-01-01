import AVFoundation
import CoreImage
import MediaEngine

public actor DarkroomRenderer {
    private lazy var lab = FilmLab()
    private var printing = false
    private struct Key: Hashable {
        let file: URL
        let time: Double
    }
    private var lastProof: [Key: CIImage] = [:]
    private var revision = UUID()

    public init() {}

    /// Discard leased thumbnails on backgrounding and when closing the roll.
    public func clearPreview() {
        revision = UUID()
        lastProof.removeAll()
        lab.context.clearCaches()
    }

    /// No audio access or file creation while scrubbing. The source image is
    /// the requested movie frame, not the potentially different camera JPEG.
    public func preview(layout: PrintLayout, exposures: [Exposure], mood: Mood) async throws -> CGImage {
        try await preview(PrintComposition(layout: layout, exposures: exposures), mood: mood)
    }

    public func preview(_ plan: PrintComposition, mood: Mood) async throws -> CGImage {
        let frames = plan.frames, exposures = plan.exposures
        guard !frames.isEmpty else { throw FilmError.invalidPlan }
        // Reuse only the current proof's movie frames across dial movements.
        // The cache cannot outlive an explicit clear even if decoding is in flight.
        let request = UUID()
        revision = request
        var cache: [Key: CIImage] = [:]
        var images: [CIImage] = []
        for exposure in exposures {
            try checkResources()
            let key = Key(file: exposure.pair.movie, time: exposure.peak)
            let image: CIImage
            if let previous = lastProof[key] ?? cache[key] {
                image = previous
            } else {
                let clip = try await SourceClip(exposure)
                image = try await clip.thumbnail(maximum: 1280)
            }
            guard revision == request else { throw CancellationError() }
            cache[key] = image
            images.append(image)
        }
        try checkResources()
        lastProof = cache
        let print = try lab.image(images, frames: frames, exposures: exposures, mood: mood, process: plan.process,
                                  phase: 0, halo: true, scale: 0.5)
        return try snapshot(print)
    }

    /// Uncropped local proxy for a gesture. Only the final proof gets canvas grain.
    public func proxy(_ exposure: Exposure, mood: Mood, process: FilmProcess) async throws -> CGImage {
        try checkResources()
        let request = revision
        let key = Key(file: exposure.pair.movie, time: exposure.peak)
        let image: CIImage
        if let cached = lastProof[key] {
            image = cached
        } else {
            let clip = try await SourceClip(exposure)
            image = try await clip.thumbnail(maximum: 960)
        }
        try checkResources()
        guard revision == request else { throw CancellationError() }
        return try snapshot(lab.grade(image, tile: exposure.grade, mood: mood, process: process,
                                      glow: true, scale: 0.5).cropped(to: image.extent))
    }

    public func strip(_ frames: [CGImage], grade: TileGrade, mood: Mood, process: FilmProcess) throws -> [CGImage] {
        if mood == .automatic && grade == .identity { return frames }
        return try frames.map { frame in
            try checkResources()
            let raw = CIImage(cgImage: frame)
            return try snapshot(lab.grade(raw, tile: grade, mood: mood, process: process,
                                          glow: true, scale: 0.16).cropped(to: raw.extent))
        }
    }

    /// The caller supplies a private, protected staging directory. A new pair
    /// is published only after structural readback. Caller owns both files.
    public func render(layout: PrintLayout, exposures: [Exposure], mood: Mood,
                       audioIndex: Int?, directory: URL,
                       progress: @Sendable (Double) -> Void) async throws -> LivePair {
        try await render(PrintComposition(layout: layout, exposures: exposures), mood: mood,
                         audioIndex: audioIndex, directory: directory, progress: progress)
    }

    public func render(_ plan: PrintComposition, mood: Mood, audioIndex: Int?, directory: URL,
                       onRetry: @Sendable () -> Void = {},
                       progress: @Sendable (Double) -> Void) async throws -> LivePair {
        guard !plan.frames.isEmpty, directory.isFileURL,
              audioIndex.map(plan.exposures.indices.contains) ?? true else { throw FilmError.invalidPlan }
        // The actor can be reentered between AV calls. Never overlap encoders
        // when a newer revision arrives before cancellation finishes.
        let deadline = ContinuousClock.now.advanced(by: .seconds(90))
        while printing {
            guard .now < deadline else { throw FilmError.timedOut }
            try await Task.sleep(for: .milliseconds(15))
        }
        printing = true
        defer { printing = false }
        return try await RenderRecovery.run { reduced in
            if reduced {
                onRetry()
                clearPreview()
                lab = FilmLab()
            }
            return try await renderAttempt(plan, mood: mood, audioIndex: audioIndex, directory: directory,
                                           deadline: deadline, reduced: reduced, progress: progress)
        }
    }

    private func renderAttempt(_ plan: PrintComposition, mood: Mood, audioIndex: Int?, directory: URL,
                               deadline: ContinuousClock.Instant, reduced: Bool,
                               progress: @Sendable (Double) -> Void) async throws -> LivePair {
        let frames = plan.frames, exposures = plan.exposures, layout = plan.layout
        try checkResources()
        guard .now < deadline else { throw FilmError.timedOut }
        let id = UUID().uuidString
        let pair = try LivePair(still: directory.appending(path: id + ".jpg"),
                                movie: directory.appending(path: id + ".mov"), identifier: id)
        var completed = false
        defer {
            if !completed {
                try? FileManager.default.removeItem(at: pair.still)
                try? FileManager.default.removeItem(at: pair.movie)
            }
        }
        var clips: [SourceClip] = []
        for input in exposures {
            try checkResources()
            clips.append(try await SourceClip(input))
        }
        let window = try FrameWindow(lengths: clips.map(\.length), peaks: clips.map(\.peak))
        let duration = CMTime.frame(window.count)
        let cover = CMTime.frame(window.cover)
        let edits = clips.indices.map { i in
            CMTimeRange(start: clips[i].range.start + .ticks(window.starts[i]), duration: duration)
        }
        let sound: Soundtrack?
        if let audioIndex {
            sound = try await Soundtrack(clip: clips[audioIndex], edit: edits[audioIndex])
        } else {
            sound = nil
        }

        let moving = clips.indices.filter { layout != .contact || $0 == (audioIndex ?? 0) }
        let load = RenderLoad(bytesPerFrame: moving.reduce(0) { $0 + clips[$1].frameBytes }, reduced: reduced)
        if !load.streaming { clearPreview() }
        var readers: [Int: ExposureReader] = [:]
        defer { for reader in readers.values { reader.cancel() } }
        var stills = Array(repeating: CIImage.empty(), count: clips.count)
        for i in clips.indices {
            try checkResources()
            if !moving.contains(i) {
                stills[i] = try await clips[i].thumbnail(maximum: 1440)
            } else if load.streaming {
                readers[i] = try ExposureReader(clip: clips[i], start: edits[i].start, duration: duration)
            }
        }
        let writer = try PrintWriter(pair: pair, sound: sound)
        defer { writer.cancel() }
        try writer.start(cover: cover)
        // Only the decoder schedule changes. Both paths use the same original
        // pixels, frame clock, color graph, audio samples and one continuous MOV.
        for batch in load.windows(count: window.count) {
            var decoded: [Int: [CIImage]] = [:]
            if !load.streaming {
                for i in moving {
                    try checkResources()
                    guard .now < deadline else { throw FilmError.timedOut }
                    decoded[i] = try await ExposureReader.read(batch, clip: clips[i], start: edits[i].start)
                }
            }
            for frame in batch {
                try checkResources()
                guard .now < deadline else { throw FilmError.timedOut }
                let time = CMTime.frame(frame)
                var images = stills
                for i in moving {
                    if let reader = readers[i] {
                        images[i] = try await reader.image(at: time)
                    } else if let samples = decoded[i] {
                        images[i] = samples[frame - batch.lowerBound]
                    } else {
                        throw FilmError.invalidPlan
                    }
                }
                try checkResources()
                let frameImage = try autoreleasepool {
                    let image = try lab.image(images, frames: frames, exposures: exposures, mood: mood,
                                              process: plan.process, phase: frame - window.cover, halo: true)
                    if frame == window.cover {
                        try LiveMetadata.writeStill(snapshot(image), to: pair)
                    }
                    return image
                }
                let buffer = try writer.develop(frameImage, using: lab)
                try await writer.append(buffer, time: time)
                progress(Double(frame + 1) / Double(window.count) * 0.95)
            }
        }
        try Task.checkCancellation()
        try await writer.finish(duration: duration)
        try Task.checkCancellation()
        try await LiveMetadata.verify(pair, cover: cover, duration: duration, sound: sound != nil)
        try Task.checkCancellation()
        completed = true
        progress(1)
        return pair
    }

    private func checkResources() throws {
        try Task.checkCancellation()
        guard ProcessInfo.processInfo.thermalState != .critical else { throw FilmError.coolingDown }
    }

    private func snapshot(_ image: CIImage) throws -> CGImage {
        guard let output = lab.context.createCGImage(image, from: image.extent, format: .RGBA8,
                                                     colorSpace: FilmLab.paper) else {
            throw FilmError.invalidFrame
        }
        return output
    }
}
