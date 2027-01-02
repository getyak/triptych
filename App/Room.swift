import AgentHarness
import FilmRenderer
import Foundation
import LiveActivityKit
import MediaEngine
import Observation
import Photos
import UIKit

enum AutoAccessOutcome: Equatable {
    case enabled, limited, denied, failed
}

@MainActor @Observable
final class Room {
    private let inbox = ImportStore()
    private let library = PhotoLibrary()
    private let files = ProofFiles()
    private let light = DevelopmentLight()
    private let director = LocalDirector()
    private let renderer = DarkroomRenderer()
    let dial = Dial()
    private(set) var autoState = AutoPrintState()
    private(set) var autoUndo: AutoPrintCandidate?
    private var autoTask: Task<Void, Never>?
    private var autoStamp = UUID()
    private var autoWrites: Task<Bool, Never>?
    private var autoUndoTimer: Task<Void, Never>?
    private var autoStart = false
    private var roll: ImportedRoll?
    private(set) var review: ProofReview?
    private(set) var improvedFrom: Int?
    private(set) var planning = false
    private(set) var recordingPin = false
    private var recentBoards: [[Int]] = []
    private var appendNotice: (id: UUID, previous: Int)?
    private(set) var comparing = false
    private var unconfirmedOrigin: Draft?
    var remixPending: Bool { unconfirmedOrigin != nil }

    var canAdd: Bool { !recordingPin && count < Journey.size.upperBound && !busy && !planning && !pending && !saving && !closing }

    func addPhotos(slot: Int? = nil) {
        guard !picker, canAdd, let roll, let draft, let edit else { return }
        if let slot, !edit.indices.indices.contains(slot) || edit.locks.contains(slot) { return }
        cancelAutoCheck()
        focused = false
        playing = false
        importRequest = ImportRequest(scope: nil, layout: edit.layout,
                                      addition: RollAddition(active: roll, snapshot: draft, files: files, slot: slot))
    }

    func toggleLock(_ slot: Int) {
        guard !busy, !planning else { return }
        change { $0.toggleLock(slot) }
    }

    func remix(onlyIfBetter: Bool = false) {
        guard let direction, let draft, let edit, !recordingPin, !busy, !planning, !saving, !pending, !closing, !picker else { return }
        guard edit.locks.count < edit.indices.count else {
            alert = "画面都已锁定。轻点一格解锁后再搭配。"
            return
        }
        let stamp = revision
        planning = true
        playing = false
        Task {
            defer { planning = false }
            let plans = await director.suggestions(direction, edit: edit, recent: recentBoards, checked: review)
            guard stamp == revision, !busy, !saving, !pending, !closing, !picker, foreground, self.edit == edit else { return }
            if onlyIfBetter {
                develop(review: ReviewRequest(origin: draft, alternatives: plans))
                return
            }
            guard let first = plans.first else {
                alert = "没有其他可用画面。请加照片，或解锁另一格来交换位置。"
                return
            }
            recentBoards.insert(edit.indices, at: 0)
            recentBoards = Array(recentBoards.prefix(6))
            let request = ReviewRequest(origin: draft, alternatives: Array(plans.dropFirst()))
            change(restoring: nil, review: request) { $0.remix(first) }
        }
    }

    private var preference: MoodPreference?
    private(set) var updatingPreference = false
    var learnsMood: Bool { preference != nil }

    func rememberMood(_ enabled: Bool) {
        guard !saving, !updatingPreference, enabled != learnsMood else { return }
        updatingPreference = true
        Task {
            defer { updatingPreference = false }
            let value = enabled ? MoodPreference() : nil
            do {
                try await files.setPreference(value)
                preference = value
            } catch { alert = "氛围偏好没有更改，请重试。" }
        }
    }

    private var started = false
    private var foreground = false
    private var revision = UUID()
    private var work: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private struct LastPrint {
        let folder: URL
        let pair: LivePair
        let photo: PHLivePhoto
        let preview: CGImage
        let recipe: PrintRecipe
        let frames: [CGRect]
        let exposures: [Exposure]
        let review: ProofReview?
        let improvedFrom: Int?
    }

    private var folder: URL?
    private var pair: LivePair?
    private var previewRecipe: PrintRecipe?
    private(set) var direction: Direction?
    private(set) var draft: Draft?
    private(set) var preview: CGImage?
    private(set) var displayedPanels: [CGRect] = []
    private(set) var displayedExposures: [Exposure] = []
    private(set) var displayedEdit: PrintEdit?
    private(set) var live: PHLivePhoto?
    private(set) var progress = 0
    private(set) var busy = false
    private(set) var stopping = false
    private(set) var stopped = false
    private(set) var stopIssue: String?
    private(set) var atHome = false
    private(set) var retrying = false
    private(set) var saving = false
    private(set) var closing = false
    private(set) var failure: String?
    var offerSettings = false
    var importRequest: ImportRequest?
    var picker: Bool { importRequest != nil }
    var alert: String?
    #if DEBUG
    private let measurements = ProofMeasurements()
    #endif
    var playing = false {
        didSet {
            #if DEBUG
            if playing != oldValue {
                if playing { measurements.start(.playback) }
                else { measurements.finish(complete: foreground) }
            }
            #endif
        }
    }
    var focused = false
    var adjusting: Int?
    private(set) var queued: [UUID] = []
    struct RecentRoll {
        let id: UUID
        let count: Int
        let wasSaved: Bool?
        let mood: Mood?
        let thumbnail: CGImage?
    }
    // Only keep small previews of drafts the user opened in this session.
    private(set) var recentRolls: [RecentRoll] = []
    private(set) var previousRoll: UUID?
    private var query = UUID()
    private var grace: UIBackgroundTaskIdentifier = .invalid
    var count: Int { roll?.pairs.count ?? 0 }
    var edit: PrintEdit? { draft?.session.current }
    var autoEnabled: Bool { autoState.settings.isEnabled }
    var autoScope: AutoScope? { autoState.settings.scope }
    var autoCandidate: AutoPrintCandidate? { autoState.candidate }
    var autoInvitationSeen: Bool { autoState.settings.invitationSeen }
    /// A completed Photos transaction is an event, independent of the draft's
    /// saved state. Undo and reopening can restore that state without a write.
    private(set) var saveNotice: UUID?
    private(set) var frameNotice: String?
    private var previewSaved: Bool? {
        guard let recipe = previewRecipe else { return nil }
        return draft?.isSaved(recipe)
    }
    /// A match against a prior Photos transaction does not grant permission to
    /// share. Playback and output actions still require the validated live pair.
    var saved: Bool { previewSaved == true }
    var soundSlot: Int? {
        guard let edit, let direction else { return nil }
        let lead = edit.layout == .triptych ? 1 : 0
        return direction.shots[edit.indices[lead]].hasAudio ? lead : nil
    }
    var hasSound: Bool { soundSlot != nil && edit?.muted == false }
    var pending: Bool { draft?.needsConfirmation == true }

