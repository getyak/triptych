#if os(iOS)
import AVFoundation
import Foundation
import ImageIO
import Photos
import Synchronization
import UniformTypeIdentifiers

extension ImportStore {
    /// Check a share before staging anything. No data requests or library access.
    @MainActor
    public static func shareIssue(providers: [NSItemProvider]) -> IntakeError? {
        IntakeRepresentation.shareIssue(in: providers.lazy.map { representation(of: $0) })
    }

    @MainActor
    private static func representation(of provider: NSItemProvider) -> IntakeRepresentation {
        if provider.canLoadObject(ofClass: PHLivePhoto.self) { return .live }
        return provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) ? .image : .unsupported
    }

    /// The picker and share host retain ownership of provider objects. Never use
    /// their asset identifiers to fetch other items or ask for broader access.
    @MainActor
    @discardableResult
    public static func enqueue(providers: [NSItemProvider],
                               layout: PrintLayout = .triptych,
                               extending roll: ImportedRoll? = nil,
                               prepare: (@Sendable (UUID, [LivePair]) async throws -> Void)? = nil,
                               rollback: (@Sendable (UUID) async -> Void)? = nil,
                               progress: @escaping @MainActor @Sendable (Int) -> Void) async throws -> IntakeReport {
        try await ImportStore().ingest(count: providers.count, layout: layout, extending: roll, prepare: prepare,
                                       rollback: rollback, progress: progress) { index in
            let provider = providers[index]
            switch representation(of: provider) {
            case .live: break
            case .image: throw IntakeError.stillOnly
            case .unsupported: throw IntakeError.incomplete
            }
            let (stream, sink) = AsyncThrowingStream<PHLivePhoto, Error>.makeStream(
                bufferingPolicy: .bufferingOldest(1)
            )
            let request = provider.loadObject(ofClass: PHLivePhoto.self) { @Sendable photo, _ in
                guard let photo = photo as? PHLivePhoto else {
                    sink.finish(throwing: IntakeError.unavailable)
                    return
                }
                sink.yield(photo)
                sink.finish()
            }
            do { return try await receive(stream, sink) }
            catch {
                request.cancel()
                throw error
            }
        }
    }

    public func enqueue(count: Int, layout: PrintLayout,
                        progress: @escaping @MainActor @Sendable (Int) -> Void,
                        load: @escaping @Sendable (Int) async throws -> PHLivePhoto) async throws -> IntakeReport {
        try await ingest(count: count, layout: layout, progress: progress) { try await load($0) }
    }

    private func ingest(count: Int, layout: PrintLayout,
                        extending roll: ImportedRoll? = nil,
                        prepare: (@Sendable (UUID, [LivePair]) async throws -> Void)? = nil,
                        rollback: (@Sendable (UUID) async -> Void)? = nil,
                        progress: @MainActor @Sendable (Int) -> Void,
                        load: @MainActor @Sendable (Int) async throws -> PHLivePhoto) async throws -> IntakeReport {
        try await collect(count: count, layout: layout, extending: roll, prepare: prepare,
                                       rollback: rollback, progress: progress) { store, source, slot, folder in
            let photo = try await load(source)
            try Task.checkCancellation()
            return try await store.stage(photo, index: slot, in: folder)
        }
    }

    private func stage(_ photo: PHLivePhoto, index: Int, in folder: URL) async throws -> IntakeFrame {
        let resources = PHAssetResource.assetResources(for: photo)
        let edited = resources.contains { [.fullSizePhoto, .fullSizePairedVideo].contains($0.type) }
        // A lone edited resource must not silently bring back an older image or sound.
        guard let still = resources.first(where: { $0.type == (edited ? .fullSizePhoto : .photo) }),
              let movie = resources.first(where: { $0.type == (edited ? .fullSizePairedVideo : .pairedVideo) }),
              movie.contentType.conforms(to: .movie) else { throw IntakeError.incomplete }
        let type: IntakeFrame.StillType
        if still.contentType.conforms(to: .heic) || still.contentType.conforms(to: .heif) {
            type = .heic
        } else if still.contentType.conforms(to: .jpeg) {
            type = .jpg
        } else {
            throw IntakeError.incomplete
        }
        let imageURL = folder.appending(path: "\(index).\(type.rawValue)")
        let movieURL = folder.appending(path: "\(index).mov")
        try await copy(still, to: imageURL)
        try await copy(movie, to: movieURL)
        try Task.checkCancellation()
        let identifier = try Self.photoIdentifier(imageURL)
        let position = index + 1
        let asset = AVURLAsset(url: movieURL, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let duration = try? await asset.load(.duration),
              let (range, size, transform) = try? await track.load(.timeRange, .naturalSize, .preferredTransform)
        else {
            try Task.checkCancellation()
            throw IntakeError.unreadableVideo(position: position)
        }
        try IntakeTiming.validate(duration: duration, video: range, position: position)
        guard size.width > 0, size.height > 0,
              [size.width, size.height, transform.a, transform.b, transform.c, transform.d,
               transform.tx, transform.ty].allSatisfy(\.isFinite),
              transform.a * transform.d != transform.b * transform.c else {
            throw IntakeError.unreadableVideo(position: position)
        }
        try Task.checkCancellation()
        guard let metadata = try? await asset.load(.metadata) else { throw IntakeError.incomplete }
        let markers = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .quickTimeMetadataContentIdentifier)
        guard markers.count == 1, (try? await markers[0].load(.stringValue)) == identifier
        else { throw IntakeError.incomplete }
        return IntakeFrame(identifier: identifier, stillType: type)
    }

    private static func photoIdentifier(_ url: URL) throws -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let maker = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
              let id = maker["17"] as? String, !id.isEmpty, id.utf8.count <= 256,
              CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 64
              ] as CFDictionary) != nil else { throw IntakeError.incomplete }
        return id
    }

    /// A serial PhotoKit callback streams a single chunk at a time into the file.
    /// Closing under the same lock fences late callbacks after timeout/cancel.
    private func copy(_ resource: PHAssetResource, to url: URL) async throws {
        try Task.checkCancellation()
        guard FileManager.default.createFile(atPath: url.path, contents: nil,
                                             attributes: [.protectionKey: FileProtectionType.complete])
        else { throw IntakeError.storage }
        let file = Mutex<FileHandle?>(try FileHandle(forWritingTo: url))
        let (stream, sink) = AsyncThrowingStream<Void, Error>.makeStream()
        let manager = PHAssetResourceManager.default()
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = false
        let request = manager.requestData(for: resource, options: options) { @Sendable data in
            do { try file.withLock { try $0?.write(contentsOf: data) } }
            catch { sink.finish(throwing: IntakeError.storage) }
        } completionHandler: { @Sendable error in
            if error != nil { sink.finish(throwing: IntakeError.unavailable) }
            else {
                sink.yield(())
                sink.finish()
            }
        }
        do {
            try await Self.receive(stream, sink)
            try file.withLock { handle in
                try handle?.synchronize()
                try handle?.close()
                handle = nil
            }
        } catch {
            manager.cancelDataRequest(request)
            file.withLock { handle in
                try? handle?.close()
                handle = nil
            }
            throw error
        }
    }

    private static func receive<T: Sendable>(_ stream: AsyncThrowingStream<T, Error>,
                                              _ sink: AsyncThrowingStream<T, Error>.Continuation) async throws -> T {
        let timeout = Task {
            try await Task.sleep(for: .seconds(90))
            sink.finish(throwing: IntakeError.unavailable)
        }
        defer { timeout.cancel() }
        var iterator = stream.makeAsyncIterator()
        guard let result = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return result
    }
}
#endif
