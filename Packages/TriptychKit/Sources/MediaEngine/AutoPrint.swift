import Foundation

/// The two scopes offered by the opt-in automatic print suggestion.
public enum AutoScope: String, CaseIterable, Codable, Sendable {
    case recent, favorites
}

public struct AutoPrintSettings: Codable, Equatable, Sendable {
    public var scope: AutoScope?
    public var enabledAt: Date?
    public var invitationSeen: Bool

    public init(scope: AutoScope? = nil, enabledAt: Date? = nil, invitationSeen: Bool = false) {
        self.scope = scope
        self.enabledAt = enabledAt
        self.invitationSeen = invitationSeen
    }

    public var isEnabled: Bool { scope != nil && enabledAt != nil }
}

/// A Photos asset projected into the values the planner needs. The identifier
/// stays local and is never logged or sent elsewhere.
public struct AutoPrintAsset: Equatable, Sendable {
    public let id: String
    public let capturedAt: Date?
    public let isLive: Bool
    public let isHidden: Bool
    public let isFavorite: Bool

    public init(id: String, capturedAt: Date?, isLive: Bool = true,
                isHidden: Bool = false, isFavorite: Bool = false) {
        self.id = id
        self.capturedAt = capturedAt
        self.isLive = isLive
        self.isHidden = isHidden
        self.isFavorite = isFavorite
    }
}

public struct AutoPrintMoment: Codable, Equatable, Sendable {
    public let id: String
    public let capturedAt: Date

    public init(id: String, capturedAt: Date) {
        self.id = id
        self.capturedAt = capturedAt
    }
}

/// A closed interval of capture times. Segments never cross local midnight.
public struct AutoPrintInterval: Codable, Equatable, Sendable {
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) {
        self.start = min(start, end)
        self.end = max(start, end)
    }

    public func overlaps(_ other: AutoPrintInterval) -> Bool {
        start <= other.end && other.start <= end
    }
}

public struct AutoPrintSegment: Equatable, Sendable {
    public let moments: [AutoPrintMoment]
    public let start: Date
    public let end: Date

    /// Moments are ordered oldest to newest, with a stable tie break.
    public init?(_ moments: [AutoPrintMoment]) {
        let ordered = moments.sorted { a, b in
            a.capturedAt == b.capturedAt ? a.id < b.id : a.capturedAt < b.capturedAt
        }
        guard let first = ordered.first, let last = ordered.last else { return nil }
        self.moments = ordered
        self.start = first.capturedAt
        self.end = last.capturedAt
    }

    public var interval: AutoPrintInterval { AutoPrintInterval(start: start, end: end) }
}

/// A suggestion frozen when first shown. It never claims the output exists
/// until the normal intake and render pipeline succeeds.
public struct AutoPrintCandidate: Codable, Equatable, Sendable {
    public let moments: [AutoPrintMoment]
    public let segment: AutoPrintInterval
    public let shownAt: Date

    public init(moments: [AutoPrintMoment], segment: AutoPrintInterval, shownAt: Date) {
        self.moments = moments
        self.segment = segment
        self.shownAt = shownAt
    }
}

/// A local record of Live Photos this app saved, so its own output does not
/// return as new material to develop again.
public struct AutoPrintOwnedOutput: Codable, Equatable, Sendable {
    public let id: String
    public let savedAt: Date

    public init(id: String, savedAt: Date) {
        self.id = id
        self.savedAt = savedAt
    }
}

public struct AutoPrintState: Codable, Equatable, Sendable {
    public var settings: AutoPrintSettings
    public var candidate: AutoPrintCandidate?
    public var ignored: [AutoPrintInterval]
    public var ownOutputs: [AutoPrintOwnedOutput]

    public init(settings: AutoPrintSettings = AutoPrintSettings(),
                candidate: AutoPrintCandidate? = nil,
                ignored: [AutoPrintInterval] = [],
                ownOutputs: [AutoPrintOwnedOutput] = []) {
        self.settings = settings
        self.candidate = candidate
        self.ignored = ignored
        self.ownOutputs = ownOutputs
    }
}

public struct AutoPrintPlan: Equatable, Sendable {
    /// Newest segment first, after removing ignored segments.
    public let segments: [AutoPrintSegment]
    /// Set while fewer than 45 minutes have passed since the last eligible live.
    public let quietUntil: Date?

    public init(segments: [AutoPrintSegment], quietUntil: Date?) {
        self.segments = segments
        self.quietUntil = quietUntil
    }
}

public enum AutoPrintPlanner {
    public static let minimum = Journey.size.lowerBound
    public static let maximumChecked = Journey.size.upperBound
    public static let segmentGap: TimeInterval = 90 * 60
    public static let quietPeriod: TimeInterval = 45 * 60

    /// Only live photos taken after enabling, never in the future, inside the
    /// local calendar's today and yesterday. The result is ordered oldest first.
    public static func eligible(_ assets: [AutoPrintAsset], settings: AutoPrintSettings,
                                now: Date, calendar: Calendar,
                                excluding: Set<String> = []) -> [AutoPrintMoment] {
        guard settings.isEnabled, let enabledAt = settings.enabledAt, let scope = settings.scope,
              enabledAt.timeIntervalSinceReferenceDate.isFinite, now.timeIntervalSinceReferenceDate.isFinite
        else { return [] }
        var seen = Set<String>()
        var moments: [AutoPrintMoment] = []
        for asset in assets {
            guard asset.isLive, !asset.isHidden, !excluding.contains(asset.id),
                  let date = asset.capturedAt, date.timeIntervalSinceReferenceDate.isFinite,
                  date >= enabledAt, date <= now, inRange(date, now: now, calendar: calendar)
            else { continue }
            if scope == .favorites, !asset.isFavorite { continue }
            guard seen.insert(asset.id).inserted else { continue }
            moments.append(AutoPrintMoment(id: asset.id, capturedAt: date))
        }
        return moments.sorted { a, b in
            a.capturedAt == b.capturedAt ? a.id < b.id : a.capturedAt < b.capturedAt
        }
    }