    func active() {
        foreground = true
        endGrace()
        dial.prepare()
        if roll != nil { refreshQueue() }
        guard !closing, !saving, !picker, !busy, !stopping else { return }
        if atHome { refreshAutoCandidate() }
        if roll == nil {
            if atHome { refreshQueue() } else { load(landsHome: true) }
        } else if live == nil && failure == nil && !stopped {
            resume()
        }
    }

    func background() {
        foreground = false
        cancelAutoCheck()
        saveNotice = nil
        frameNotice = nil
        playing = false
        dial.stop()
        #if DEBUG
        measurements.finish(complete: false)
        #endif
        if !busy { releasePreviews() }
        guard !closing, !saving, busy else { return }
        // Only finish work the foreground user already started. No lock-screen
        // access to protected sources and no expectation of extra runtime.
        if grace == .invalid && UIApplication.shared.isProtectedDataAvailable {
            grace = UIApplication.shared.beginBackgroundTask(withName: "Triptych") { [weak self] in
                self?.suspend()
            }
        }
        if grace == .invalid { suspend() }
    }

    private func releasePreviews() {
        // Do not invalidate in-flight requests when a granted background
        // interval is still completing the current foreground print.
        Task {
            guard !foreground, !busy else { return }
            await renderer.clearPreview()
            guard !foreground, !busy else { return }
            await director.clearFocusCache()
        }
    }

    private func endGrace() {
        if grace != .invalid {
            UIApplication.shared.endBackgroundTask(grace)
            grace = .invalid
        }
    }

    func suspend() {
        endGrace()
        guard !foreground, !closing, !saving, busy else { return }
        revision = UUID()
        work?.cancel()
        if let original = unconfirmedOrigin, let roll {
            // Fence an in-flight draft write before allowing resume to render.
            unconfirmedOrigin = nil
            draft = original
            previewRecipe = nil
            let prior = work
            work = Task {
                await prior?.value
                try? await files.record(original, id: roll.id)
            }
        }
        busy = false
        releasePreviews()
        light.pause()
    }

    private func refreshQueue() {
        let stamp = UUID()
        query = stamp
        Task {
            guard let ids = try? await inbox.pending(), stamp == query else { return }
            queued = ids
            if !ids.isEmpty { focused = false }
        }
    }

    /// A suspended first render may need resuming even when the picker was
    /// dismissed by a swipe and its delegate supplied no selection.
    func pickerDismissed() {
        guard foreground, !picker, roll != nil, failure == nil, live == nil, !stopped, !stopping else { return }
        resume()
    }

    func queuedSummary(_ id: UUID) async -> PrintSession.Summary? {
        guard !closing, queued.contains(id) else { return nil }
        let summary = await files.summary(id)
        guard !Task.isCancelled, !closing, queued.contains(id) else { return nil }
        return summary
    }

    func openQueued(_ id: UUID) {
        guard queued.contains(id), !picker, !saving, !closing, !busy, !stopping else { return }
        cancelAutoCheck()
        stopped = false
        atHome = false
        if roll == nil { load(preferred: id) }
        else { finish(switchingTo: id) }
    }

    func chooseNext(_ scope: QuickScope? = nil, layout: PrintLayout = .triptych) {
        guard !picker, !closing, !saving, !pending, roll != nil || !busy else { return }
        cancelAutoCheck()
        playing = false
        focused = false
        if scope != nil {
            importRequest = ImportRequest(scope: scope, layout: layout, onQuickDates: { [weak self] dates in
                guard let self else { return }
                self.recordQuickUse(dates)
            })
        } else {
            importRequest = ImportRequest(scope: scope, layout: layout)
        }
    }

    func picked(_ result: Result<UUID, Error>?) {
        guard let request = importRequest else { return }
        importRequest = nil
        switch result {
        case .success(let id):
            if let addition = request.addition { appendNotice = (id, addition.active.pairs.count) }
            if let auto = request.auto {
                markAutoUsed(auto.candidate)
                autoStart = true
            }
            cancelAutoCheck()
            stopped = false
            stopping = false
            stopIssue = nil
            atHome = false
            if roll == nil { load(preferred: id) }
            else { finish(switchingTo: id) }
        case .failure(let error):
            if let auto = request.auto, let issue = error as? PhotoIssue, case .autoStale = issue {
                clearAutoCandidate(auto.candidate)
            }
            notify(error)
            if atHome { refreshAutoCandidate() }
        case nil:
            if atHome { refreshAutoCandidate() }
        }
    }

    private func notify(_ error: Error) {
        offerSettings = false
        switch error {
        case PhotoIssue.denied:
            offerSettings = true
            alert = saving ? "作品还在。请在系统设置中允许 Triptych 添加照片。" : "可以从相册手选实况，或在设置中允许读取今天的照片。"
        case PhotoIssue.saving: alert = "照片没有存入，作品还在。请检查剩余空间后再试。"
        case PhotoIssue.autoStale:
            alert = "这组推荐已失效，已收回。可以回到首页重新寻找，或从相册手选。"
        case let intake as IntakeError: alert = intake.localizedDescription
        default: alert = "暂时读不到完整实况。请先在「照片」下载原片，再从相册选择。"
        }
    }

