import AVFoundation
import Foundation
import MediaEngine
import Testing
import Vision
@testable import AgentHarness

@Suite struct LocalDirectorTests {
    private func shot(_ score: Int, people: Bool = false, hash: UInt64 = 0) -> Moment {
        Moment(peak: 1.5, duration: 3, cover: nil, protectedArea: nil, hasAudio: false,
               score: score, people: people, brightness: 128, fingerprint: hash)
    }

    @Test func allLayoutsKeepSafeDistinctIndicesAndStoryOrder() throws {
        let subjects = [shot(7500), shot(8000, people: true, hash: 0x5555555555555555), shot(7500, hash: .max)]
        let result = try Direction(shots: subjects)
        #expect(result.indices(for: .best) == [1])
        #expect(result.indices(for: .triptych) == [0, 1, 2])
        #expect(result.indices(for: .hero) == [1, 0, 2])
        #expect(result.indices(for: .contact) == [0, 1, 2])
        for count in Journey.size {
            let shots = Array(repeating: shot(7500), count: count)
            let first = try Direction(shots: shots)
            let second = try Direction(shots: shots)
            for layout in PrintLayout.allCases {
                let indices = first.indices(for: layout)
                #expect(indices == second.indices(for: layout))
                #expect(layout.slots.contains(indices.count))
                #expect(Set(indices).count == indices.count)
                #expect(indices.allSatisfy { shots.indices.contains($0) })
            }
            #expect(first.indices(for: .best) == [0])
            #expect(first.indices(for: .contact) == Array(0..<min(count, 6)))
        }
    }

    private func portrait(_ score: Int, hash: UInt64) -> Moment {
        Moment(peak: 1.2, duration: 2.4, cover: 1.2, protectedArea: SubjectProtection.canvas,
               hasAudio: true, score: score, prefersPortrait: true, people: true,
               brightness: 128, fingerprint: hash)
    }

    @Test func heroGivesTheProtectedLeadAPortraitSlot() throws {
        let shots = [shot(7300), portrait(6716, hash: 0x5555555555555555),
                     shot(6320, hash: 0xaaaaaaaaaaaaaaaa), shot(7132, hash: .max),
                     shot(6740, hash: 0x3333333333333333), shot(5032, hash: 0xf0f0f0f0f0f0f0f0)]
        let direction = try Direction(shots: shots)
        #expect(direction.indices(for: .triptych) == [0, 1, 3])
        let order = Dictionary(uniqueKeysWithValues: PrintLayout.allCases.map { ($0, direction.indices(for: $0)) })
        var session = try PrintSession(order: order, count: shots.count)
        session.select(.hero)
        let hero = session.current.indices
        #expect(hero == [2, 1, 4])
        #expect(!direction.shots[hero[0]].hasAudio)
        #expect(direction.shots[hero[1]].protectedArea == SubjectProtection.canvas)
        #expect(direction.indices(for: .best) == [0])
        #expect(direction.indices(for: .contact) == Array(shots.indices))
    }

    @Test func heroFavorsAMuchStrongerOpeningOverReversingTheStory() throws {
        let shots = [shot(9000), portrait(8000, hash: 0x5555555555555555), shot(6100, hash: .max)]
        let direction = try Direction(shots: shots)
        #expect(direction.indices(for: .hero) == [0, 1, 2])
    }

    @Test func heroUsesTheOnlyFittingSceneOrKeepsTheOriginalLead() throws {
        let first = portrait(7500, hash: 0)
        let lead = portrait(8000, hash: 0x5555555555555555)
        let last = portrait(7500, hash: .max)
        let opening = try Direction(shots: [shot(7500), lead, last])
        #expect(opening.indices(for: .hero) == [0, 1, 2])
        let closing = try Direction(shots: [first, lead, shot(7500, hash: .max)])
        #expect(closing.indices(for: .hero) == [2, 1, 0])
        let portraits = try Direction(shots: [first, lead, last])
        #expect(portraits.indices(for: .hero) == [1, 0, 2])
        let group = try Direction(shots: [shot(7500, people: true), lead, shot(7500, people: true, hash: .max)])
        #expect(group.indices(for: .hero) == [1, 0, 2])
    }

    @Test func nearDuplicatesDoNotCrowdOutAnotherScene() throws {
        let shots = [shot(8200), shot(8150, hash: 1), shot(8000, people: true, hash: .max),
                     shot(7950, hash: 0x5555555555555555)]
        let direction = try Direction(shots: shots)
        #expect(direction.indices(for: .triptych) == [0, 2, 3])
        #expect(direction.indices(for: .best) == [0])
        #expect(direction.alternatives(for: 0) == [1])
        #expect(direction.alternatives(for: 2).isEmpty)
        #expect(direction.alternatives(for: Int.min).isEmpty)
    }

