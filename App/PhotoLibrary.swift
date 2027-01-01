import Foundation
import MediaEngine
import Photos

enum PhotoIssue: Error {
    case denied, loading, invalid, saving, insufficient(Int)
}

actor PhotoLibrary {
    private let manager = PHImageManager.default()

    /// A request may deliver multiple degraded previews, including synchronous ones.
    /// Only the first final answer wins. Always cancel the underlying request on exit.
    private func photo(
        request: (@escaping @Sendable (PHLivePhoto?, Bool, Bool) -> Void) -> Int32,
        cancel: (Int32) -> Void
    ) async throws -> PHLivePhoto {
        try Task.checkCancellation()
        let (stream, output) = AsyncThrowingStream<PHLivePhoto, Error>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let token = request { photo, degraded, failed in
            if failed {
                output.finish(throwing: PhotoIssue.loading)
            } else if !degraded {
                if let photo { output.yield(photo) }
                output.finish()
            }
        }
        let timeout = Task {
            try await Task.sleep(for: .seconds(25))
            output.finish(throwing: PhotoIssue.loading)
        }
        defer {
            timeout.cancel()
            output.finish()
            cancel(token)
        }
        for try await result in stream {
            try Task.checkCancellation()
            return result
        }
        try Task.checkCancellation()
        throw PhotoIssue.invalid
    }

    func preflight(_ pair: LivePair) async throws -> PHLivePhoto {
        try await photo { complete in
            PHLivePhoto.request(withResourceFileURLs: [pair.still, pair.movie], placeholderImage: nil,
                                targetSize: .zero, contentMode: .aspectFit) { live, info in
                complete(live, info[PHLivePhotoInfoIsDegradedKey] as? Bool == true,
                         info[PHLivePhotoInfoErrorKey] != nil || info[PHLivePhotoInfoCancelledKey] as? Bool == true)
            }
        } cancel: { PHLivePhoto.cancelRequest(withRequestID: $0) }
    }

    private func current(_ asset: PHAsset) async throws -> PHLivePhoto {
        let options = PHLivePhotoRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = false
        return try await photo { complete in
            manager.requestLivePhoto(for: asset, targetSize: PHImageManagerMaximumSize,
                                     contentMode: .aspectFit, options: options) { live, info in
                let needsDownload = live == nil && info?[PHImageResultIsInCloudKey] as? Bool == true
                complete(live, info?[PHImageResultIsDegradedKey] as? Bool == true,
                         needsDownload || info?[PHImageErrorKey] != nil || info?[PHImageCancelledKey] as? Bool == true)
            }
        } cancel: { manager.cancelImageRequest($0) }
    }

    private var candidates: PHFetchResult<PHAsset>?

    private func loadCandidate(_ index: Int) async throws -> PHLivePhoto {
        guard let assets = candidates, index < assets.count else { throw PhotoIssue.loading }
        return try await current(assets.object(at: assets.count - index - 1))
    }

    /// Each quick import owns a separate PhotoLibrary actor for the request.
    /// Freeze the range before permission UI and never broaden it on failure.
    func quickImport(_ scope: QuickScope, layout: PrintLayout,
                     progress: @escaping @MainActor @Sendable (Int, Int) -> Void) async throws -> IntakeReport {
        let interval = scope.interval(at: Date(), calendar: .current)
        var filters = [NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoLive.rawValue)]
        if scope == .favorites {
            filters.append(NSPredicate(format: "favorite == YES"))
        } else if let interval {
            filters.append(NSPredicate(format: "creationDate >= %@ AND creationDate < %@",
                                       interval.start as NSDate, interval.end as NSDate))
        } else { throw PhotoIssue.loading }
        try Task.checkCancellation()
        let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        try Task.checkCancellation()
        guard permission == .authorized || permission == .limited else { throw PhotoIssue.denied }
        let options = PHFetchOptions()
        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: filters)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.includeHiddenAssets = false
        options.fetchLimit = Journey.size.upperBound
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        let count = assets.count
        guard Journey.size.contains(count) else { throw PhotoIssue.insufficient(count) }
        candidates = assets
        defer { candidates = nil }
        await progress(0, count)
        return try await ImportStore().enqueue(count: count, layout: layout, progress: { progress($0, count) }) {
            [self] index in
            do { return try await loadCandidate(index) }
            catch is PhotoIssue { throw IntakeError.unavailable }
        }
    }

    /// No album lookup and no request for read access on this path.
    func save(_ pair: LivePair) async throws {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { throw PhotoIssue.denied }
        try Task.checkCancellation()
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let creation = PHAssetCreationRequest.forAsset()
                creation.addResource(with: .photo, fileURL: pair.still, options: nil)
                creation.addResource(with: .pairedVideo, fileURL: pair.movie, options: nil)
            }
        } catch {
            throw PhotoIssue.saving
        }
    }
}
