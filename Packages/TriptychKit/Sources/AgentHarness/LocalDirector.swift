import AVFoundation
import Foundation
import MediaEngine
import Vision

public enum DirectionFailure: Error {
    case coolingDown, timedOut
}

/// A single job visits one video at a time. Frames, Vision observations and
/// camera-motion estimates never leave this process or outlive the clip.
public actor LocalDirector {
    private struct FocusSample {
        let movie: URL
        let ticks: Int64
        let area: CGRect?
        let people: CGRect?
    }
    private struct MotionSample {
        let movie: URL
        let ticks: Int
        let people: CGRect?
    }
    private var motionCache: [MotionSample] = []
    private var focusCache: [FocusSample] = []
    private var focusRevision = UUID()

    public init() {}

    public func clearFocusCache() {
        focusRevision = UUID()
        focusCache.removeAll()
        motionCache.removeAll()
    }

    /// Only an explicit frame adjustment changes the automatic attention crop.
    /// User times are on the same 60 kHz track-relative clock as the renderer.
    public func reframed(_ direction: Direction, for edit: PrintEdit, pairs: [LivePair],
                         checkMotion: Bool = false) async throws -> Direction {
        try Task.checkCancellation()
        guard pairs.count == direction.shots.count,
              edit.layout.slots.contains(edit.indices.count),
              Set(edit.indices).count == edit.indices.count,
              edit.indices.allSatisfy(pairs.indices.contains),
              edit.peaks.keys.allSatisfy(edit.indices.contains) else { throw ImportFailure.unavailable }
        let revision = focusRevision
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        var updates: [(index: Int, focus: CGRect?, people: CGRect?)] = []
        var samples: [FocusSample] = []
        for index in edit.indices {
            let shot = direction.automaticShots[index]
            guard let peak = edit.peaks[index], shot.protectedArea != SubjectProtection.canvas else { continue }
            guard peak.isFinite, peak >= 0.9, peak <= shot.duration - 0.9 else { throw ImportFailure.unavailable }
            let movie = pairs[index].movie
            let time = CMTime(seconds: peak, preferredTimescale: CMTimeScale(Timeline.timeScale))
            let sample: FocusSample
            if let cached = focusCache.first(where: { $0.movie == movie && $0.ticks == time.value }) {
                sample = cached
            } else {
                try Self.check(deadline)
                let image = try await Self.manualFrame(movie, at: time)
                guard focusRevision == revision else { throw CancellationError() }
                try Self.check(deadline)
                // A person can enter the frame between the automatic samples.
                // Never trade their protection for the new point of interest.
                let subjects = try await SubjectProtection.inspect(image)
                guard focusRevision == revision else { throw CancellationError() }
                try Self.check(deadline)
                var area: CGRect?
                if subjects.bounds == nil, shot.protectedArea == nil {
                    area = try await Self.attention(in: image, deadline: deadline)
                    guard focusRevision == revision else { throw CancellationError() }
                }
                sample = FocusSample(movie: movie, ticks: time.value, area: area, people: subjects.bounds)
            }
            samples.append(sample)
            updates.append((index, sample.area, sample.people))
        }

        var motion: [MotionSample] = []
        if checkMotion {
            let scale = CMTimeScale(Timeline.timeScale)
            let lengths = edit.indices.map { index in
                let shot = direction.automaticShots[index]
                return shot.durationTicks ?? Int(CMTime(seconds: shot.duration, preferredTimescale: scale).value)
            }
            let peaks = edit.indices.map { index in
                let peak = edit.peaks[index] ?? direction.automaticShots[index].peak
                return Int(CMTime(seconds: peak, preferredTimescale: scale).value)
            }
            guard let window = MovieWindow(lengths: lengths, peaks: peaks) else {
                throw ImportFailure.unavailable
            }
            for (slot, index) in edit.indices.enumerated() {
                if edit.layout == .contact && slot > 0 { break }
                let shot = direction.automaticShots[index]
                let change = updates.firstIndex { $0.index == index }
                var area = shot.protectedArea ?? .null
                if let change, let manual = updates[change].people { area = area.union(manual) }
                guard area != SubjectProtection.canvas else { continue }
                let highRisk = !area.isNull || (shot.cues.motion?.strength ?? 0) >= 30
                var inspected = shot.inspectedTicks
                if edit.peaks[index] != nil { inspected.insert(peaks[slot]) }
                let times = MotionSafety.samples(start: window.starts[slot], count: window.count,
                                                 inspected: inspected, highRisk: highRisk)
                let checked = try await checkBounds(movie: pairs[index].movie, ticks: times,
                                                    revision: revision, deadline: deadline)
                guard revision == focusRevision else { throw CancellationError() }
                motion.append(contentsOf: checked)
                for sample in checked {
                    if let rect = sample.people { area = area.union(rect) }
                }
                guard !area.isNull else { continue }
                let padded = MotionSafety.padded(area, highRisk: highRisk)
                if let change { updates[change].people = padded }
                else { updates.append((index, nil, padded)) }
            }
        }

        // Publish only a complete, uncancelled batch. Cache two full contact
        // sheets of geometry, including negative results, never media buffers.
        try Task.checkCancellation()
        guard revision == focusRevision else { throw CancellationError() }
        for sample in motion {
            motionCache.removeAll { $0.movie == sample.movie && $0.ticks == sample.ticks }
            motionCache.append(sample)
        }
        let motionCapacity = 12 * 12
        if motionCache.count > motionCapacity { motionCache.removeFirst(motionCache.count - motionCapacity) }
        for sample in samples {
            focusCache.removeAll { $0.movie == sample.movie && $0.ticks == sample.ticks }
            focusCache.append(sample)
        }
        let capacity = 2 * PrintLayout.contact.slots.upperBound
        if focusCache.count > capacity { focusCache.removeFirst(focusCache.count - capacity) }
        return direction.applyingFocus(updates)
    }

    private func checkBounds(movie: URL, ticks: [Int], revision: UUID,
                             deadline: ContinuousClock.Instant) async throws -> [MotionSample] {
        var results = [MotionSample]()
        var missing = [Int]()
        for time in ticks {
            if let cached = motionCache.first(where: { $0.movie == movie && $0.ticks == time }) {
                if cached.people == SubjectProtection.canvas { return [cached] }
                results.append(cached)
            } else {
                missing.append(time)
            }
        }
        guard !missing.isEmpty else { return results }
        try Self.check(deadline)
        let asset = AVURLAsset(url: movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (range, _) = try await Self.videoRange(asset)
        guard revision == focusRevision else { throw CancellationError() }
        let generator = Self.generator(for: asset)
        defer { generator.cancelAllCGImageGeneration() }
        for time in missing {
            try Self.check(deadline)
            let target = range.start + CMTime(value: Int64(time), timescale: CMTimeScale(Timeline.timeScale))
            let people: CGRect?
            do {
                let frame = try await generator.image(at: target)
                guard revision == focusRevision else { throw CancellationError() }
                try Self.check(deadline)
                people = try await SubjectProtection.motionBounds(frame.image)
            } catch {
                try Self.check(deadline)
                guard revision == focusRevision else { throw CancellationError() }
                // A sample that cannot be measured never licenses a tighter crop.
                people = SubjectProtection.canvas
            }
            guard revision == focusRevision else { throw CancellationError() }
            try Self.check(deadline)
            results.append(MotionSample(movie: movie, ticks: time, people: people))
            if people == SubjectProtection.canvas { break }
        }
        return results
    }

    public func develop(_ pairs: [LivePair], progress: @Sendable (Double) -> Void) async throws -> Direction {
        try Task.checkCancellation()
        clearFocusCache()
        guard Journey.size.contains(pairs.count) else { throw ImportFailure.count(pairs.count) }
        guard Set(pairs.map(\.identifier)).count == pairs.count else { throw ImportFailure.duplicate }
        let deadline = ContinuousClock.now.advanced(by: .seconds(90))
        var shots: [Moment] = []
        for (index, pair) in pairs.enumerated() {
            try Task.checkCancellation()
            guard let id = ShotID(index + 1) else { throw ImportFailure.unavailable }
            let result = try await inspect(pair.movie, shot: id, deadline: deadline)
            try Task.checkCancellation()
            shots.append(result)
            progress(Double(shots.count) / Double(pairs.count))
        }
        let direction = try Direction(shots: shots)
        try Task.checkCancellation()
        return direction
    }

    // A soft deadline at decode boundaries. AVFoundation and Vision own
    // individual requests, so no detached task can finish after the job.
    private static func check(_ deadline: ContinuousClock.Instant) throws {
        try Task.checkCancellation()
        guard ProcessInfo.processInfo.thermalState != .critical else { throw DirectionFailure.coolingDown }
        guard ContinuousClock.now < deadline else { throw DirectionFailure.timedOut }
    }

    nonisolated func inspect(
        _ url: URL, shot: ShotID, deadline: ContinuousClock.Instant = .now.advanced(by: .seconds(90))
    ) async throws -> Moment {
        try Self.check(deadline)
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (range, video) = try await Self.videoRange(asset)
        let (natural, transform) = try await video.load(.naturalSize, .preferredTransform)
        try Self.check(deadline)
        let size = CGRect(origin: .zero, size: natural).applying(transform).size
        let hasAudio: Bool
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        if let audio = audioTrack {
            let (enabled, volume, audioRange) = try await audio.load(.isEnabled, .preferredVolume, .timeRange)
            let overlap = range.intersection(audioRange)
            hasAudio = enabled && volume > 0 && overlap.isValid && !overlap.isEmpty
        } else {
            hasAudio = false
        }
        let cover = try? await Self.coverTime(asset: asset, range: range)
        try Self.check(deadline)

        let scale = CMTimeScale(Timeline.timeScale)
        let length = range.duration.seconds
        let center = length / 2
        let preferred = cover ?? center
        // Dense around the feasible cover window. Sample toward both ends as
        // well, so a person moving through the frame influences the whole crop.
        var sampleTimes = [0.05, length * 0.25, preferred, length * 0.75, length - 0.05]
        for step in -3...3 {
            sampleTimes.append(center + Double(step) / 6)
        }
        let times = Set(sampleTimes.map { CMTime(seconds: $0, preferredTimescale: scale).value })
        let generator = Self.generator(for: asset)
        defer { generator.cancelAllCGImageGeneration() }

        var union = CGRect.null
        var portrait = false
        var previous: FrameFeatures?
        var previousTime: Double?
        var movements: [MotionCue.Sample] = []
        var inspectedTicks = Set<Int>()
        var winner: Candidate?
        var selectedFrame: CGImage?
        for ticks in times.sorted() {
            try Self.check(deadline)
            let target = range.start + CMTime(value: ticks, timescale: scale)
            guard target >= range.start && target < range.end else { continue }
            let frame = try await generator.image(at: target)
            try Task.checkCancellation()
            portrait = frame.image.height > frame.image.width
            let subjects = try await SubjectProtection.inspect(frame.image)
            try Self.check(deadline)
            if let bounds = subjects.bounds { union = union.union(bounds) }
            let features = try FrameFeatures(frame.image)
            let relative = frame.actualTime - range.start
            let pts = relative.seconds
            let movement = features.motion(from: previous)
            if pts.isFinite, pts >= 0, pts < length {
                inspectedTicks.insert(Int(relative.convertScale(scale, method: .default).value))
                if let previousTime, let movement, (0.04...0.35).contains(pts - previousTime) {
                    movements.append(.init(time: (previousTime + pts) / 2, measurement: movement))
                }
            }
            previousTime = pts
            previous = features
            let remaining = (range.end - frame.actualTime).seconds
            let margin = min(pts, remaining)
            guard pts.isFinite, margin >= 0.9 else { continue }
            let score = try Candidate(
                shot: shot, features: features, subjects: subjects, movement: movement,
                pts: pts, margin: margin, preferred: preferred
            )
            if score.isPreferred(over: winner) {
                winner = score
                selectedFrame = frame.image
            }
        }
        guard let winner else { throw ImportFailure.unavailable }
        // Attention guides the available crop only when no sample in the
        // selected clip has a protected subject.
        var focalArea: CGRect?
        if union.isNull, let selectedFrame {
            focalArea = try await Self.attention(in: selectedFrame, deadline: deadline)
        }
        // Require support in adjacent measurements around the chosen cover.
        let moving = movements.filter { abs($0.time - winner.pts) < 0.45 }.compactMap { $0.measurement.subject }
        let coherent = moving.filter { box in moving.filter { box.intersects($0) }.count >= 2 }
        let action = coherent.min { $0.width * $0.height < $1.width * $1.height }
        var cues = ShotCues()
        cues.subject = winner.subject ?? focalArea
        cues.motion = MotionCue.strongest(in: movements, peak: winner.pts)
        if let selectedFrame, let color = ColorSample(selectedFrame) {
            cues.warmth = color.warmth
            cues.tint = color.tint
        }
        if let creation = try? await asset.load(.creationDate) {
            cues.captured = try? await creation.load(.dateValue)
        }
        try Self.check(deadline)
        if hasAudio, let audioTrack {
            let center = range.start + CMTime(seconds: winner.pts, preferredTimescale: scale)
            cues.sound = try? await SoundMeter.measure(asset, track: audioTrack, at: center)
        }
        try Self.check(deadline)
        let durationTicks = Int(range.duration.convertScale(scale, method: .roundTowardZero).value)
        var moment = Moment(peak: winner.pts, duration: length, cover: cover,
                      protectedArea: union.isNull ? nil : union, hasAudio: hasAudio,
                      score: winner.score, uprightSize: size, prefersPortrait: portrait && !union.isNull && union.height > 0.5,
                      focalArea: focalArea, people: winner.people, brightness: winner.brightness,
                      fingerprint: winner.fingerprint, cues: cues, durationTicks: durationTicks, inspectedTicks: inspectedTicks)
        moment.actionArea = action
        if let selectedFrame { moment.divided = InteriorRule.likely(in: selectedFrame) }
        return moment
    }

    private static func videoRange(_ asset: AVAsset) async throws -> (CMTimeRange, AVAssetTrack) {
        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw ImportFailure.unavailable
        }
        try Task.checkCancellation()
        let duration = try await asset.load(.duration)
        try Task.checkCancellation()
        let track = try await video.load(.timeRange)
        let range = CMTimeRange(start: .zero, duration: duration).intersection(track)
        guard range.isValid, range.start.isNumeric, range.duration.isNumeric,
              range.duration.seconds >= 1.8 else { throw ImportFailure.unavailable }
        return (range, video)
    }

    private static func generator(for asset: AVAsset) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 384, height: 384)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return generator
    }

    static func manualFrame(_ movie: URL, at time: CMTime) async throws -> CGImage {
        let asset = AVURLAsset(url: movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let (range, _) = try await videoRange(asset)
        try Task.checkCancellation()
        guard time.isNumeric, time >= .zero, time < range.duration else { throw ImportFailure.unavailable }
        let generator = generator(for: asset)
        defer { generator.cancelAllCGImageGeneration() }
        let frame = try await generator.image(at: range.start + time)
        try Task.checkCancellation()
        return frame.image
    }

    private static func attention(in frame: CGImage, deadline: ContinuousClock.Instant) async throws -> CGRect? {
        let attention = try await saliency(GenerateAttentionBasedSaliencyImageRequest(), frame, deadline)
        guard let strongest = attention?.salientObjects.first, strongest.confidence >= 0.4 else { return nil }
        let area = strongest.boundingBox.verticallyFlipped().cgRect.intersection(SubjectProtection.canvas)
        guard !area.isEmpty, area.width * area.height >= 0.035 else { return nil }

        // A long attention box can span multiple objects. Its midpoint can
        // land between them and crop away the smaller subject at the edge.
        if let edge = EdgeFocus(area, portrait: frame.height > frame.width),
           let objects = try await saliency(GenerateObjectnessBasedSaliencyImageRequest(), frame, deadline) {
            for object in objects.salientObjects.sorted(by: { $0.confidence > $1.confidence }) {
                let detail = object.boundingBox.verticallyFlipped().cgRect.intersection(SubjectProtection.canvas)
                if edge.accepts(detail, confidence: object.confidence) { return detail }
            }
        }
        return area
    }

    struct EdgeFocus {
        private let region: CGRect
        private let portrait: Bool
        private let leading: Bool

        init?(_ region: CGRect, portrait: Bool) {
            let near = portrait ? region.minY : region.minX
            let far = 1 - (portrait ? region.maxY : region.maxX)
            guard (portrait ? region.height : region.width) > 0.5,
                  min(near, far) <= 0.1, max(near, far) >= 0.2 else { return nil }
            self.region = region
            self.portrait = portrait
            self.leading = near < far
        }

        func accepts(_ box: CGRect, confidence: Float) -> Bool {
            let size = box.width * box.height
            guard confidence >= 0.3, !box.isEmpty, size >= 0.035 else { return false }
            let overlap = region.intersection(box)
            let near = portrait ? box.minY : box.minX
            let far = 1 - (portrait ? box.maxY : box.maxX)
            return overlap.width * overlap.height >= size * 0.9
                && (portrait ? box.height < region.height / 2 : box.width < region.width / 2)
                && (leading ? near : far) <= 0.1
        }
    }

    private static func saliency<R: ImageProcessingRequest>(
        _ request: R, _ image: CGImage, _ deadline: ContinuousClock.Instant
    ) async throws -> SaliencyImageObservation? where R.Result == SaliencyImageObservation {
        try check(deadline)
        let observation: SaliencyImageObservation?
        do {
            observation = try await request.perform(on: image)
        } catch {
            try check(deadline)
            #if targetEnvironment(simulator)
            guard let cpu = cpuSaliency(request) else { return nil }
            observation = try? await cpu.perform(on: image)
            #else
            return nil
            #endif
        }
        try check(deadline)
        return observation
    }

    #if targetEnvironment(simulator) || os(macOS)
    static func cpuSaliency<R: ImageProcessingRequest>(_ request: R) -> R? where R.Result == SaliencyImageObservation {
        var retry = request
        let stages = request.supportedComputeStageDevices
        guard stages[.main] != nil else { return nil }
        for (stage, devices) in stages {
            guard let cpu = devices.first(where: {
                if case .cpu = $0 { return true }
                return false
            }) else { return nil }
            retry.setComputeDevice(cpu, for: stage)
        }
        return retry
    }
    #endif

    private static func coverTime(asset: AVAsset, range: CMTimeRange) async throws -> Double? {
        let marker = "mdta/com.apple.quicktime.still-image-time"
        let tracks = try await asset.loadTracks(withMediaType: .metadata)
        for track in tracks.prefix(8) {
            try Task.checkCancellation()
            let formats = try await track.load(.formatDescriptions)
            let ids = formats.compactMap { CMMetadataFormatDescriptionGetIdentifiers($0) as? [String] }
            if !ids.isEmpty && !ids.contains(where: { $0.contains(marker) }) { continue }
            let reader = try AVAssetReader(asset: asset)
            defer { if reader.status == .reading { reader.cancelReading() } }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(output) else { continue }
            let provider = reader.outputMetadataProvider(for: output)
            try reader.start()
            for _ in 0..<256 {
                try Task.checkCancellation()
                guard let group = try await provider.next() else { break }
                if group.items.contains(where: { $0.identifier?.rawValue == marker }),
                   group.timeRange.start >= range.start, group.timeRange.start < range.end {
                    return (group.timeRange.start - range.start).seconds
                }
            }
        }
        return nil
    }
}

