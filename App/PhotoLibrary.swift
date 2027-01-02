import AgentHarness
import Foundation
import MediaEngine
import Photos
import Synchronization
import UIKit

enum PhotoIssue: Error {
    case denied, loading, invalid, saving, insufficient(Int), autoStale
}

struct QuickImportOutcome: Sendable {
    let report: IntakeReport
    let capturedAt: [Date]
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
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            for try await result in stream {
                try Task.checkCancellation()
                return result
            }
            try Task.checkCancellation()
            throw PhotoIssue.invalid
        } onCancel: {
            output.finish(throwing: CancellationError())
        }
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

    private func loadCandidate(_ index: Int, from candidates: [PHAsset]) async throws -> PHLivePhoto {
        try Task.checkCancellation()
        let permission = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard permission == .authorized || permission == .limited else { throw PhotoIssue.denied }
        guard candidates.indices.contains(index) else { throw PhotoIssue.loading }
        return try await current(candidates[index])
    }

    /// Only a tiny local still is needed here. Fast delivery may be marked
    /// degraded. A missing thumbnail does not prove the movie is unavailable.
    private func preview(_ asset: PHAsset, until deadline: ContinuousClock.Instant) async throws
        -> QuickSelection.Preview? {
        try Task.checkCancellation()
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = false
        options.version = .current
        options.resizeMode = .fast
        options.deliveryMode = .fastFormat
        let (stream, sink) = AsyncStream<CGImage>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let request = manager.requestImage(for: asset, targetSize: CGSize(width: 128, height: 128),
                                           contentMode: .aspectFit, options: options) { @Sendable image, info in
            if info?[PHImageCancelledKey] as? Bool != true, info?[PHImageErrorKey] == nil,
               let frame = image?.cgImage { sink.yield(frame) }
            sink.finish()
        }
        let timeout = Task {
            try await Task.sleep(until: min(deadline, .now.advanced(by: .milliseconds(250))),
                                 clock: .continuous)
            sink.finish()
        }
        defer {
            timeout.cancel()
            sink.finish()
            manager.cancelImageRequest(request)
        }
        for await image in stream {
            try Task.checkCancellation()
            return try? QuickSelection.Preview(image)
        }
        try Task.checkCancellation()
        return nil
    }

    private func shortlist(_ assets: PHFetchResult<PHAsset>) async throws -> [PHAsset] {
        var dates: [Int: Date] = [:]
        var undated = [Int]()
        for index in QuickSelection.metadataIndices(count: assets.count) {
            try Task.checkCancellation()
            if let date = assets.object(at: index).creationDate { dates[index] = date }
            else { undated.append(index) }
        }
        let process = ProcessInfo.processInfo
        let economy = process.isLowPowerModeEnabled || process.thermalState == .serious
        let plan = QuickSelection(dates: dates, economy: economy)
        var previews: [Int: QuickSelection.Preview] = [:]
        if dates.count > Journey.size.upperBound {
            let deadline = ContinuousClock.now.advanced(by: .seconds(economy ? 2 : 4))
            for index in plan.probes {
                try Task.checkCancellation()
                guard process.thermalState != .critical else { throw DirectionFailure.coolingDown }
                guard ContinuousClock.now < deadline else { break }
                previews[index] = try await preview(assets.object(at: index), until: deadline)
            }
        }
        try Task.checkCancellation()
        return plan.selected(previews: previews, undated: undated).map { assets.object(at: $0) }
    }

    /// Each quick import owns a separate PhotoLibrary actor for the request.
    /// Freeze the range before permission UI and never broaden it on failure.
    func quickImport(_ scope: QuickScope, layout: PrintLayout,
                     progress: @escaping @MainActor @Sendable (Int, Int) -> Void) async throws -> QuickImportOutcome {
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
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        let chosen = try await shortlist(assets)
        try Task.checkCancellation()
        let count = chosen.count
        guard Journey.size.contains(count) else { throw PhotoIssue.insufficient(count) }
        let capturedAt = chosen.compactMap(\.creationDate)
        await progress(0, count)
        let report = try await ImportStore().enqueue(count: count, layout: layout, progress: { progress($0, count) }) {
            [self] index in
            do { return try await loadCandidate(index, from: chosen) }
            catch PhotoIssue.denied { throw PhotoIssue.denied }
            catch is PhotoIssue { throw IntakeError.unavailable }
        }
        return QuickImportOutcome(report: report, capturedAt: capturedAt)
    }

    /// One-tap intake for a frozen automatic suggestion. It reuses the normal
    /// validation and skip rules, so stale items cannot be reported as success.
    func importAuto(_ input: AutoImport, layout: PrintLayout,
                    progress: @escaping @MainActor @Sendable (Int, Int) -> Void) async throws -> IntakeReport {
        try Task.checkCancellation()
        let permission = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        try Task.checkCancellation()
        guard permission == .authorized || permission == .limited else { throw PhotoIssue.denied }
        let candidate = input.candidate
        guard input.settings.isEnabled, candidate.moments.count >= AutoPrintPlanner.minimum,
              !input.ignored.contains(where: { $0.overlaps(candidate.segment) }) else {
            throw PhotoIssue.autoStale
        }
        let ids = candidate.moments.map(\.id)
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var byID: [String: PHAsset] = [:]
        fetched.enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }
        var projected: [AutoPrintAsset] = []
        for moment in candidate.moments {
            guard let asset = byID[moment.id] else { throw PhotoIssue.autoStale }
            projected.append(AutoPrintAsset(
                id: asset.localIdentifier, capturedAt: asset.creationDate,
                isLive: asset.mediaSubtypes.contains(.photoLive), isHidden: asset.isHidden,
                isFavorite: asset.isFavorite))
        }
        let eligible = AutoPrintPlanner.eligible(projected, settings: input.settings, now: Date(),
                                                  calendar: .current, excluding: input.excluding)
        let eligibleByID = Dictionary(eligible.map { ($0.id, $0.capturedAt) },
                                      uniquingKeysWith: { first, _ in first })
        guard candidate.moments.allSatisfy({ eligibleByID[$0.id] == $0.capturedAt }) else {
            throw PhotoIssue.autoStale
        }
        let chosen = candidate.moments.compactMap { byID[$0.id] }
        let count = chosen.count
        guard Journey.size.contains(count) else { throw PhotoIssue.autoStale }
        await progress(0, count)
        return try await ImportStore().enqueue(count: count, layout: layout, progress: { progress($0, count) }) {
            [self] index in
            do { return try await self.loadCandidate(index, from: chosen) }
            catch PhotoIssue.denied { throw PhotoIssue.denied }
            catch is PhotoIssue { throw IntakeError.unavailable }
        }
    }

    /// No album lookup and no request for read access on this path.
    @discardableResult
    func save(_ pair: LivePair) async throws -> String? {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { throw PhotoIssue.denied }
        try Task.checkCancellation()
        let created = Mutex<String?>(nil)
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let creation = PHAssetCreationRequest.forAsset()
                creation.addResource(with: .photo, fileURL: pair.still, options: nil)
                creation.addResource(with: .pairedVideo, fileURL: pair.movie, options: nil)
                created.withLock { $0 = creation.placeholderForCreatedAsset?.localIdentifier }
            }
            return created.withLock { $0 }
        } catch {
            throw PhotoIssue.saving
        }
    }
}
