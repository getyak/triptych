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
                complete(live, info?[PHImageResultIsDegradedKey] as? Bool == true,
                         info?[PHImageErrorKey] != nil || info?[PHImageCancelledKey] as? Bool == true)
            }
        } cancel: { manager.cancelImageRequest($0) }
    }

    private var todayAssets: PHFetchResult<PHAsset>?

    private func loadToday(_ index: Int) async throws -> PHLivePhoto {
        guard let assets = todayAssets, index < assets.count else { throw PhotoIssue.loading }
        return try await current(assets.object(at: assets.count - index - 1))
    }

    func today(into inbox: ImportStore) async throws -> UUID {
        let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard permission == .authorized || permission == .limited else { throw PhotoIssue.denied }
        let day = Calendar.current.dateInterval(of: .day, for: Date())
        guard let day else { throw PhotoIssue.loading }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "creationDate >= %@ AND creationDate < %@ AND (mediaSubtypes & %d) != 0",
                                        day.start as NSDate, day.end as NSDate, PHAssetMediaSubtype.photoLive.rawValue)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = Journey.size.upperBound
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        guard Journey.size.contains(assets.count) else { throw PhotoIssue.insufficient(assets.count) }
        todayAssets = assets
        defer { todayAssets = nil }
        return try await inbox.enqueue(count: assets.count) { [self] index in
            try await loadToday(index)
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