private struct Candidate {
    let pts: Double
    let distance: Double
    let score: Int
    let people: Bool
    let brightness: Int
    let fingerprint: UInt64
    let subject: CGRect?

    init(shot: ShotID, features: FrameFeatures, subjects: SubjectProtection, movement: FrameFeatures.Movement?,
         pts: Double, margin: Double, preferred: Double) throws {
        let headroom = Int(min(1, margin / 1.2) * 100)
        let balance = subjects.people ? (subjects.bounds.map { Int(100 - 100 * abs($0.midX - 0.5)) } ?? 50) : 50
        let motion = movement.map { ($0.score + headroom) / 2 }
        guard let evidence = Evidence(shot: shot, detail: features.detail, expression: subjects.expression,
                                      composition: balance, exposure: features.exposure, motion: motion,
                                      aesthetics: 50) else { throw ImportFailure.unavailable }
        self.pts = pts
        distance = abs(pts - preferred)
        score = evidence.score
        people = subjects.people
        subject = subjects.people ? subjects.bounds : nil
        brightness = features.brightness
        fingerprint = features.fingerprint
    }

    func isPreferred(over other: Self?) -> Bool {
        guard let other else { return true }
        if score != other.score { return score > other.score }
        if distance != other.distance { return distance < other.distance }
        return pts < other.pts
    }
}