    func enableAuto(_ scope: AutoScope) async -> AutoAccessOutcome {
        cancelAutoCheck()
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        guard status == .authorized || status == .limited else { return .denied }
        let now = Date()
        var next = autoState
        next.settings.scope = scope
        next.settings.enabledAt = now
        next.candidate = nil
        next.ignored = []
        next = AutoPrintPlanner.prune(next, now: now, calendar: .current)
        autoUndoTimer?.cancel()
        autoUndoTimer = nil
        autoUndo = nil
        guard await commitAuto(next, failure: nil) else { return .failed }
        if atHome { refreshAutoCandidate() }
        return status == .limited ? .limited : .enabled
    }

    func disableAuto() async -> Bool {
        cancelAutoCheck()
        autoUndoTimer?.cancel()
        autoUndoTimer = nil
        autoUndo = nil
        var next = autoState
        next.settings.scope = nil
        next.settings.enabledAt = nil
        next.candidate = nil
        next.ignored = []
        next.ownOutputs = []
        let done = await commitAuto(next, failure: nil)
        if !done, atHome { refreshAutoCandidate() }
        return done
    }

    func markAutoInvitationSeen() async {
        guard !autoState.settings.invitationSeen else { return }
        var next = autoState
        next.settings.invitationSeen = true
        _ = await commitAuto(next, failure: nil)
    }

    func useAutoCandidate() async {
        guard let candidate = autoState.candidate,
              !picker, !closing, !saving, !pending, roll != nil || !busy else { return }
        cancelAutoCheck()
        let settings = autoState.settings
        let ignored = autoState.ignored
        let excluding = Set(autoState.ownOutputs.map(\.id))
        if ignored.contains(where: { $0.overlaps(candidate.segment) }) {
            clearAutoCandidate(candidate)
            alert = "这组推荐已失效，已收回。可以回到首页重新寻找，或从相册手选。"
            refreshAutoCandidate()
            return
        }
        let now = Date()
        let calendar = Calendar.current
        let valid = await AutoPrintFinder().isValid(candidate, settings: settings, now: now,
                                                     calendar: calendar, ignored: ignored,
                                                     excluding: excluding)
        guard foreground, atHome, !picker, !closing, !saving, !pending,
              autoState.candidate == candidate, sameBaseline(autoState.settings, settings) else { return }
        guard valid else {
            clearAutoCandidate(candidate)
            alert = "这组推荐已失效，已收回。可以回到首页重新寻找，或从相册手选。"
            refreshAutoCandidate()
            return
        }
        playing = false
        focused = false
        importRequest = ImportRequest(scope: nil, layout: .triptych,
                                      auto: AutoImport(candidate: candidate, settings: settings,
                                                       ignored: ignored, excluding: excluding))
    }

    private func clearAutoCandidate(_ candidate: AutoPrintCandidate) {
        guard autoState.candidate == candidate else { return }
        var next = autoState
        next.candidate = nil
        autoUndoTimer?.cancel()
        autoUndoTimer = nil
        autoUndo = nil
        autoState = next
        scheduleAutoWrite(next, failure: "未能更新自动出片记录，请稍后重试。")
    }

