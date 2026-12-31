import AgentHarness
import FilmRenderer
import Foundation
import LiveActivityKit
import MediaEngine
import Observation
import Photos
import UIKit

@MainActor @Observable
final class Room {
    private let inbox = ImportStore()
    private let library = PhotoLibrary()
    private let files = ProofFiles()
    private let light = DevelopmentLight()
    private let director = LocalDirector()
    private let renderer = DarkroomRenderer()
    let dial = Dial()
    private var roll: ImportedRoll?
    private var started = false
    private var foreground = false
    private var revision = UUID()
    private var work: Task<Void, Never>?
    private var folder: URL?
    private var pair: LivePair?
    private var printedRecipe: PrintRecipe?
    private(set) var direction: Direction?
    private(set) var draft: Draft?
    private(set) var preview: CGImage?
    private(set) var displayedPanels: [CGRect] = []
    private(set) var displayedEdit: PrintEdit?
    private(set) var live: PHLivePhoto?
    private(set) var progress = 0
    private(set) var busy = false
    private(set) var saving = false
    private(set) var closing = false
    private(set) var failure: String?
    var offerSettings = false
    var picker = false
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
    private var query = UUID()
    private var grace: UIBackgroundTaskIdentifier = .invalid
    var count: Int { roll?.pairs.count ?? 0 }
    var edit: PrintEdit? { draft?.session.current }
    var saved: Bool {
        guard let edit, let recipe = printedRecipe else { return false }
        return draft?.saved[edit.layout] == recipe
    }
    var soundSlot: Int? {
        guard let edit, let direction else { return nil }
        let lead = edit.layout == .triptych ? 1 : 0
        return direction.shots[edit.indices[lead]].hasAudio ? lead : nil
    }
    var hasSound: Bool { soundSlot != nil && edit?.muted == false }
    var pending: Bool { draft?.pending != nil || draft?.priorWrite == true }

    func active() {
        foreground = true
        endGrace()
        dial.prepare()
        if roll != nil { refreshQueue() }
        guard !closing, !saving, !picker, !busy else { return }
        if roll == nil { load() }
        else if live == nil && failure == nil { resume() }
    }

    func background() {
        foreground = false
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
        busy = false
        releasePreviews()
        light.pause()
    }

    private func refreshQueue() {
        let stamp = UUID()
        query = stamp
        Task {
            guard let ids = try? await inbox.pending(), stamp == query, roll != nil else { return }
            queued = ids
            if !ids.isEmpty { focused = false }
        }
    }

    func picked(_ result: Result<Void, Error>?) {
        picker = false
        switch result {
        case .success: load()
        case .failure(let error): notify(error)
        case nil: break
        }
    }

    private func notify(_ error: Error) {
        offerSettings = false
        switch error {
        case PhotoIssue.denied:
            offerSettings = true
            alert = saving ? "作品还在。请在系统设置中允许 Triptych 添加照片。" : "可以从相册手选实况，或在设置中允许读取今天的照片。"
        case PhotoIssue.insufficient(let n):
            alert = "今天可见的实况有 \(n) 张。可以从相册再选几张，凑足 3 张。"
        case PhotoIssue.saving: alert = "照片没有存入，作品还在。请检查剩余空间后再试。"
        case let intake as IntakeError: alert = intake.localizedDescription
        default: alert = "暂时读不到完整实况。请先在「照片」下载原片，再从相册选择。"
        }
    }

    func resume() {
        guard !saving, !closing, !busy else { return }
        if draft != nil {
            if foreground { light.start() }
            develop()
        } else { load() }
    }