    @Test func aSceneKeepsItsOriginalRepresentativeWhenMatchesAreNotTransitive() throws {
        let shots = [shot(8_300), shot(8_200, hash: 0x3ff), shot(8_100, hash: 0xffc00),
                     shot(8_000, hash: .max)]
        let direction = try Direction(shots: shots)
        var displayed = 0
        for expected in [1, 2, 0, 1, 2, 0, 1, 2, 0, 1] {
            displayed = try #require(direction.alternatives(for: displayed).first)
            #expect(displayed == expected)
        }
        #expect(direction.alternatives(for: 3).isEmpty)
    }

    @Test func repeatedSwapsCycleEverySimilarShotInRankOrder() throws {
        // 3 → 0 → 2 → 3. Unrelated shot 1 ranks second globally.
        let shots = [shot(8_800, hash: 1), shot(8_900, hash: .max),
                     shot(8_700, hash: 3), shot(9_000)]
        let direction = try Direction(shots: shots)
        let order = Dictionary(uniqueKeysWithValues: PrintLayout.allCases.map { ($0, direction.indices(for: $0)) })
        var session = try PrintSession(order: order, count: shots.count)
        session.select(.best)
        #expect(session.current.indices == [3])
        for next in [0, 2, 3, 0, 2, 3] {
            let current = try #require(session.current.indices.first)
            let alternatives = direction.alternatives(for: current)
            #expect(Set(alternatives) == Set([0, 2, 3]).subtracting([current]))
            let changed = session.replace(slot: 0, alternatives: alternatives)
            #expect(changed)
            #expect(session.current.indices == [next])
        }
    }

