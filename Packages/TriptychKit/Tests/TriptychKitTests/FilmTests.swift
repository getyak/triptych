import AVFoundation
import CoreImage
import Foundation
import Metal
import MediaEngine
import Testing
@testable import FilmRenderer

struct FilmTests {
    @Test func oppositeManualEndpointsOnNinetyKHzTracksStayPrintable() throws {
        let scale = CMTimeScale(Timeline.timeScale)
        let duration = CMTime(value: 270001, timescale: 90000)
        let length = Int(duration.convertScale(scale, method: .roundTowardZero).value)
        let peaks = [0.9, duration.seconds - 0.9].map { Int(CMTime(seconds: $0, preferredTimescale: scale).value) }
        let window = try FrameWindow(lengths: [length, length], peaks: peaks)
        #expect(window.count == 54)
        #expect(window.cover == 27)
        #expect(window.starts[1] + window.count * FrameWindow.ticks <= length)
    }

    @Test func softLightHasRealBlacksAndNightKeepsWarmHighlights() throws {
        let lab = FilmLab()
        let pair = try LivePair(still: URL(fileURLWithPath: "/test.jpg"),
                                movie: URL(fileURLWithPath: "/test.mov"), identifier: "test")
        let shot = Exposure(pair: pair, peak: 1.5, protectedArea: nil)
        func sample(_ color: CIColor, _ mood: Mood, process: FilmProcess = .refined) throws -> [Int] {
            let source = CIImage(color: color).cropped(to: PrintGeometry.canvas)
            let output = try lab.image([source], frames: [PrintGeometry.canvas], exposures: [shot],
                                       mood: mood, process: process, phase: 0, halo: false)
            var pixel = [UInt8](repeating: 0, count: 4)
            lab.context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 12, y: 50, width: 1, height: 1),
                               format: .RGBA8, colorSpace: FilmLab.paper)
            return pixel.map(Int.init)
        }
        let warm = CIColor(red: 1, green: 0.65, blue: 0.25)
        let oldBlack = try sample(.black, .clear, process: .original)
        let oldSunset = try sample(warm, .night, process: .original)
        #expect((10...13).contains(oldBlack[0]))
        #expect((203...213).contains(oldSunset[0]))
        let black = try sample(.black, .clear)
        #expect(black[0] < 7)
        let sunset = try sample(warm, .night)
        #expect(sunset[0] >= 222)
        #expect(sunset[0] - sunset[1] > 65)
        let mid = try sample(CIColor(red: 0.5, green: 0.5, blue: 0.5), .night)
        #expect(mid[2] > mid[0] + 6)
        #expect(mid[1] > mid[0] && mid[1] < mid[2])
        #expect(black[3] == 255 && sunset[3] == 255)
    }

    @Test func metalAndSoftwareGrainAreIdentical() throws {
        guard let gpu = MTLCreateSystemDefaultDevice() else { return }
        let actual = try #require(Emulsion.metal(gpu))
        let expected = Emulsion.software()
        #expect(actual.count == 2048 * 2048)
        let same = actual == expected
        #expect(same)
    }

    @Test func filmHasStableCoverGrainWithoutARepeatingGrid() throws {
        let lab = FilmLab()
        let flat = CIImage(color: CIColor(red: 0.3, green: 0.3, blue: 0.3)).cropped(to: PrintGeometry.canvas)
        let pair = try LivePair(still: URL(fileURLWithPath: "/sample.jpg"),
                                movie: URL(fileURLWithPath: "/sample.mov"), identifier: "sample")
        let shot = Exposure(pair: pair, peak: 1.5, protectedArea: nil)
        func strip(_ phase: Int) throws -> [UInt8] {
            let image = try lab.image([flat], frames: [PrintGeometry.canvas], exposures: [shot],
                                      mood: .analog, phase: phase, halo: false)
            var output = [UInt8](repeating: 0, count: 1024 * 4)
            lab.context.render(image, toBitmap: &output, rowBytes: output.count,
                               bounds: CGRect(x: 0, y: 128, width: 1024, height: 1),
                               format: .RGBA8, colorSpace: FilmLab.paper)
            return stride(from: 0, to: output.count, by: 4).map { output[$0] }
        }
        let first = try strip(0)
        let second = try strip(1)
        let duplicate = try strip(0)
        #expect(first == duplicate)
        #expect(first != second)
        let delta = zip(first.prefix(512), first.suffix(512)).filter { $0 != $1 }.count
        #expect(delta > 310)
        let average = Double(first.reduce(0) { $0 + Int($1) }) / Double(first.count)
        let deviation = first.reduce(0.0) { $0 + pow(Double($1) - average, 2) } / Double(first.count)
        #expect(deviation > 1 && deviation < 36)
    }

    @Test func visibleSourceTracksAnOffCentreFocusFromTheTop() throws {
        let panel = PrintGeometry.frames(.triptych, count: 3)[2]
        let flower = CGRect(x: 0.42, y: 0.1, width: 0.1, height: 0.05)
        let visible = try PrintGeometry.visibleSource(in: CGSize(width: 540, height: 960),
                                                     panel: panel, protectedArea: nil, focalArea: flower)
        let height = panel.height / 1920
        #expect(abs(visible.minY - (flower.minY - 0.04 * height)) < 1e-9)
        #expect(abs(visible.height - height) < 1e-9)
        #expect(visible.width == 1)
        #expect(visible.contains(flower))
    }

    @Test func visibleSourceCropsLandscapeInAnOffsetPanel() throws {
        let panel = PrintGeometry.frames(.hero, count: 3)[2]
        let source = CGSize(width: 1920, height: 1080)
        let visible = try PrintGeometry.visibleSource(in: source, panel: panel,
                                                     protectedArea: nil, focalArea: nil)
        let width = (panel.width / panel.height) * (source.height / source.width)
        #expect(abs(visible.midX - 0.5) < 1e-9)
        #expect(abs(visible.width - width) < 1e-9)
        #expect(visible.minY == 0 && visible.height == 1)
    }

    @Test func visibleSourceExcludesTheMatteAndProtectsTheWholeGroup() throws {
        let panel = PrintGeometry.frames(.best, count: 1)[0]
        let source = CGSize(width: 1600, height: 900)
        let group = CGRect(x: 0.04, y: 0.3, width: 0.92, height: 0.3)
        let interest = CGRect(x: 0, y: 0.1, width: 0.06, height: 0.1)
        let visible = try PrintGeometry.visibleSource(in: source, panel: panel,
                                                     protectedArea: group, focalArea: interest)
        #expect(visible == CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    @Test func visibleSourceRejectsInvalidInputs() {
        let source = CGSize(width: 540, height: 960)
        let panel = PrintGeometry.frames(.triptych, count: 3)[0]
        let outside = CGRect(x: 0.8, y: 0.1, width: 0.5, height: 0.4)
        for size in [CGSize.zero, CGSize(width: -10, height: 960), CGSize(width: 540, height: CGFloat.nan)] {
            #expect(throws: FilmError.invalidFrame) {
                try PrintGeometry.visibleSource(in: size, panel: panel, protectedArea: nil, focalArea: nil)
            }
        }
        for box in [CGRect.zero, .infinite, .null, panel.offsetBy(dx: -1, dy: 0)] {
            #expect(throws: FilmError.invalidFrame) {
                try PrintGeometry.visibleSource(in: source, panel: box, protectedArea: nil, focalArea: nil)
            }
        }
        #expect(throws: FilmError.invalidFrame) {
            try PrintGeometry.visibleSource(in: source, panel: panel, protectedArea: outside, focalArea: nil)
        }
        #expect(throws: FilmError.invalidFrame) {
            try PrintGeometry.visibleSource(in: source, panel: panel, protectedArea: nil, focalArea: outside)
        }
    }

    @Test func attentionRetainsAFlowerNearTheTopWithoutIntroducingBorders() throws {
        let source = CGRect(x: 0, y: 0, width: 540, height: 960)
        let slot = CGRect(x: 8, y: 8, width: 522, height: 622)
        let flower = CGRect(x: 0.12, y: 0.02, width: 0.83, height: 0.63)
        let transform = try PrintGeometry.placement(source: source, slot: slot, protectedArea: nil, focalArea: flower)
        let interest = CGRect(x: 64.8, y: 336, width: 448.2, height: 604.8)
        #expect(slot.contains(interest.applying(transform)))
        #expect(source.applying(transform).insetBy(dx: -0.001, dy: -0.001).contains(slot))
        let edge = CGRect(x: 0, y: 0.7, width: 1, height: 0.3)
        let protected = try PrintGeometry.placement(source: source, slot: slot, protectedArea: edge, focalArea: flower)
        #expect(slot.contains(CGRect(x: 0, y: 0, width: 540, height: 288).applying(protected)))
    }

    @Test func portraitCanUseASafeIntermediateZoomWithoutClipping() throws {
        let source = CGRect(x: 0, y: 0, width: 540, height: 960)
        let slot = CGRect(x: 0, y: 0, width: 1080, height: 636)
        let protected = CGRect(x: 0.1, y: 0, width: 0.9, height: 0.45)
        let transform = try PrintGeometry.placement(source: source, slot: slot, protectedArea: protected)
        let person = CGRect(x: 54, y: 528, width: 486, height: 432)
        #expect(slot.contains(person.applying(transform)))
        #expect(source.applying(transform).width > 700)
        #expect(transform.a == transform.d)
        let all = try PrintGeometry.placement(source: source, slot: slot, protectedArea: .init(x: 0, y: 0, width: 1, height: 1))
        #expect(slot.contains(source.applying(all)))
    }

    @Test func portraitPanelsKeepStoryOrderAndFourPixelSeams() {
        let opening = PrintGeometry.frames(.triptych, count: 3, tall: [1])
        #expect(opening[0].maxX + 4 == opening[1].minX)
        #expect(opening[1].maxY + 4 == opening[2].minY)
        #expect(abs(opening[1].width / opening[1].height - 9.0 / 16) < 0.001)
        let closing = PrintGeometry.frames(.triptych, count: 3, tall: [2])
        #expect(closing[0].maxY + 4 == closing[1].minY)
        #expect(closing[1].maxX + 4 == closing[2].minX)
        #expect(closing[2].maxY == 1920)
        let hero = PrintGeometry.frames(.hero, count: 3, tall: [0])
        #expect(hero[0].height == 1436)
        #expect(hero[0].maxY + 4 == hero[1].minY)
    }

    @Test func consecutiveClosingPortraitsShareTheLastRowWithoutClipping() throws {
        let frames = PrintGeometry.frames(.triptych, count: 3, tall: [1, 2])
        #expect(frames[0].width == PrintGeometry.canvas.width)
        #expect(frames[1].minY == frames[0].maxY + 4)
        #expect(frames[2].minY == frames[1].minY)
        #expect(frames[2].minX == frames[1].maxX + 4)
        let source = CGRect(x: 0, y: 0, width: 540, height: 960)
        let full = CGRect(x: 0, y: 0, width: 1, height: 1)
        for slot in frames.suffix(2) {
            let fit = try PrintGeometry.placement(source: source, slot: slot, protectedArea: full)
            let visible = source.applying(fit)
            #expect(slot.contains(visible))
            #expect(visible.width >= slot.width - 1)
            #expect(visible.height >= slot.height - 1)
        }
        let opening = PrintGeometry.frames(.triptych, count: 3, tall: [0, 1])
        #expect(PrintGeometry.frames(.triptych, count: 3, tall: [0, 1, 2]) == opening)
        #expect(PrintGeometry.frames(.triptych, count: 3, tall: [0, 2]) == opening)
    }

    @Test func protectedContactAndHeroFramesUsePortraitProportions() {
        let sheet = PrintGeometry.frames(.contact, count: 6, tall: [1, 2, 5])
        for index in [1, 2, 5] {
            let tile = sheet[index]
            #expect(abs(tile.width / tile.height - 9.0 / 16) < 0.004)
        }
        #expect(sheet[0].maxX + 12 == sheet[1].minX)
        #expect(sheet[2].maxX + 12 == sheet[3].minX)
        let hero = PrintGeometry.frames(.hero, count: 3, tall: [1])
        #expect(abs(hero[1].width / hero[1].height - 9.0 / 16) < 0.004)
        #expect(hero[0].height == 1920)
        #expect(hero[1].minX == hero[0].maxX + 4)
        #expect(hero[2].minY == hero[1].maxY + 4)
        for tall in [Set([1]), Set([2]), Set([1, 2])] {
            let panels = PrintGeometry.frames(.hero, count: 3, tall: tall)
            for slot in tall {
                #expect(abs(panels[slot].width / panels[slot].height - 9.0 / 16) < 0.004)
            }
            #expect(panels[2].maxY == 1920)
            #expect(panels[2].maxX == 1080)
        }
    }

    @Test func templatesStayInsideEvenPixelBoundaries() {
        let page = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        for layout in PrintLayout.allCases {
            for count in 0...7 {
                let frames = PrintGeometry.frames(layout, count: count)
                #expect(frames.count == (layout.slots.contains(count) ? count : 0))
                for (i, frame) in frames.enumerated() {
                    #expect(page.contains(frame))
                    #expect(!frames.prefix(i).contains { $0.intersects(frame) })
                    for edge in [frame.minX, frame.maxX, frame.minY, frame.maxY] {
                        #expect(edge.truncatingRemainder(dividingBy: 2) == 0)
                    }
                }
            }
        }
        #expect(PrintGeometry.frames(.hero, count: 3).first?.height == 1150)
        #expect(PrintGeometry.frames(.contact, count: 5).last?.width == 1072)
    }

    @Test func alignsUsingActualFramesAndNeverExtrapolates() throws {
        let window = try FrameWindow(lengths: [180_000, 168_000, 180_000], peaks: [90_000, 75_600, 126_000])
        #expect(window.count == 64)
        #expect(window.cover == 37)
        #expect(window.starts == [16_000, 1_600, 52_000])
        #expect(throws: FilmError.unsupportedTiming) {
            try FrameWindow(lengths: [180_000, 180_000], peaks: [10_000, 170_000])
        }
        #expect(throws: FilmError.unsupportedTiming) {
            try FrameWindow(lengths: [107_999], peaks: [54_000])
        }
    }

    @Test func protectsBothEdgesOfGroupPortrait() throws {
        let source = CGRect(x: 0, y: 0, width: 1600, height: 900)
        let slot = CGRect(x: 0, y: 0, width: 1080, height: 1920)
        let group = CGRect(x: 0.05, y: 0.3, width: 0.9, height: 0.3)
        let fit = try PrintGeometry.placement(source: source, slot: slot, protectedArea: group)
        #expect(slot.contains(source.applying(fit)))
        let right = CGRect(x: 0.82, y: 0.3, width: 0.1, height: 0.2)
        let crop = try PrintGeometry.placement(source: source, slot: slot, protectedArea: right)
        #expect(source.applying(crop).width > slot.width)
        #expect(slot.contains(CGRect(x: 1312, y: 450, width: 160, height: 180).applying(crop)))
    }
}