    private func load(today: Bool = false, preferred: UUID? = nil) {
        guard !busy, !saving, !closing, draft == nil else { return }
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
                    started = true
                }
                try Task.checkCancellation()
                if today { try await library.today(into: inbox) }
                try Task.checkCancellation()
                if roll == nil {
                    let next: ImportedRoll?
                    if let preferred { next = try await inbox.claim(id: preferred) }
                    else { next = try await inbox.claim() }
                    guard id == revision else {
                        if let next { try? await inbox.release(next, discard: false) }
                        return
                    }
                    roll = next
                }
                guard let roll else {
                    busy = false
                    endGrace()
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
                let initial = try PrintSession(order: Dictionary(uniqueKeysWithValues:
                    PrintLayout.allCases.map { ($0, result.indices(for: $0)) }), count: result.shots.count)
                let stored = try await files.restore(roll.id, durations: result.shots.map(\.duration))
                guard id == revision else { return }
                draft = stored ?? Draft(session: initial)
                direction = result
                develop(first: true)
            } catch {
                guard id == revision else { return }
                if !foreground { suspend(); return }
                busy = false
                endGrace()
                #if DEBUG
                measurements.finish(complete: false)
                #endif
                light.end(.failed)
                if roll == nil { notify(error) }
                else {
                    switch error {
                    case DirectionFailure.coolingDown: failure = "手机温度偏高，稍后可以继续选片。"
                    case DirectionFailure.timedOut: failure = "选片时间过长，请稍后再试。"
                    default: failure = "这组实况暂时无法显影。请确认每张都包含至少 1.8 秒可播放的动态画面。"
                    }
                }
            }
        }
    }

    func today() { load(today: true) }

    private func update(_ id: UUID, _ phase: Development.Phase, _ value: Int) {
        guard id == revision, busy, value >= progress else { return }
        progress = min(99, value)
        light.advance(phase, progress)
    }

    func change(_ body: (inout PrintSession) -> Void) {
        guard !saving, !closing, !pending, let previous = edit else { return }
        guard var updated = draft else { return }
        body(&updated.session)
        draft = updated
        guard edit != previous else { return }
        if edit?.layout != previous.layout { dial.fire(.latch) }
        else if edit?.mood != previous.mood { dial.fire(.detent) }
        else { dial.fire(.shutter) }
        develop()
    }

    func replace(_ slot: Int) {
        guard let edit, let direction, edit.indices.indices.contains(slot) else { return }
        let choices = direction.alternatives(for: edit.indices[slot])
        var changed = false
        change { changed = $0.replace(slot: slot, alternatives: choices) }
        if !changed { adjusting = slot }
    }

    func movie(for index: Int) -> URL? {
        guard let roll, roll.pairs.indices.contains(index) else { return nil }
        return roll.pairs[index].movie
    }

    /// Run the same framing pass used by the print, on a disposable copy of
    /// the edit. Scrubbing must not add undo steps or change the saved print.
    func framing(at seconds: Double, slot: Int, source: CGSize) async throws -> CGRect {
        guard let roll, let direction, var session = draft?.session,
              session.current.indices.indices.contains(slot) else { throw FilmError.invalidPlan }
        let tag = revision
        let current = session.current
        let index = current.indices[slot]
        let shot = direction.shots[index]
        if seconds != (current.peaks[index] ?? shot.peak) {
            session.setPeak(seconds, slot: slot, duration: shot.duration)
            guard session.current.peaks[index] == seconds else { throw FilmError.invalidPlan }
        }
        let framing = try await director.reframed(direction, for: session.current, pairs: roll.pairs)
        try Task.checkCancellation()
        guard revision == tag, edit == current, adjusting == slot else { throw CancellationError() }
        let (plan, _) = try await compose(session.current, framing: framing, pairs: roll.pairs,
                                          saved: draft?.saved[current.layout], pending: draft?.pending)
        try Task.checkCancellation()
        guard revision == tag, edit == current, adjusting == slot else { throw CancellationError() }
        let panels = plan.frames
        guard panels.indices.contains(slot) else { throw FilmError.invalidPlan }
        let chosen = framing.shots[index]
        return try PrintGeometry.visibleSource(in: source, panel: panels[slot],
                                               protectedArea: chosen.protectedArea, focalArea: chosen.focalArea)
    }

    func seek(_ seconds: Double, slot: Int) {
        guard let edit, let direction, edit.indices.indices.contains(slot) else { return }
        let duration = direction.shots[edit.indices[slot]].duration
        change { $0.setPeak(seconds, slot: slot, duration: duration) }
    }

    private func develop(first: Bool = false) {
        guard let direction, let draft, let roll else { return }
        let edit = draft.session.current
        let audio = hasSound ? soundSlot : nil
        let id = UUID()
        revision = id
        let prior = work
        if !first { prior?.cancel() }
        let old = folder
        folder = nil
        playing = false
        live = nil
        pair = nil
        printedRecipe = nil
        #if DEBUG
        if !first { measurements.start(.edit) }
        #endif
        progress = first ? 50 : 0
        busy = true
        failure = nil
        work = Task {
            await prior?.value
            await files.retire(old)
            var building: URL?
            do {
                // Serialize checkpoints as well as renders. An interrupted edit still survives suspension.
                try await files.record(draft, id: roll.id)
                try Task.checkCancellation()
                if !first { try await Task.sleep(for: .milliseconds(65)) }
                update(id, .aligning, 52)
                let framing = try await director.reframed(direction, for: edit, pairs: roll.pairs)
                try Task.checkCancellation()
                guard id == revision else { return }
                let (plan, recipe) = try await compose(edit, framing: framing, pairs: roll.pairs,
                                                       saved: draft.saved[edit.layout], pending: draft.pending)
                try Task.checkCancellation()
                guard revision == id else { return }
                let image = try await renderer.preview(plan, mood: edit.mood)
                try Task.checkCancellation()
                guard revision == id else { return }
                displayedPanels = plan.frames
                displayedEdit = edit
                preview = image
                #if DEBUG
                measurements.preview()
                #endif
                update(id, .printing, 70)
                if !first { try await Task.sleep(for: .milliseconds(360)) }
                let directory = try await files.folder()
                building = directory
                try Task.checkCancellation()
                let result = try await renderer.render(plan, mood: edit.mood, audioIndex: audio,
                                                       directory: directory) { [weak self] fraction in
                    Task { @MainActor in self?.update(id, .printing, 70 + Int(28 * fraction)) }
                }
                let photo = try await library.preflight(result)
                try Task.checkCancellation()
                guard id == revision else { throw CancellationError() }
                folder = directory
                printedRecipe = recipe
                pair = result
                live = photo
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
                default: failure = "显影未完成。请解锁并检查可用空间，再试一次。"
                }
            }
        }
    }

    func save() {
        guard !saving, !saved, !pending, !busy, !closing, live != nil,
              let pair, let roll, let edit, let recipe = printedRecipe,
              var copy = draft else { return }
        playing = false
        saving = true
        Task {
            defer { saving = false }
            copy.pending = recipe
            do {
                try await files.record(copy, id: roll.id)
                try await library.save(pair)
                copy.saved[edit.layout] = recipe
                dial.fire(.saved)
            } catch { notify(error) }
            copy.pending = nil
            draft = copy
            do { try await files.record(copy, id: roll.id) }
            catch { alert = "未能记录保存状态。请先在「照片」确认是否已有成片。" }
        }
    }

    func resolveSave(alreadySaved: Bool) {
        guard let roll, var copy = draft, let edit, pending, !saving, !closing else { return }
        let recipe = copy.pending
        copy.priorWrite = false
        copy.pending = nil
        if alreadySaved, let recipe { copy.saved[edit.layout] = recipe }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await files.record(copy, id: roll.id)
                draft = copy
            } catch { alert = "暂时无法更新记录，请稍后重试。" }
        }
    }

    func finish(switchingTo next: UUID? = nil) {
        guard !saving, !closing, let roll else { return }
        closing = true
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
            do {
                if next != nil, let draft { try await files.record(draft, id: roll.id) }
                try await inbox.release(roll, discard: next == nil)
                await renderer.clearPreview()
                await director.clearFocusCache()
                if next == nil { await files.forget(roll.id) }
                queued = []
                live = nil
                preview = nil
                displayedPanels = []
                displayedEdit = nil
                pair = nil
                printedRecipe = nil
                await files.retire(folder)
                folder = nil
                direction = nil
                draft = nil
                self.roll = nil
                focused = false
                adjusting = nil
                failure = nil
                busy = false
                closing = false
                if foreground { load(preferred: next) }
            } catch {
                busy = false
                closing = false
                failure = "未能更新本地草稿，请解锁并重试。"
            }
        }
    }
}