    @Test func savedStateIncludesTheAutomaticMomentAndActualFraming() throws {
        let first = try Direction(shots: [shot(8500), shot(7600), shot(7500)])
        let order = Dictionary(uniqueKeysWithValues: PrintLayout.allCases.map { ($0, first.indices(for: $0)) })
        var session = try PrintSession(order: order, count: 3)
        session.select(.best)
        let edit = session.current
        let recipe = try #require(PrintRecipe(edit, in: first))
        let restored = try JSONDecoder().decode(PrintRecipe.self, from: JSONEncoder().encode(recipe))
        #expect(restored == recipe)
        let panels = [CGRect(x: 0, y: 0, width: 1080, height: 1920)]
        let adjusted = try #require(PrintRecipe(edit, in: first, adjustedPanels: panels))
        #expect(adjusted != recipe)
        session.setMood(.analog)
        session.toggleMute()
        let graded = try #require(PrintRecipe(session.current, in: first))
        #expect(graded != recipe)
        #expect(graded.matchesFraming(of: recipe))
        #expect(!graded.matchesFraming(of: adjusted))
        session.setPeak(1.6, slot: 0, duration: 3)
        let retimed = try #require(PrintRecipe(session.current, in: first))
        #expect(!retimed.matchesFraming(of: recipe))
        let encoded = try JSONEncoder().encode(adjusted)
        #expect(try JSONDecoder().decode(PrintRecipe.self, from: encoded) == adjusted)
        var prior = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(recipe)) as? [String: Any])
        prior["recipeVersion"] = 2
        let old = try JSONDecoder().decode(PrintRecipe.self, from: JSONSerialization.data(withJSONObject: prior))
        #expect(old != recipe)
        for (peak, area) in [(1.2, nil as CGRect?), (1.5, SubjectProtection.canvas)] {
            let changed = Moment(peak: peak, duration: 3, cover: nil, protectedArea: area,
                                 hasAudio: false, score: 8500, people: false, brightness: 128, fingerprint: 0)
            let recomputed = try Direction(shots: [changed, shot(7600), shot(7500)])
            #expect(PrintRecipe(edit, in: recomputed) != restored)
        }
    }

    @Test func verifierRejectsUnrenderableMoments() throws {
        let a = shot(7500)
        let b = shot(7400)
        let unsafe = Moment(peak: 1.5, duration: 3, cover: nil,
                            protectedArea: CGRect(x: 0.95, y: 0.1, width: 0.3, height: 0.2),
                            hasAudio: true, score: 9000, people: true, brightness: 120, fingerprint: 0)
        let early = Moment(peak: 0.2, duration: 3, cover: nil, protectedArea: nil, hasAudio: false,
                           score: 9000, people: false, brightness: 120, fingerprint: 0)
        #expect(throws: ProposalFailure.unsafeCrop) { try Direction(shots: [a, b, unsafe]) }
        #expect(throws: ProposalFailure.unsupportedMotion) { try Direction(shots: [early, a, b]) }
    }

    @Test func invalidInputFailsBeforeDecoding() async throws {
        let director = LocalDirector()
        let pair = try LivePair(still: URL(fileURLWithPath: "/invalid.jpg"),
                                movie: URL(fileURLWithPath: "/invalid.mov"), identifier: "synthetic")
        await #expect(throws: ImportFailure.count(2)) {
            _ = try await director.develop([pair, pair]) { _ in }
        }
        await #expect(throws: ImportFailure.duplicate) {
            _ = try await director.develop([pair, pair, pair]) { _ in }
        }
        #expect(throws: ImportFailure.count(31)) {
            try Direction(shots: Array(repeating: shot(100), count: 31))
        }
    }

    @Test func cancellationAndDeadlinePrecedeFileAccess() async throws {
        let id = try #require(ShotID(1))
        let director = LocalDirector()
        await #expect(throws: DirectionFailure.timedOut) {
            try await director.inspect(URL(fileURLWithPath: "/invalid.mov"), shot: id, deadline: .now)
        }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await director.develop([]) { _ in }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func broadOffCenterAttentionRefinesOnlyToADistinctObjectAtTheSameEdge() throws {
        let broad = CGRect(x: 0.1, y: 0.04, width: 0.8, height: 0.6)
        let edge = try #require(LocalDirector.EdgeFocus(broad, portrait: true))
        let close = CGRect(x: 0.25, y: 0.05, width: 0.25, height: 0.2)
        #expect(edge.accepts(close, confidence: 0.5))
        #expect(!edge.accepts(close, confidence: 0.1))
        #expect(!edge.accepts(broad, confidence: 1))
        #expect(!edge.accepts(close.offsetBy(dx: 0, dy: 0.3), confidence: 1))
        #expect(!edge.accepts(close.offsetBy(dx: -0.25, dy: 0), confidence: 1))
        #expect(LocalDirector.EdgeFocus(close, portrait: true) == nil)
        #expect(LocalDirector.EdgeFocus(broad.offsetBy(dx: 0, dy: 0.16), portrait: true) == nil)
        #expect(LocalDirector.EdgeFocus(SubjectProtection.canvas, portrait: true) == nil)
        let right = try #require(LocalDirector.EdgeFocus(
            CGRect(x: 0.36, y: 0.15, width: 0.6, height: 0.7), portrait: false
        ))
        #expect(right.accepts(CGRect(x: 0.75, y: 0.4, width: 0.2, height: 0.3), confidence: 0.6))
    }

    #if os(macOS)
    private func flatFrame() throws -> CGImage {
        let bitmap = try #require(CGContext(data: nil, width: 216, height: 384, bitsPerComponent: 8,
                                            bytesPerRow: 216 * 4, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        bitmap.setFillColor(gray: 0.5, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: 216, height: 384))
        return try #require(bitmap.makeImage())
    }

    @Test func simulatorFallbackPinsBothSaliencyRequestsToSupportedCPUStages() async throws {
        let sample = try flatFrame()
        func check<R: ImageProcessingRequest>(_ request: R) async throws where R.Result == SaliencyImageObservation {
            let canRun = request.supportedComputeStageDevices
            let supported = canRun[.main] != nil && canRun.values.allSatisfy { devices in
                devices.contains { device in
                    if case .cpu = device { return true }
                    return false
                }
            }
            let fallback = LocalDirector.cpuSaliency(request)
            #expect((fallback != nil) == supported)
            guard let fallback else { return }
            for stage in canRun.keys {
                guard case .cpu? = fallback.computeDevice(for: stage) else {
                    Issue.record("Vision must use the CPU for every reported stage")
                    return
                }
            }
            let observation = try await fallback.perform(on: sample)
            #expect(observation.heatMap.size.width > 0)
        }
        try await check(GenerateAttentionBasedSaliencyImageRequest())
        try await check(GenerateObjectnessBasedSaliencyImageRequest())
    }

    @Test func simulatorFallbackRequiresBothCPURequestsAndHonorsCancellation() async throws {
        let sample = try flatFrame()
        let result = try await SubjectProtection.retryOnCPU(sample)
        #expect(result.expression == nil)
        #expect(!result.people)
        if let (faces, bodies) = SubjectProtection.cpuRequests() {
            guard case .cpu? = faces.computeDevice(for: .main),
                  case .cpu? = bodies.computeDevice(for: .main) else {
                Issue.record("Both detectors must use the CPU")
                return
            }
            #expect(!bodies.upperBodyOnly)
            #expect(result.bounds == nil)
        } else {
            #expect(result.bounds == SubjectProtection.canvas)
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await SubjectProtection.retryOnCPU(sample)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
    }
    #endif

    @Test func faceProtectionHasHeadroomAndClipsToImage() {
        let left = SubjectProtection.face(CGRect(x: 0.01, y: 0.25, width: 0.1, height: 0.5))
        #expect(left.minX == 0)
        #expect(abs(left.maxX - 0.122) < 0.0001)
        #expect(abs(left.minY - 0.15) < 0.0001)
        #expect(abs(left.maxY - 0.81) < 0.0001)
        let right = SubjectProtection.face(CGRect(x: 0.90, y: 0.85, width: 0.1, height: 0.15))
        #expect(left.union(right).maxX == 1)
        #expect(right.minY == 0)
    }
}