    /// Split at local midnight and after gaps longer than 90 minutes. Exactly
    /// 90 minutes stays in the same segment. Returns newest segment first.
    public static func segments(from moments: [AutoPrintMoment], calendar: Calendar) -> [AutoPrintSegment] {
        let ordered = moments.sorted { a, b in
            a.capturedAt == b.capturedAt ? a.id < b.id : a.capturedAt < b.capturedAt
        }
        var groups: [AutoPrintSegment] = []
        var current: [AutoPrintMoment] = []
        var previous: AutoPrintMoment?
        for moment in ordered {
            if let previous {
                let sameDay = calendar.isDate(moment.capturedAt, inSameDayAs: previous.capturedAt)
                let gap = moment.capturedAt.timeIntervalSince(previous.capturedAt)
                if !sameDay || gap > segmentGap {
                    if let finished = AutoPrintSegment(current) { groups.append(finished) }
                    current = []
                }
            }
            current.append(moment)
            previous = moment
        }
        if let finished = AutoPrintSegment(current) { groups.append(finished) }
        return Array(groups.reversed())
    }

    /// Convenience for marking capture dates already imported by a manual scope.
    public static func segments(from dates: [Date], calendar: Calendar) -> [AutoPrintSegment] {
        let moments = dates.enumerated().compactMap { index, date in
            date.timeIntervalSinceReferenceDate.isFinite
                ? AutoPrintMoment(id: "taken-\(index)", capturedAt: date) : nil
        }
        return segments(from: moments, calendar: calendar)
    }

    public static func plan(assets: [AutoPrintAsset], settings: AutoPrintSettings,
                            now: Date, calendar: Calendar,
                            ignored: [AutoPrintInterval] = [],
                            excluding: Set<String> = []) -> AutoPrintPlan {
        let moments = eligible(assets, settings: settings, now: now, calendar: calendar, excluding: excluding)
        guard let last = moments.last?.capturedAt else { return AutoPrintPlan(segments: [], quietUntil: nil) }
        let readyAt = last.addingTimeInterval(quietPeriod)
        let quietUntil = now < readyAt ? readyAt : nil
        let kept = segments(from: moments, calendar: calendar).filter { segment in
            !ignored.contains { $0.overlaps(segment.interval) }
        }
        return AutoPrintPlan(segments: kept, quietUntil: quietUntil)
    }

    /// Keep a bounded, deterministic, time-spread sample of a long segment.
    public static func sample(_ moments: [AutoPrintMoment],
                              limit: Int = maximumChecked) -> [AutoPrintMoment] {
        guard limit > 0 else { return [] }
        let ordered = moments.sorted { a, b in
            a.capturedAt == b.capturedAt ? a.id < b.id : a.capturedAt < b.capturedAt
        }
        guard ordered.count > limit else { return ordered }
        guard limit > 1 else { return [ordered[0]] }
        var picked: [AutoPrintMoment] = []
        var previousIndex = -1
        for offset in 0..<limit {
            let position = Int((Double(offset) * Double(ordered.count - 1) / Double(limit - 1)).rounded())
            let index = min(max(position, 0), ordered.count - 1)
            if index != previousIndex {
                picked.append(ordered[index])
                previousIndex = index
            }
        }
        return picked
    }

    public static func usable(_ segment: AutoPrintSegment, verified: Set<String>) -> Bool {
        segment.moments.reduce(into: 0) { count, moment in
            if verified.contains(moment.id) { count += 1 }
        } >= minimum
    }

    /// Drop anything that has left the two-day window, and clear the automatic
    /// area when the feature is off. Settings themselves are preserved.
    public static func prune(_ state: AutoPrintState, now: Date, calendar: Calendar) -> AutoPrintState {
        var next = state
        guard next.settings.isEnabled else {
            next.candidate = nil
            next.ignored = []
            next.ownOutputs = []
            return next
        }
        let withinWindow: (Date) -> Bool = { date in
            date.timeIntervalSinceReferenceDate.isFinite && date <= now
                && AutoPrintPlanner.inRange(date, now: now, calendar: calendar)
        }
        if let candidate = next.candidate {
            let validMoments = candidate.moments.count >= minimum
                && candidate.moments.allSatisfy { withinWindow($0.capturedAt) }
            let validSegment = withinWindow(candidate.segment.start) && withinWindow(candidate.segment.end)
            if !validMoments || !validSegment { next.candidate = nil }
        }
        next.ignored = next.ignored.filter { withinWindow($0.start) && withinWindow($0.end) }
        next.ownOutputs = next.ownOutputs.filter { withinWindow($0.savedAt) }
        return next
    }

    /// True for local calendar today or yesterday, and not in the future.
    public static func inRange(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        guard date.timeIntervalSinceReferenceDate.isFinite, now.timeIntervalSinceReferenceDate.isFinite,
              date <= now else { return false }
        let today = calendar.startOfDay(for: now)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
              let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
              yesterday <= today, today < tomorrow else { return false }
        return date >= yesterday && date < tomorrow
    }
}