    func hideAutoCandidate() async {
        guard let candidate = autoState.candidate else { return }
        cancelAutoCheck()
        var next = autoState
        next.candidate = nil
        next.ignored.append(candidate.segment)
        next = AutoPrintPlanner.prune(next, now: Date(), calendar: .current)
        guard await commitAuto(next, failure: "暂时无法隐藏这组推荐，请稍后重试。") else { return }
        autoUndo = candidate
        autoUndoTimer?.cancel()
        autoUndoTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            self?.autoUndo = nil
            self?.autoUndoTimer = nil
        }
    }

    func undoHideAutoCandidate() async {
        guard let restored = autoUndo else { return }
        autoUndoTimer?.cancel()
        autoUndoTimer = nil
        autoUndo = nil
        var next = autoState
        next.ignored.removeAll { $0 == restored.segment }
        next.candidate = restored
        next = AutoPrintPlanner.prune(next, now: Date(), calendar: .current)
        _ = await commitAuto(next, failure: "暂时无法恢复推荐，请稍后重试。")
    }

    private func recordQuickUse(_ dates: [Date]) {
        guard autoState.settings.isEnabled, !dates.isEmpty else { return }
        var next = autoState
        let intervals = AutoPrintPlanner.segments(from: dates, calendar: .current).map(\.interval)
        guard !intervals.isEmpty else { return }
        next.ignored.append(contentsOf: intervals)
        if let candidate = next.candidate, intervals.contains(where: { $0.overlaps(candidate.segment) }) {
            next.candidate = nil
            autoUndoTimer?.cancel()
            autoUndoTimer = nil
            autoUndo = nil
        }
        next = AutoPrintPlanner.prune(next, now: Date(), calendar: .current)
        scheduleAutoWrite(next, failure: "未能更新自动出片的筛选记录，请稍后重试。")
    }

    private func markAutoUsed(_ candidate: AutoPrintCandidate) {
        autoUndoTimer?.cancel()
        autoUndoTimer = nil
        autoUndo = nil
        var next = autoState
        if next.candidate == candidate { next.candidate = nil }
        next.ignored.append(candidate.segment)
        next = AutoPrintPlanner.prune(next, now: Date(), calendar: .current)
        scheduleAutoWrite(next, failure: "未能更新自动出片的筛选记录，请稍后重试。")
    }

    private func recordAutoOutput(_ id: String) async {
        guard autoState.settings.isEnabled, !id.isEmpty else { return }
        var next = autoState
        next.ownOutputs.removeAll { $0.id == id }
        next.ownOutputs.append(AutoPrintOwnedOutput(id: id, savedAt: Date()))
        next = AutoPrintPlanner.prune(next, now: Date(), calendar: .current)
        _ = await commitAuto(next, failure: "作品已保存，但未能更新自动出片的排除记录。")
    }

    private func sameBaseline(_ lhs: AutoPrintSettings, _ rhs: AutoPrintSettings) -> Bool {
        lhs.scope == rhs.scope && lhs.enabledAt == rhs.enabledAt
    }

    private func refreshAutoCandidate() {
        guard started, foreground, atHome, autoState.settings.isEnabled,
              UIApplication.shared.isProtectedDataAvailable,
              !picker, !closing, !saving, !pending else { return }
        cancelAutoCheck()
        let token = UUID()
        autoStamp = token
        let settings = autoState.settings
        let existing = autoState.candidate
        let now = Date()
        let calendar = Calendar.current
        autoTask = Task { [weak self] in
            guard let self else { return }
            let finder = AutoPrintFinder()
            if let existing {
                let valid = await finder.isValid(existing, settings: settings, now: now, calendar: calendar,
                                                 ignored: self.autoState.ignored,
                                                 excluding: Set(self.autoState.ownOutputs.map(\.id)))
                guard !Task.isCancelled, self.autoStamp == token, self.foreground, self.atHome,
                      self.sameBaseline(self.autoState.settings, settings) else { return }
                if valid { return }
                var cleared = self.autoState
                cleared.candidate = nil
                guard await self.commitAuto(cleared, failure: nil) else { return }
                guard self.autoStamp == token, self.foreground, self.atHome,
                      self.sameBaseline(self.autoState.settings, settings) else { return }
            }
            let pruned = AutoPrintPlanner.prune(self.autoState, now: now, calendar: calendar)
            if pruned != self.autoState {
                guard await self.commitAuto(pruned, failure: nil) else { return }
                guard self.autoStamp == token,
                      self.sameBaseline(self.autoState.settings, settings) else { return }
            }
            let candidate = await finder.find(settings: settings, now: now, calendar: calendar,
                                              ignored: self.autoState.ignored,
                                              excluding: Set(self.autoState.ownOutputs.map(\.id)))
            guard !Task.isCancelled, self.autoStamp == token, self.foreground, self.atHome,
                  self.sameBaseline(self.autoState.settings, settings) else { return }
            var next = self.autoState
            next.candidate = candidate
            next = AutoPrintPlanner.prune(next, now: Date(), calendar: .current)
            if next != self.autoState {
                if await self.commitAuto(next, failure: nil), candidate != nil {
                    self.autoUndoTimer?.cancel()
                    self.autoUndoTimer = nil
                    self.autoUndo = nil
                }
            }
            if self.autoStamp == token { self.autoTask = nil }
        }
    }

    private func cancelAutoCheck() {
        autoTask?.cancel()
        autoTask = nil
        autoStamp = UUID()
    }

    @discardableResult
    private func scheduleAutoWrite(_ next: AutoPrintState, failure: String? = nil) -> Task<Bool, Never> {
        let prior = autoWrites
        let task = Task { @MainActor () -> Bool in
            _ = await prior?.value
            do {
                try await self.files.setAuto(next)
                self.autoState = next
                return true
            } catch {
                if let failure { self.alert = failure }
                return false
            }
        }
        autoWrites = task
        return task
    }

    private func commitAuto(_ next: AutoPrintState, failure: String?) async -> Bool {
        await scheduleAutoWrite(next, failure: failure).value
    }

    func resume() {
        guard !saving, !closing, !busy, !stopping, stopIssue == nil else { return }
        cancelAutoCheck()
        stopped = false
        atHome = false
        if draft != nil {
            if foreground { light.start() }
            develop()
        } else { load(landsHome: roll == nil) }
    }

    /// Stop the active develop pass without discarding the imported roll or
    /// pending edits. "Stopped" is published only after the cancelled task
    /// has released its resources and the draft has been written.
    func stop() {
        guard busy, !closing, !saving, !stopping, !stopped else { return }
        stopping = true
        let prior = work
        work = nil
        prior?.cancel()
        revision = UUID()
        busy = false
        progress = 0
        comparing = false
        retrying = false
        endGrace()
        light.pause()
        #if DEBUG
        measurements.finish(complete: false)
        #endif
        let rollID = roll?.id
        stopTask = Task { [weak self] in
            await prior?.value
            guard let self, self.stopping else { return }
            var issue: String?
            if let rollID, let draft = self.draft {
                do { try await self.files.record(draft, id: rollID) }
                catch { issue = "编辑记录尚未保存。素材副本还在，请检查可用空间后重试保存。" }
            }
            guard self.stopping else { return }
            self.stopping = false
            self.stopIssue = issue
            self.stopped = true
            self.stopTask = nil
        }
    }

    func retrySaveStopped() {
        guard stopped, !busy, !stopping, !saving, let rollID = roll?.id, let draft else { return }
        saving = true
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.files.record(draft, id: rollID)
                self.stopIssue = nil
            } catch {
                self.stopIssue = "编辑记录尚未保存。素材副本还在，请检查可用空间后重试保存。"
            }
            self.saving = false
        }
    }

    func leaveStopped(allowUnsaved: Bool = false) {
        guard stopped, !busy, !stopping, !closing, !saving else { return }
        guard stopIssue == nil || allowUnsaved else { return }
        atHome = true
        refreshAutoCandidate()
    }

    func reopenStopped() {
        guard stopped, !busy, !stopping, !closing, !saving else { return }
        atHome = false
    }

    private func load(preferred: UUID? = nil, landsHome: Bool = false) {
        guard !busy, !saving, !closing, draft == nil else { return }
        let automaticStart = autoStart
        autoStart = false
        stopped = false
        stopIssue = nil
        atHome = landsHome
        let id = UUID()
        revision = id
        busy = true
        progress = 0
        failure = nil
        let prior = work
        work = Task {
            await prior?.value
            guard id == revision else { return }
            do {
                if !started {
                    await light.reconcile()
                    try await files.begin()
                    preference = await files.loadPreference()
                    let loadedAuto = await files.loadAuto()
                    let prunedAuto = AutoPrintPlanner.prune(loadedAuto, now: Date(), calendar: .current)
                    autoState = prunedAuto
                    if prunedAuto != loadedAuto { try? await files.setAuto(prunedAuto) }
                    started = true
                }
                try Task.checkCancellation()
                if roll == nil {
                    // Cold launch always lands on the home screen. A draft is
                    // resumed only when the user picks it, so yesterday's roll
                    // never silently replaces today's photos.
                    let next: ImportedRoll?
                    if let preferred { next = try await inbox.claim(id: preferred) }
                    else { next = nil }
                    guard id == revision else {
                        if let next { try? await inbox.release(next, discard: false) }
                        return
                    }
                    if preferred != nil, next == nil { throw IntakeError.lostLease }
                    roll = next
                }
                guard let roll else {
                    refreshQueue()
                    busy = false
                    endGrace()
                    atHome = true
                    refreshAutoCandidate()
                    return
                }
                refreshQueue()
                if foreground { light.start() }
                #if DEBUG
                measurements.start(.first)
                #endif
                light.advance(.selecting, 10)
                let result = try await director.develop(roll.pairs) { [weak self] fraction in
                    Task { @MainActor in self?.update(id, .selecting, 10 + Int(fraction * 40)) }
                }
                try Task.checkCancellation()
                var initial = try PrintSession(order: Dictionary(uniqueKeysWithValues:
                    PrintLayout.allCases.map { ($0, result.indices(for: $0)) }), count: result.shots.count,
                    lockPanels: true,
                    initialMood: automaticStart ? .automatic : (preference?.suggestion ?? .automatic))
                initial.select(roll.initialLayout)
                let stored = try await files.restore(roll.id, durations: result.shots.map(\.duration))
                guard id == revision else { return }
                if let stored {
                    draft = stored
                } else {
                    let reference = result.indices(for: .triptych)[1]
                    let colors = try await matchRoll(pairs: roll.pairs, direction: result, reference: reference)
                    try Task.checkCancellation()
                    guard id == revision else { return }
                    draft = Draft(session: initial, colorPlan: colors)
                }
                direction = result
                let auto = stored == nil && initial.current.layout == .triptych
                let review = auto ? draft.map { ReviewRequest(origin: $0, alternatives: Array(result.triptychOptions.dropFirst())) } : nil
                develop(first: true, review: review)
            } catch {
                guard id == revision else { return }
                if !foreground { suspend(); return }
                busy = false
                endGrace()
                #if DEBUG
                measurements.finish(complete: false)
                #endif
                light.end(.failed)
                if roll == nil {
                    atHome = true
                    refreshQueue()
                    notify(error)
                    refreshAutoCandidate()
                } else {
                    switch error {
                    case DirectionFailure.coolingDown: failure = "手机温度偏高，稍后可以继续选片。"
                    case DirectionFailure.timedOut: failure = "选片时间过长，请稍后再试。"
                    default: failure = "这组实况暂时无法显影。请确认每张都包含至少 1.8 秒可播放的动态画面。"
                    }
                }
            }
        }
    }

    private func update(_ id: UUID, _ phase: Development.Phase, _ value: Int) {
        guard id == revision, busy, value >= progress else { return }
        progress = min(99, value)
        light.advance(phase, progress)
    }

    func undo() {
        change(restoring: draft?.session.undoFrameSlot) { $0.undo() }
    }

    func change(_ body: (inout PrintSession) -> Void) {
        change(restoring: nil, body)
    }

    private func change(restoring slot: Int?, review: ReviewRequest? = nil, _ body: (inout PrintSession) -> Void) {
        guard !remixPending, !recordingPin, !saving, !closing, !pending, let previous = edit else { return }
        guard var updated = draft else { return }
        body(&updated.session)
        draft = updated
        let next = updated.session.current
        guard next != previous else { return }
        // A pin changes editing intent, not the film. Avoid a full encode
        // and leave the previous Live Photo and save receipt available.
        if previous.locks != next.locks, previous.printed == next.printed, !busy, let roll {
            displayedEdit = next
            recordingPin = true
            let prior = work
            work = Task {
                defer { recordingPin = false }
                await prior?.value
                do { try await files.record(updated, id: roll.id) }
                catch { alert = "未能记录锁定状态，请解锁并检查可用空间。" }
            }
            return
        }
        dial.cancelPending()
        if next.layout != previous.layout { dial.fire(.latch) }
        else if next.mood != previous.mood { dial.settle(automatic: next.mood == .automatic) }
        else if next.muted != previous.muted { dial.fire(.detent) }
        // A replacement or a new key frame gets feedback only once its preview is visible.
        let sameLayout = next.layout == previous.layout
        let replacement = sameLayout && next.indices != previous.indices
        let reframed = sameLayout && (next.peaks != previous.peaks ||
            next.indices.indices.contains { next.crop(slot: $0) != previous.crop(slot: $0) })
        develop(onPreview: replacement ? .shutter : reframed ? .latch : nil, restoring: slot, review: review)
    }

    func replace(_ slot: Int) {
        guard let next = candidates(for: slot, all: false).dropFirst().first else {
            alert = "没有可替换的推荐。可查看全部底片或加照片。"
            return
        }
        choose(next, slot: slot)
    }

    func candidates(for slot: Int, all: Bool) -> [Int] {
        guard let edit, let direction, edit.indices.indices.contains(slot) else { return [] }
        if all { return Array(direction.shots.indices) }
        return [edit.indices[slot]] + direction.recommendations(for: edit, slot: slot).prefix(5)
    }

    func choose(_ candidate: Int, slot: Int) {
        change { _ = $0.choose(candidate, slot: slot) }
    }

    func strip(for slot: Int, scale: FrameStripScale) async throws -> [CGImage] {
        guard let edit, let draft, displayedEdit == edit, displayedExposures.indices.contains(slot) else {
            throw CancellationError()
        }
        let id = revision
        let exposure = displayedExposures[slot]
        let frames = try await Loupe.strip(exposure.pair.movie, scale: scale)
        try Task.checkCancellation()
        guard id == revision else { throw CancellationError() }
        let result = try await renderer.strip(frames, grade: exposure.grade, mood: edit.mood, process: draft.filmProcess)
        try Task.checkCancellation()
        guard id == revision, !closing else { throw CancellationError() }
        return result
    }

    func proxy(for slot: Int) async throws -> CGImage {
        guard let edit, let draft, displayedEdit == edit, displayedExposures.indices.contains(slot) else {
            throw CancellationError()
        }
        let id = revision
        let exposure = displayedExposures[slot]
        let result = try await renderer.proxy(exposure, mood: edit.mood, process: draft.filmProcess)
        try Task.checkCancellation()
        guard id == revision, !closing else { throw CancellationError() }
        return result
    }

    func movie(for index: Int) -> URL? {
        guard let roll, roll.pairs.indices.contains(index) else { return nil }
        return roll.pairs[index].movie
    }

    /// Run the same framing pass used by the print, on a disposable copy of
    /// the edit. Scrubbing must not add undo steps or change the saved print.
    func framing(at seconds: Double?, slot: Int, source: CGSize) async throws -> CGRect {
        guard let roll, let direction, let draft,
              draft.session.current.indices.indices.contains(slot) else { throw FilmError.invalidPlan }
        var session = draft.session
        let tag = revision
        let current = session.current
        let index = current.indices[slot]
        session.setPeak(seconds, slot: slot, duration: direction.shots[index].duration)
        guard session.current.peaks[index] == seconds else { throw FilmError.invalidPlan }
        let detected = try await director.reframed(direction, for: session.current, pairs: roll.pairs,
                                                    checkMotion: draft.colorPlan != nil)
        try Task.checkCancellation()
        guard revision == tag, edit == current, adjusting == slot else { throw CancellationError() }
        let framing = draft.restoringFocus(in: detected, for: session.current)
        let (plan, _) = try await compose(session.current, framing: framing, pairs: roll.pairs, draft: draft, automatic: direction)
        try Task.checkCancellation()
        guard revision == tag, edit == current, adjusting == slot else { throw CancellationError() }
        let panels = plan.frames
        guard panels.indices.contains(slot) else { throw FilmError.invalidPlan }
        if let geometry = plan.exposures[slot].geometry {
            return geometry.resolve(session.current.crop(slot: slot)).visible
        }
        let chosen = framing.shots[index]
        return try PrintGeometry.visibleSource(in: source, panel: panels[slot],
                                               protectedArea: chosen.protectedArea, focalArea: chosen.focalArea)
    }

    func seek(_ seconds: Double?, slot: Int) {
        guard let edit, let direction, edit.indices.indices.contains(slot) else { return }
        let duration = direction.shots[edit.indices[slot]].duration
        change { $0.setPeak(seconds, slot: slot, duration: duration) }
    }

    private func develop(first: Bool = false, onPreview: Dial.Pulse? = nil, restoring slot: Int? = nil, review request: ReviewRequest? = nil) {
        guard let direction, let draft, let roll else { return }
        let edit = draft.session.current
        let audio = hasSound ? soundSlot : nil
        let id = UUID()
        revision = id
        let prior = work
        if !first { prior?.cancel() }
        // A deliberate remix is speculative until its new pair passes preflight.
        // The last known good print can be restored without a second render.
        var previous: LastPrint?
        if !first, request != nil, let folder, let pair, let live, let preview, let previewRecipe {
            previous = LastPrint(folder: folder, pair: pair, photo: live, preview: preview,
                                 recipe: previewRecipe, frames: displayedPanels, exposures: displayedExposures,
                                 review: review, improvedFrom: improvedFrom)
        }
        let fallback = previous
        unconfirmedOrigin = fallback == nil ? nil : request?.origin
        let old = folder
        folder = nil
        playing = false
        live = nil
        pair = nil
        saveNotice = nil
        frameNotice = nil
        previewRecipe = nil
        #if DEBUG
        if !first { measurements.start(.edit) }
        #endif
        review = nil
        improvedFrom = nil
        comparing = false
        retrying = false
        progress = first ? 50 : 0
        busy = true
        failure = nil
        work = Task {
            await prior?.value
            if fallback == nil { await files.retire(old) }
            defer {
                if let fallback, folder != fallback.folder {
                    Task { await files.retire(fallback.folder) }
                }
            }
            var building: URL?
            do {
                // Serialize checkpoints as well as renders. An interrupted edit still survives suspension.
                if fallback == nil { try await files.record(draft, id: roll.id) }
                try Task.checkCancellation()
                if !first { try await Task.sleep(for: .milliseconds(65)) }
                update(id, .aligning, 52)
                let detected = try await director.reframed(direction, for: edit, pairs: roll.pairs,
                                                             checkMotion: draft.colorPlan != nil)
                try Task.checkCancellation()
                guard id == revision else { return }
                let framing = draft.restoringFocus(in: detected, for: edit)
                let (plan, recipe) = try await compose(edit, framing: framing, pairs: roll.pairs, draft: draft, automatic: direction)
                try Task.checkCancellation()
                guard revision == id else { return }
                let image = try await renderer.preview(plan, mood: edit.mood)
                try Task.checkCancellation()
                guard revision == id else { return }
                displayedPanels = plan.frames
                displayedExposures = plan.exposures
                displayedEdit = edit
                // Keep the saved label stable even when switching before the
                // paired movie has finished rendering.
                previewRecipe = recipe
                preview = image
                if foreground, let onPreview { dial.fire(onPreview) }
                #if DEBUG
                measurements.preview()
                #endif
                update(id, .printing, 70)
                if !first { try await Task.sleep(for: .milliseconds(360)) }
                let directory = try await files.folder()
                building = directory
                try Task.checkCancellation()
                let result = try await renderer.render(
                    plan, mood: edit.mood, audioIndex: audio, directory: directory,
                    onRetry: { [weak self] in
                        Task { @MainActor in
                            guard let self, self.revision == id, self.busy else { return }
                            self.retrying = true
                            #if DEBUG
                            self.measurements.retry()
                            #endif
                        }
                    },
                    progress: { [weak self] fraction in
                        Task { @MainActor in self?.update(id, .printing, 70 + Int(28 * fraction)) }
                    })
                try Task.checkCancellation()
                guard id == revision else { throw CancellationError() }
                let photo = try await library.preflight(result)
                try Task.checkCancellation()
                guard id == revision else { throw CancellationError() }
                let assessment = await plan.assess(result, edit: edit, direction: direction)
                try Task.checkCancellation()
                guard id == revision else { return }
                var accepted = false
                if let request, let assessment, foreground, !retrying, !ProcessInfo.processInfo.isLowPowerModeEnabled {
                    comparing = true
                    if let better = try? await director.challenger(request: request, baseline: draft, plan: plan,
                                                                  original: assessment, pairs: roll.pairs,
                                                                  direction: direction, renderer: renderer) {
                        try Task.checkCancellation()
                        guard id == revision else { return }
                        accepted = await improve(better, original: assessment, direction: direction,
                                                 id: id, roll: roll, directory: directory)
                    }
                    try Task.checkCancellation()
                    guard id == revision else { return }
                    comparing = false
                }
                if !accepted, fallback != nil {
                    try await files.record(draft, id: roll.id)
                    try Task.checkCancellation()
                    guard revision == id else { return }
                }
                if accepted { Task { await files.discard(result, in: directory) } }
                unconfirmedOrigin = nil
                folder = directory
                if !accepted {
                    review = assessment
                    pair = result
                    live = photo
                }
                if let notice = appendNotice, notice.id == roll.id {
                    frameNotice = "已加入 " + String(roll.pairs.count - notice.previous) + " 张 · 共 " + String(roll.pairs.count) + " 张"
                    appendNotice = nil
                } else if accepted {
                    frameNotice = "已优化搭配，可撤销"
                } else if request != nil && !first && request?.origin.session.current == edit {
                    frameNotice = assessment == nil || ProcessInfo.processInfo.isLowPowerModeEnabled || retrying
                        ? "保留原版，暂未比较其他方案" : "已检查搭配，保留原版"
                }
                if foreground, let slot, edit.indices.indices.contains(slot) {
                    let index = edit.indices[slot]
                    let time = edit.peaks[index] ?? direction.shots[index].peak
                    let value = time.formatted(.number.precision(.fractionLength(2)))
                    frameNotice = "第 \(slot + 1) 格已回到 \(value) 秒"
                }
                progress = 100
                busy = false
                #if DEBUG
                measurements.finish(complete: true)
                #endif
                light.end(.ready)
                endGrace()
                if !foreground { releasePreviews() }
                if first { dial.fire(.eject) }
            } catch {
                await files.retire(building)
                guard revision == id else { return }
                comparing = false
                unconfirmedOrigin = nil
                if let fallback, let request {
                    self.draft = request.origin
                    folder = fallback.folder
                    pair = fallback.pair
                    live = fallback.photo
                    preview = fallback.preview
                    previewRecipe = fallback.recipe
                    displayedEdit = request.origin.session.current
                    displayedPanels = fallback.frames
                    displayedExposures = fallback.exposures
                    review = fallback.review
                    improvedFrom = fallback.improvedFrom
                    busy = false
                    endGrace()
                    light.end(.failed)
                    #if DEBUG
                    measurements.finish(complete: false)
                    #endif
                    alert = "这次搭配未能完成，已保留原版。可以重新搭配或手动换片。"
                    return
                }
                if !foreground { suspend(); return }
                busy = false
                endGrace()
                #if DEBUG
                measurements.finish(complete: false)
                #endif
                light.end(.failed)
                switch error {
                case FilmError.coolingDown: failure = "手机温度偏高，请稍后继续显影。"
                case FilmError.unsupportedTiming: failure = "动态时间不足，请撤销或换一个时刻。"
                case FilmError.missingAudio: failure = "无法保留原声。可切换静音后重试。"
                case FilmError.invalidPair, PhotoIssue.invalid, PhotoIssue.loading: failure = "未通过实况配对检查。原片还在，请重试。"
                case FilmError.timedOut: failure = "合成实况用时过长。请稍后重试。"
                default:
                    if !UIApplication.shared.isProtectedDataAvailable {
                        failure = "请解锁 iPhone 后继续显影。"
                    } else {
                        switch RenderRecovery(error) {
                        case .mediaReset: failure = "系统媒体服务中断，实况未生成。请稍后重试。"
                        case .memory: failure = "可用内存不足，实况未生成。请稍后重试。"
                        case .codecBusy: failure = "系统正在处理其他视频。请稍后重试。"
                        case .storage: failure = "存储空间不足。请腾出空间后重试。"
                        case .access: failure = "暂时无法读写显影文件。请稍后重试。"
                        case .decode: failure = "无法读取部分动态画面。请重试或重新选片。"
                        case .encode: failure = "无法写入实况视频。请重试。"
                        case .other: failure = "未能完成实况合成。原片还在，请重试。"
                        }
                    }
                }
            }
        }
    }

    /// The first pair remains available until a second encoded cover wins.
    private func improve(_ option: ReviewedPrint, original: ProofReview, direction: Direction,
                         id: UUID, roll: ImportedRoll, directory: URL) async -> Bool {
        let edit = option.draft.session.current
        let lead = edit.layout == .triptych ? 1 : 0
        let audio = !edit.muted && direction.shots[edit.indices[lead]].hasAudio ? lead : nil
        do {
            let result = try await renderer.render(option.plan, mood: edit.mood, audioIndex: audio,
                                                   directory: directory, progress: { _ in })
            var keep = false
            defer {
                if !keep { Task { await files.discard(result, in: directory) } }
            }
            try Task.checkCancellation()
            guard revision == id, let assessment = await option.plan.assess(result, edit: edit, direction: direction),
                  revision == id, assessment.improves(original) else { return false }
            let photo = try await library.preflight(result)
            try Task.checkCancellation()
            guard revision == id else { return false }
            try await files.record(option.draft, id: roll.id)
            guard revision == id, !Task.isCancelled else { return false }
            keep = true
            draft = option.draft
            displayedEdit = edit
            displayedPanels = option.plan.frames
            displayedExposures = option.plan.exposures
            previewRecipe = option.recipe
            preview = option.preview
            pair = result
            live = photo
            review = assessment
            improvedFrom = original.score
            return true
        } catch { return false }
    }

    func save() {
        guard !recordingPin, !saving, !saved, !pending, !busy, !closing, live != nil,
              let pair, let roll, let recipe = previewRecipe,
              var copy = draft else { return }
        playing = false
        frameNotice = nil
        saving = true
        Task {
            defer { saving = false }
            copy.pending = recipe
            do {
                try await files.record(copy, id: roll.id)
                let created = try await library.save(pair)
                if let created { await recordAutoOutput(created) }
                copy.resolveSave(alreadySaved: true)
                if foreground { saveNotice = UUID() }
                dial.fire(.saved)
                if var value = preference, !updatingPreference {
                    value.record(copy.session.current.mood)
                    do {
                        try await files.setPreference(value)
                        preference = value
                    } catch { alert = "作品已保存，本次氛围偏好未能记下。" }
                }
            } catch {
                copy.resolveSave(alreadySaved: false)
                notify(error)
            }
            draft = copy
            do { try await files.record(copy, id: roll.id) }
            catch { alert = "未能记录保存状态。请先在「照片」确认是否已有成片。" }
        }
    }

    func resolveSave(alreadySaved: Bool) {
        guard let roll, var copy = draft, pending, !saving, !closing else { return }
        copy.resolveSave(alreadySaved: alreadySaved)
        saving = true
        Task {
            defer { saving = false }
            do {
                try await files.record(copy, id: roll.id)
                draft = copy
            } catch { alert = "暂时无法更新记录，请稍后重试。" }
        }
    }

    @concurrent private static func queueThumbnail(_ image: CGImage?) async -> CGImage? {
        guard let image, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: 81, height: 144, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: space,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        bitmap.interpolationQuality = .high
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 81, height: 144))
        return bitmap.makeImage()
    }

    private enum Finish {
        case discard
        case keep
        case switchTo(UUID)
    }

    func finish() { finish(.discard) }

    func returnHomeKeepingDraft() { finish(.keep) }

    func finish(switchingTo next: UUID) { finish(.switchTo(next)) }

    private func finish(_ mode: Finish) {
        guard !saving, !closing, let roll else { return }
        closing = true
        let pendingStop = stopTask
        stopTask = nil
        stopping = false
        stopped = false
        stopIssue = nil
        if let original = unconfirmedOrigin {
            draft = original
            unconfirmedOrigin = nil
            previewRecipe = nil
        }
        let keepsRoll: Bool
        switch mode {
        case .discard: keepsRoll = false
        case .keep, .switchTo: keepsRoll = true
        }
        let match = previewSaved
        let image = keepsRoll && match != nil ? preview : nil
        let mood = match != nil ? edit?.mood : nil
        dial.cancelPending()
        saveNotice = nil
        frameNotice = nil
        #if DEBUG
        measurements.finish(complete: false)
        #endif
        endGrace()
        query = UUID()
        revision = UUID()
        playing = false
        light.end(.paused)
        work?.cancel()
        Task {
            await work?.value
            await pendingStop?.value
            do {
                let replacement: ImportedRoll?
                let thumbnail = await Self.queueThumbnail(image)
                switch mode {
                case .switchTo(let next):
                    if let draft { try await files.record(draft, id: roll.id) }
                    replacement = try await inbox.switchRoll(from: roll, to: next)
                case .keep:
                    if let draft { try await files.record(draft, id: roll.id) }
                    try await inbox.release(roll, discard: false)
                    replacement = nil
                case .discard:
                    try await inbox.release(roll, discard: true)
                    replacement = nil
                }
                await renderer.clearPreview()
                await director.clearFocusCache()
                if !keepsRoll { await files.forget(roll.id) }
                queued = []
                live = nil
                preview = nil
                displayedPanels = []
                displayedExposures = []
                displayedEdit = nil
                pair = nil
                previewRecipe = nil
                await files.retire(folder)
                folder = nil
                direction = nil
                recentBoards = []
                review = nil
                improvedFrom = nil
                draft = nil
                recentRolls.removeAll { $0.id == roll.id || $0.id == replacement?.id }
                if keepsRoll {
                    recentRolls.insert(RecentRoll(id: roll.id, count: roll.pairs.count,
                                                  wasSaved: match, mood: mood, thumbnail: thumbnail), at: 0)
                    if recentRolls.count > 12 { recentRolls.removeLast() }
                }
                previousRoll = keepsRoll ? roll.id : nil
                self.roll = replacement
                focused = false
                adjusting = nil
                failure = nil
                busy = false
                closing = false
                switch mode {
                case .switchTo:
                    if foreground { load() } else { atHome = false }
                case .keep, .discard:
                    atHome = true
                    refreshQueue()
                    refreshAutoCandidate()
                }
            } catch {
                busy = false
                closing = false
                switch mode {
                case .switchTo:
                    autoStart = false
                    refreshQueue()
                    offerSettings = false
                    alert = "暂时无法切换。这组草稿还在，请稍后重试。"
                    if foreground, live == nil, failure == nil { resume() }
                case .keep:
                    failure = "暂时无法回到首页。这组草稿还在，请稍后重试。"
                case .discard:
                    failure = "未能更新本地草稿，请解锁并重试。"
                }
            }
        }
    }
}