/// A previously saved or pending print must reopen with its own framing.
/// Only a new composition may choose a different split between panels.
@concurrent private func compose(
    _ edit: PrintEdit, framing: Direction, pairs: [LivePair], saved: PrintRecipe?, pending: PrintRecipe?
) async throws -> (PrintComposition, PrintRecipe) {
    try Task.checkCancellation()
    guard pairs.count == framing.shots.count,
          let original = PrintRecipe(edit, in: framing) else { throw FilmError.invalidPlan }
    let exposures = edit.indices.map { index in
        let shot = framing.shots[index]
        return Exposure(pair: pairs[index], peak: edit.peaks[index] ?? shot.peak,
                        protectedArea: shot.protectedArea, prefersPortrait: shot.prefersPortrait,
                        focalArea: shot.focalArea)
    }
    let keepOriginal = [saved, pending].contains { recipe in
        if let recipe { original.matchesFraming(of: recipe) } else { false }
    }
    let sizes = keepOriginal ? [] : edit.indices.compactMap { framing.shots[$0].uprightSize }
    let plan = PrintComposition(layout: edit.layout, exposures: exposures, sizes: sizes)
    guard let panels = plan.adjustedPanels else { return (plan, original) }
    guard let recipe = PrintRecipe(edit, in: framing, adjustedPanels: panels) else { throw FilmError.invalidPlan }
    return (plan, recipe)
}