extension LocalDirectorTests {
    @Test(arguments: [true, false])
    func picksRealDetailedFrameWithRoomForMotion(withMarker: Bool) async throws {
        let movie = movieURL()
        defer { try? FileManager.default.removeItem(at: movie) }
        try await writeMovie(movie, withMarker: withMarker)
        let id = try #require(ShotID(1))
        let picked = try await LocalDirector().inspect(movie, shot: id)
        #expect((1.6..<1.9).contains(picked.peak))
        #expect((0...10_000).contains(picked.score))
        #expect(!picked.hasAudio)
        #expect(picked.cover == (withMarker ? 1.3 : nil))
        #expect(abs(picked.duration - 3) < 0.01)
    }

    @Test func manualFrameRespectsTrackRelativeTimestamps() async throws {
        let movie = movieURL()
        defer { try? FileManager.default.removeItem(at: movie) }
        // The first sample is at 0.5 s. The detailed frames sit at asset times
        // 2.1...2.3 s, regardless of whether the track includes the empty edit.
        try await writeMovie(movie, withMarker: false, offset: 5)
        let track = try #require(try await AVURLAsset(url: movie).loadTracks(withMediaType: .video).first)
        let range = try await track.load(.timeRange)
        let scale = CMTimeScale(Timeline.timeScale)
        let detail = CMTime(seconds: 2.2 - range.start.seconds, preferredTimescale: scale)
        let flat = CMTime(seconds: 1, preferredTimescale: scale)
        let first = try await LocalDirector.manualFrame(movie, at: flat)
        let second = try await LocalDirector.manualFrame(movie, at: detail)
        #expect(try FrameFeatures(first).detail < FrameFeatures(second).detail)
    }

    @Test func handPickedMomentKeepsNewSubjectsAlongsideTheOriginalGroup() throws {
        let first = CGRect(x: 0.1, y: 0.2, width: 0.2, height: 0.5)
        let edge = CGRect(x: 0.82, y: 0.15, width: 0.17, height: 0.75)
        let human = Moment(peak: 1.2, duration: 2.4, cover: nil, protectedArea: first,
                           hasAudio: true, score: 8900, people: true, brightness: 128, fingerprint: 0)
        let direction = try Direction(shots: [human, shot(7400), shot(7500)])
        let changed = direction.applyingFocus([(0, nil, edge), (1, first, edge)])
        #expect(changed.shots[0].protectedArea == first.union(edge))
        #expect(changed.shots[1].protectedArea == edge)
        #expect(changed.shots[1].focalArea == nil)
        #expect(changed.applyingFocus([]).shots[0].protectedArea == first)
        #expect(changed.applyingFocus([]).shots[1].protectedArea == nil)
    }