extension FilmTests {
    /// Fresh synthetic material only. The 16-bit mono impulse and colour
    /// transition are at t=1.5 s in the original three-second clip.
    private func fixture(in directory: URL, variableRate: Bool = false, longSample: Bool = false) async throws -> Exposure {
        let url = directory.appending(path: "source.mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 192, AVVideoHeightKey: 108
        ])
        input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 108, ty: 0)
        let attributes = CVPixelBufferCreationAttributes(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                        size: .init(width: 192, height: 108))
        let frames = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: attributes)
        let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                               channels: 1, interleaved: true))
        let audio = writer.inputReceiver(for: AVAssetWriterInput(mediaType: .audio, outputSettings: format.settings))
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }
        let context = CIContext()
        func picture(_ color: CIColor) throws -> CVReadOnlyPixelBuffer {
            let buffer = try CVMutablePixelBuffer(attributes)
            let base = CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: 192, height: 108))
            let edge = CIImage(color: .blue).cropped(to: CGRect(x: 0, y: 0, width: 48, height: 108))
            buffer.withUnsafeBuffer { context.render(edge.composited(over: base), to: $0) }
            return CVReadOnlyPixelBuffer(buffer)
        }
        let red = try picture(.red), green = try picture(.green)
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        var frame = 0, packet = 0
        // The compressor can require several input frames before the muxer
        // accepts the next audio packet. Feed the two tracks independently.
        while frame < 90 || packet < 90 {
            try Task.checkCancellation()
            guard .now < deadline else { throw FilmError.timedOut }
            let previous = frame + packet
            let image = variableRate ? (frame.isMultiple(of: 3) ? red : green) : (frame < 45 ? red : green)
            let pts: CMTime = longSample && frame == 46 ? .frame(45) + .ticks(1700) : .frame(frame)
            if frame < 90, try frames.appendImmediately(image, with: pts) {
                frame += variableRate && !frame.isMultiple(of: 3) ? 2 : 1
                if longSample && frame == 47 { frame = 49 }
                if frame == 90 { frames.finish() }
            }
            if packet < 90 {
                var samples = Data(count: 3200)
                if packet == 45 { samples[1] = 120 }
                let data = CMReadySampleBuffer(dataBuffer: CMReadOnlyDataBlockBuffer(samples),
                                              formatDescription: format.formatDescription,
                                              sampleProperties: .init(sampleCount: 1600, sizes: .uniform(2),
                                                  timings: .sequential(presentationTimeOfFirstSample: .frame(packet),
                                                                       uniformDuration: CMTime(value: 1, timescale: 48_000))))
                if try audio.appendImmediately(CMReadySampleBuffer(data)) {
                    packet += 1
                    if packet == 90 { audio.finish() }
                }
            }
            if previous == frame + packet { try await Task.sleep(for: .milliseconds(2)) }
        }
        writer.endSession(atSourceTime: .frame(90))
        await writer.finishWriting()
        try #require(writer.status == .completed)
        let pair = try LivePair(still: directory.appending(path: "unused.jpg"), movie: url, identifier: "fixture")
        return Exposure(pair: pair, peak: 1.5, protectedArea: nil)
    }

    private func checkClap(in pair: LivePair) async throws {
        let asset = AVURLAsset(url: pair.movie)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try #require(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false
        ])
        let provider = reader.outputProvider(for: output)
        try reader.start()
        var loudest = 0
        var peak = CMTime.invalid
        while let sample = try await provider.next() {
            guard case .dataBuffer(let data) = sample.content else { continue }
            let bytes = Data(data)
            for index in stride(from: 0, to: bytes.count - 1, by: 2) {
                let value = UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
                let size = abs(Int(Int16(bitPattern: value)))
                if size > loudest {
                    loudest = size
                    peak = sample.presentationTimeStamp + CMTime(value: Int64(index / 2), timescale: 48_000)
                }
            }
        }
        #expect(loudest > 1_000)
        #expect(abs(peak.seconds - 1.2) <= 1 / 30.0)
    }

    private func checkPicture(in pair: LivePair) async throws {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: pair.movie))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let context = CIContext()
        func pixel(_ image: CIImage, y: CGFloat) -> [UInt8] {
            var channels = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &channels, rowBytes: 4,
                           bounds: CGRect(x: 540, y: y, width: 1, height: 1),
                           format: .RGBA8, colorSpace: FilmLab.paper)
            return channels
        }
        let before = try await generator.image(at: .frame(35)).image
        let red = pixel(CIImage(cgImage: before), y: 960)
        #expect(red[0] > red[1])
        let frame = try await generator.image(at: .frame(36)).image
        let still = try #require(CIImage(contentsOf: pair.still))
        for image in [CIImage(cgImage: frame), still] {
            let green = pixel(image, y: 960)
            let blue = pixel(image, y: 1700)
            #expect(green[1] > green[0])
            #expect(blue[2] > blue[1])
        }
    }

    @Test func longerSampleSpansArtificialDecoderBoundary() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try await fixture(in: root, longSample: true)
        let clip = try await SourceClip(source)
        let segment = try await ExposureReader.read(42..<48, clip: clip, start: .zero)
        #expect(segment.count == 6)
    }

    @Test func variableFrameIntervalsMatchAcrossDecoderRestarts() async throws {
        let root = ProcessInfo.processInfo.environment["DEV_ARTIFACT_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.temporaryDirectory
        let directory = root.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await fixture(in: directory, variableRate: true)
        let clip = try await SourceClip(source)
        let context = CIContext()
        func isRed(_ image: CIImage) -> Bool {
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 4,
                           bounds: CGRect(x: image.extent.midX, y: image.extent.midY, width: 1, height: 1),
                           format: .RGBA8, colorSpace: FilmLab.paper)
            return pixel[0] > pixel[1]
        }
        let start = CMTime.frame(9) + .ticks(500)
        let reference = try await ExposureReader.read(0..<13, clip: clip, start: start).map(isRed)
        #expect(Set(reference).count == 2)
        for reduced in [false, true] {
            let load = RenderLoad(bytesPerFrame: 58_000_000, reduced: reduced)
            var actual: [Bool] = []
            for batch in load.windows(count: 13) {
                let decoded = try await ExposureReader.read(batch, clip: clip, start: start)
                actual.append(contentsOf: decoded.map(isRed))
            }
            #expect(actual == reference)
        }
    }

    @Test func encodedPairCarriesOnlySelectedSoundAndCorrectMarker() async throws {
        let root = ProcessInfo.processInfo.environment["DEV_ARTIFACT_DIR"].map {
            URL(fileURLWithPath: $0, isDirectory: true)
        } ?? FileManager.default.temporaryDirectory
        let directory = root.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = try await fixture(in: directory)
        let measured = try await ColorMatcher().grades(for: [source, source, source], reference: 1)
        #expect(measured.count == 3 && measured[0] == measured[2])
        let renderer = DarkroomRenderer()
        for mood in Mood.allCases {
            let preview = try await renderer.preview(layout: .best, exposures: [source], mood: mood)
            #expect(preview.width == 540)
            #expect(preview.height == 960)
        }
        let pair = try await renderer.render(layout: .best, exposures: [source], mood: .analog,
                                             audioIndex: 0, directory: directory) { _ in }
        #expect(pair.identifier != source.pair.identifier)
        try await LiveMetadata.verify(pair, cover: .frame(36), duration: .frame(72), sound: true)
        try await checkClap(in: pair)
        try await checkPicture(in: pair)
        let invalid = try LivePair(still: pair.still, movie: pair.movie, identifier: "different")
        await #expect(throws: FilmError.invalidPair) {
            try await LiveMetadata.verify(invalid, cover: .frame(36), duration: .frame(72), sound: true)
        }
        await #expect(throws: FilmError.invalidPair) {
            try await LiveMetadata.verify(pair, cover: .frame(35), duration: .frame(72), sound: true)
        }
        let panel = PrintGeometry.frames(.triptych, count: 3)[0]
        let geometry = try CropGeometry(source: CGSize(width: 108, height: 192), panel: panel,
                                        people: nil, focus: nil)
        let edited = Exposure(pair: source.pair, peak: source.peak, protectedArea: nil,
                              grade: TileGrade(exposureEV: -0.35, warmthEV: -0.05),
                              crop: TileCrop(x: 0.5, y: 0.7, zoom: 1), geometry: geometry)
        let silent = try await renderer.render(layout: .triptych, exposures: [edited, source, source],
                                               mood: .automatic, audioIndex: nil, directory: directory) { _ in }
        #expect(silent.identifier != pair.identifier)
        try await LiveMetadata.verify(silent, cover: .frame(36), duration: .frame(72), sound: false)
        let mutedSource = Exposure(pair: silent, peak: 1.2, protectedArea: nil)
        let before = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        await #expect(throws: FilmError.missingAudio) {
            try await renderer.render(layout: .best, exposures: [mutedSource], mood: .automatic,
                                      audioIndex: 0, directory: directory) { _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == before.sorted())
    }
}
