#if os(iOS)
import Foundation
import Photos

/// PhotoKit adapter for the foreground-only automatic suggestion (stage A).
/// It reads metadata, verifies a bounded number of local Live pairs and returns
/// value types; no media is uploaded or retained here.
public struct AutoPrintFinder: Sendable {
    public init() {}

    @concurrent public func find(settings: AutoPrintSettings, now: Date, calendar: Calendar,
                                 ignored: [AutoPrintInterval],
                                 excluding: Set<String>) async -> AutoPrintCandidate? {
        guard settings.isEnabled else { return nil }
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited else { return nil }
        let assets = Self.fetchAssets(settings: settings, now: now, calendar: calendar)
        let plan = AutoPrintPlanner.plan(assets: assets, settings: settings, now: now, calendar: calendar,
                                         ignored: ignored, excluding: excluding)
        guard plan.quietUntil == nil else { return nil }
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        for segment in plan.segments {
            if Task.isCancelled { return nil }
            guard segment.moments.count >= AutoPrintPlanner.minimum else { continue }
            let sampled = AutoPrintPlanner.sample(segment.moments)
            if await Self.hasThreeVerified(sampled, deadline: deadline) {
                return AutoPrintCandidate(moments: sampled,
                                          segment: AutoPrintInterval(start: segment.start, end: segment.end),
                                          shownAt: now)
            }
            if ContinuousClock.now >= deadline { break }
        }
        return nil
    }

    @concurrent public func isValid(_ candidate: AutoPrintCandidate, settings: AutoPrintSettings,
                                    now: Date, calendar: Calendar,
                                    ignored: [AutoPrintInterval], excluding: Set<String>) async -> Bool {
        guard settings.isEnabled, candidate.moments.count >= AutoPrintPlanner.minimum,
              !ignored.contains(where: { $0.overlaps(candidate.segment) }) else { return false }
        let ids = candidate.moments.map(\.id)
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var assets: [String: AutoPrintAsset] = [:]
        fetched.enumerateObjects { asset, _, _ in
            assets[asset.localIdentifier] = Self.project(asset)
        }
        var projected: [AutoPrintAsset] = []
        for moment in candidate.moments {
            guard let asset = assets[moment.id] else { return false }
            projected.append(asset)
        }
        let eligible = AutoPrintPlanner.eligible(projected, settings: settings, now: now, calendar: calendar,
                                                  excluding: excluding)
        let byID = Dictionary(eligible.map { ($0.id, $0.capturedAt) }, uniquingKeysWith: { first, _ in first })
        return candidate.moments.allSatisfy { byID[$0.id] == $0.capturedAt }
    }

    private static func fetchAssets(settings: AutoPrintSettings, now: Date,
                                    calendar: Calendar) -> [AutoPrintAsset] {
        guard let enabledAt = settings.enabledAt, let scope = settings.scope,
              enabledAt.timeIntervalSinceReferenceDate.isFinite, now.timeIntervalSinceReferenceDate.isFinite,
              enabledAt <= now else { return [] }
        let today = calendar.startOfDay(for: now)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
              let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
              yesterday <= today, today < tomorrow else { return [] }
        let start = max(yesterday, enabledAt)
        guard start < tomorrow else { return [] }
        var predicates: [NSPredicate] = [
            NSPredicate(format: "(mediaSubtypes & %d) != 0", PHAssetMediaSubtype.photoLive.rawValue),
            NSPredicate(format: "creationDate >= %@", start as NSDate),
            NSPredicate(format: "creationDate < %@", tomorrow as NSDate)
        ]
        if scope == .favorites {
            predicates.append(NSPredicate(format: "favorite == YES"))
        }
        let options = PHFetchOptions()
        options.predicate = NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: true)]
        options.includeHiddenAssets = false
        let result = PHAsset.fetchAssets(with: .image, options: options)
        var assets: [AutoPrintAsset] = []
        result.enumerateObjects { asset, _, _ in
            assets.append(Self.project(asset))
        }
        return assets
    }

    private static func project(_ asset: PHAsset) -> AutoPrintAsset {
        AutoPrintAsset(id: asset.localIdentifier, capturedAt: asset.creationDate,
                       isLive: asset.mediaSubtypes.contains(.photoLive), isHidden: asset.isHidden,
                       isFavorite: asset.isFavorite)
    }

    /// A task-group race turns the deadline into real cancellation. The copy
    /// path honours cancellation, so a stalled PhotoKit request cannot outlive it.
    private static func hasThreeVerified(_ moments: [AutoPrintMoment],
                                         deadline: ContinuousClock.Instant) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await Self.verifyThree(moments, deadline: deadline)
            }
            group.addTask {
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return false }
                return false
            }
            let result = await group.next() ?? false
            group.cancelAll()
            return result
        }
    }

    private static func verifyThree(_ moments: [AutoPrintMoment],
                                    deadline: ContinuousClock.Instant) async -> Bool {
        let ids = moments.map(\.id)
        let fetched = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        var assets: [String: PHAsset] = [:]
        fetched.enumerateObjects { asset, _, _ in assets[asset.localIdentifier] = asset }
        var verified = Set<String>()
        for moment in moments {
            if Task.isCancelled || ContinuousClock.now >= deadline { return false }
            guard let asset = assets[moment.id] else { continue }
            let folder = FileManager.default.temporaryDirectory
                .appending(path: "TriptychAuto-\(UUID().uuidString)", directoryHint: .isDirectory)
            do {
                try FileManager.default.createDirectory(
                    at: folder, withIntermediateDirectories: false,
                    attributes: [.protectionKey: FileProtectionType.complete])
                defer { try? FileManager.default.removeItem(at: folder) }
                let identifier = try await ImportStore.check(asset, in: folder, timeout: .seconds(5))
                if Task.isCancelled || ContinuousClock.now >= deadline { return false }
                if verified.insert(identifier).inserted,
                   verified.count >= AutoPrintPlanner.minimum { return true }
            } catch is CancellationError {
                return false
            } catch {
                continue
            }
        }
        return false
    }
}
#endif