    @Test func reframingUpdatesOnlyManualFocusAndRestoresOnUndo() async throws {
        let movie = movieURL()
        defer { try? FileManager.default.removeItem(at: movie) }
        try await writeMovie(movie, withMarker: false)
        let pairs = try (0..<3).map { i in
            try LivePair(still: movie.appendingPathExtension("jpg"),
                         movie: i == 2 ? movie : movie.appendingPathExtension("absent"),
                         identifier: String(i))
        }
        var original = shot(8900, hash: .max)
        let stale = CGRect(x: 0.22, y: 0.16, width: 0.19, height: 0.2)
        original.focalArea = stale
        let inputs = [portrait(8000, hash: 0), shot(7200, hash: 0x5555555555555555), original]
        let direction = try Direction(shots: inputs)
        let order = Dictionary(uniqueKeysWithValues: PrintLayout.allCases.map { ($0, direction.indices(for: $0)) })
        var session = try PrintSession(order: order, count: inputs.count)
        session.select(.contact)
        // A protected frame and an untouched frame must not trigger any decode.
        session.setPeak(1, slot: 0, duration: 2.4)
        session.setPeak(1, slot: 2, duration: 3)
        let director = LocalDirector()
        let adjusted = try await director.reframed(direction, for: session.current, pairs: pairs)
        #expect(adjusted.shots[2].focalArea != stale)
        #expect(direction.shots[2].focalArea == stale)
        #expect(adjusted.shots[0].protectedArea == SubjectProtection.canvas)
        #expect(adjusted.shots.map(\.prefersPortrait) == inputs.map(\.prefersPortrait))
        #expect(adjusted.shots.map(\.score) == inputs.map(\.score))
        #expect(adjusted.shots.map(\.peak) == inputs.map(\.peak))
        #expect(PrintRecipe(session.current, in: adjusted) != PrintRecipe(session.current, in: direction))
        for layout in PrintLayout.allCases {
            #expect(adjusted.indices(for: layout) == direction.indices(for: layout))
        }
        var undo = session
        undo.undo()
        let restored = try await director.reframed(adjusted, for: undo.current, pairs: pairs)
        #expect(restored.shots[2].focalArea == stale)

        // Without the source, only the original movie and tick can hit.
        try FileManager.default.removeItem(at: movie)
        session.setMood(.analog)
        session.setPeak(1.000001, slot: 2, duration: 3)
        let repeated = try await director.reframed(direction, for: session.current, pairs: pairs)
        #expect(repeated.shots[2].focalArea == adjusted.shots[2].focalArea)
        let edit = session.current
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await director.reframed(direction, for: edit, pairs: pairs)
        }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        await #expect(throws: (any Error).self) {
            try await director.reframed(direction, for: edit, pairs: Array(pairs.reversed()))
        }
        session.setPeak(1.1, slot: 2, duration: 3)
        await #expect(throws: (any Error).self) {
            try await director.reframed(direction, for: session.current, pairs: pairs)
        }
        await director.clearFocusCache()
        await #expect(throws: (any Error).self) {
            try await director.reframed(direction, for: edit, pairs: pairs)
        }
    }

    private func movieURL() -> URL {
        let root = ProcessInfo.processInfo.environment["DEV_ARTIFACT_DIR"].map { URL(fileURLWithPath: $0) }
        return (root ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
    }

    private func writeMovie(_ movie: URL, withMarker: Bool, offset: Int64 = 0) async throws {
        let size = 192
        let writer = try AVAssetWriter(outputURL: movie, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: size, AVVideoHeightKey: size
        ])
        let attributes = CVPixelBufferCreationAttributes(
            pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA), size: .init(width: size, height: size)
        )
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
        let key = "mdta/com.apple.quicktime.still-image-time"
        var metadata: AVAssetWriterInput.MetadataReceiver?
        if withMarker {
            let spec = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: key,
                        kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String:
                            kCMMetadataBaseDataType_SInt8 as String]
            var format: CMMetadataFormatDescription?
            let status = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
                allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
                metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &format
            )
            try #require(status == noErr && format != nil)
            let track = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil,
                                           sourceFormatHint: format)
            metadata = writer.inputMetadataReceiver(for: track)
        }
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        if let metadata {
            let item = AVMutableMetadataItem()
            item.identifier = AVMetadataIdentifier(rawValue: key)
            item.dataType = kCMMetadataBaseDataType_SInt8 as String
            item.value = NSNumber(value: Int8(-1))
            let range = CMTimeRange(start: CMTime(value: offset + 13, timescale: 10),
                                    duration: CMTime(value: 1, timescale: 10))
            try await metadata.append(AVTimedMetadataGroup(items: [item], timeRange: range))
            metadata.finish()
        }
        for n in 0..<30 {
            var pixels = try CVMutablePixelBuffer(attributes)
            pixels.accessUnsafeMutableRawPlaneBytes { planes in
                let bytes = planes[0].bytes
                let stride = planes[0].properties.bytesPerRow
                for y in 0..<size {
                    for x in 0..<size {
                        let offset = y * stride + x * 4
                        let stripe = (x / 8 + y / 8).isMultiple(of: 2)
                        let value: UInt8 = (16...18).contains(n) ? (stripe ? 60 : 200) : 128
                        for c in 0...2 { bytes[offset + c] = value }
                        bytes[offset + 3] = 255
                    }
                }
            }
            try await receiver.append(CVReadOnlyPixelBuffer(pixels), with: CMTime(value: offset + Int64(n), timescale: 10))
        }
        receiver.finish()
        writer.endSession(atSourceTime: CMTime(value: offset + 30, timescale: 10))
        await writer.finishWriting()
        try #require(writer.status == .completed)
    }
}
