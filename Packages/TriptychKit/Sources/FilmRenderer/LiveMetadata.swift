import AVFoundation
import ImageIO
import MediaEngine
import UniformTypeIdentifiers

/// Pairing conventions are documented in docs/design/03-ios-native-architecture.md.
/// Passing the structural checks here is only level A. The app must still perform
/// a non-degraded PHLivePhoto request before offering playback or saving.
enum LiveMetadata {
    private static let marker = "mdta/com.apple.quicktime.still-image-time"

    static func identifier(_ id: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = .quickTimeMetadataContentIdentifier
        item.value = id as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    static func markerInput() throws -> AVAssetWriterInput {
        let spec = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: marker,
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String: kCMMetadataBaseDataType_SInt8 as String
        ]
        var format: CMMetadataFormatDescription?
        guard CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [spec] as CFArray, formatDescriptionOut: &format
        ) == noErr, let format else { throw FilmError.encodingFailed }
        return AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
    }

    static func group(cover: CMTime) -> AVTimedMetadataGroup {
        let item = AVMutableMetadataItem()
        item.identifier = AVMetadataIdentifier(rawValue: marker)
        item.dataType = kCMMetadataBaseDataType_SInt8 as String
        item.value = NSNumber(value: Int8(-1))
        return AVTimedMetadataGroup(items: [item], timeRange: .init(start: cover, duration: .frame(1)))
    }

    static func writeStill(_ image: CGImage, to pair: LivePair) throws {
        guard let target = CGImageDestinationCreateWithURL(pair.still as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw FilmError.encodingFailed }
        let properties: [CFString: Any] = [
            kCGImagePropertyMakerAppleDictionary: ["17": pair.identifier],
            kCGImagePropertyOrientation: 1,
            kCGImageDestinationLossyCompressionQuality: 0.96
        ]
        CGImageDestinationAddImage(target, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw FilmError.encodingFailed }
    }

    static func verify(_ pair: LivePair, cover: CMTime, duration: CMTime, sound: Bool) async throws {
        guard let source = CGImageSourceCreateWithURL(pair.still as CFURL, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let maker = info[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
              maker["17"] as? String == pair.identifier,
              info[kCGImagePropertyPixelWidth] as? Int == 1080,
              info[kCGImagePropertyPixelHeight] as? Int == 1920,
              (info[kCGImagePropertyOrientation] as? Int ?? 1) == 1 else { throw FilmError.invalidPair }
        let asset = AVURLAsset(url: pair.movie)
        let ids = try await asset.load(.metadata).filter { $0.identifier == .quickTimeMetadataContentIdentifier }
        guard ids.count == 1, try await ids[0].load(.stringValue) == pair.identifier,
              let track = try await asset.loadTracks(withMediaType: .video).first,
              try await track.load(.preferredTransform).isIdentity,
              try await track.load(.naturalSize) == PrintGeometry.canvas.size,
              try await track.load(.timeRange).duration == duration else { throw FilmError.invalidPair }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        guard audio.count == (sound ? 1 : 0) else { throw FilmError.invalidPair }
        if let track = audio.first {
            let time = try await track.load(.timeRange)
            guard !time.isEmpty, (time.start < duration), time.end > .zero else { throw FilmError.invalidPair }
        }
        let metadata = try await asset.loadTracks(withMediaType: .metadata)
        guard metadata.count == 1 else { throw FilmError.invalidPair }
        let reader = try AVAssetReader(asset: asset)
        let input = AVAssetReaderTrackOutput(track: metadata[0], outputSettings: nil)
        guard reader.canAdd(input) else { throw FilmError.invalidPair }
        let provider = reader.outputMetadataProvider(for: input)
        try reader.start()
        defer { if reader.status == .reading { reader.cancelReading() } }
        guard let group = try await provider.next(),
              group.timeRange.start == cover, group.timeRange.duration == .frame(1),
              group.items.count == 1, let item = group.items.first,
              item.identifier?.rawValue == marker, item.dataType == kCMMetadataBaseDataType_SInt8 as String,
              try await item.load(.numberValue)?.intValue == -1,
              try await provider.next() == nil else { throw FilmError.invalidPair }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 96, height: 96)
        generator.requestedTimeToleranceAfter = .zero
        generator.requestedTimeToleranceBefore = .zero
        for time in [CMTime.zero, cover, duration - .frame(1)] {
            try Task.checkCancellation()
            _ = try await generator.image(at: time)
        }
    }
}
