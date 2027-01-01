import Foundation

/// Indices are local to one immutable import. No Photos identifiers or image data are persisted.
public struct PrintEdit: Codable, Sendable, Equatable {
    public let layout: PrintLayout
    public fileprivate(set) var indices: [Int]
    public fileprivate(set) var peaks: [Int: Double] = [:]
    public fileprivate(set) var mood: Mood = .automatic
    public fileprivate(set) var muted = false
    /// These indices select the initial panel geometry, independent of later replacements.
    public fileprivate(set) var framingSources: [Int]?
    fileprivate var crops: [Int: TileCrop]?
    // Pins belong to a layout, never to its exported pixels or Photos receipt.
    fileprivate var pinned: Set<Int>?
    public var locks: Set<Int> { pinned ?? [] }

    public func accepts(_ selection: [Int]) -> Bool {
        indices.count == selection.count && Set(selection).count == indices.count
            && locks.allSatisfy { indices.indices.contains($0) && indices[$0] == selection[$0] }
    }

    fileprivate var parked: [Int: Double]?

    /// The thumbnail drawer includes hidden sources, whose edits are not printed.
    public func selectedTime(for index: Int) -> Double? {
        peaks[index] ?? parked?[index]
    }

    public func crop(slot: Int) -> TileCrop? {
        guard indices.indices.contains(slot) else { return nil }
        return crops?[indices[slot]]
    }

    /// Edits on hidden alternatives must not invalidate a confirmed Photos write.
    public var printed: Self {
        var copy = self
        // The recipe records actual adjusted panels. The source of the guide
        // is only an editing aid, not another rendered pixel dependency.
        copy.framingSources = nil
        copy.parked = nil
        copy.pinned = nil
        copy.crops = crops?.filter { indices.contains($0.key) }
        if copy.crops?.isEmpty == true { copy.crops = nil }
        return copy
    }

    fileprivate mutating func move(to selection: [Int]) {
        var all = parked ?? [:]
        for (i, time) in peaks { all[i] = time }
        indices = selection
        peaks = all.filter { selection.contains($0.key) }
        parked = all.filter { !selection.contains($0.key) }
        if parked?.isEmpty == true { parked = nil }
    }

    fileprivate func valid(count: Int, durations: [Double]?) -> Bool {
        locks.allSatisfy(indices.indices.contains) && layout.slots.contains(indices.count) && Set(indices).count == indices.count
            && indices.allSatisfy { (0..<count).contains($0) }
            && (framingSources.map { ids in
                ids.count == indices.count && Set(ids).count == ids.count
                    && ids.allSatisfy { (0..<count).contains($0) }
            } ?? true)
            && (crops?.allSatisfy { (0..<count).contains($0.key) && $0.value.isValid } ?? true)
            && (parked?.allSatisfy { key, time in
                (0..<count).contains(key) && !indices.contains(key) && time.isFinite && time >= 0.9
                    && (durations.map { time <= $0[key] - 0.9 } ?? true)
            } ?? true)
            && peaks.allSatisfy { key, value in
                indices.contains(key) && value.isFinite && value >= 0.9
                    && (durations.map { value <= $0[key] - 0.9 } ?? true)
            }
    }
}

public struct PrintSession: Codable, Sendable, Equatable {
    public private(set) var current: PrintEdit
    private var others: [PrintLayout: PrintEdit]
    private var history: [PrintLayout: [PrintEdit]] = [:]
    private var count: Int

    public init(order: [PrintLayout: [Int]], count: Int, lockPanels: Bool = false,
                initialMood: Mood = .automatic) throws {
        guard Journey.size.contains(count) else { throw ImportFailure.count(count) }
        var edits = [PrintLayout: PrintEdit]()
        for layout in PrintLayout.allCases {
            var edit = PrintEdit(layout: layout, indices: order[layout] ?? [])
            edit.mood = initialMood
            if lockPanels { edit.framingSources = edit.indices }
            guard edit.valid(count: count, durations: nil) else { throw ImportFailure.unavailable }
            edits[layout] = edit
        }
        guard let first = edits.removeValue(forKey: .triptych) else { throw ImportFailure.unavailable }
        self.current = first
        self.others = edits
        self.count = count
    }

    /// A menu caption can describe an edit before reopening its media. It
    /// cannot attest to the availability of a frame or a Photos transaction.
    public struct Summary: Sendable, Equatable {
        public let count: Int
        public let layout: PrintLayout
        public let mood: Mood
    }

    public var summary: Summary? {
        guard validSelection(durations: nil) else { return nil }
        return Summary(count: count, layout: current.layout, mood: current.mood)
    }

    public func isValid(durations: [Double]) -> Bool {
        durations.count == count && validSelection(durations: durations)
    }

    private func validSelection(durations: [Double]?) -> Bool {
        guard Journey.size.contains(count),
              current.valid(count: count, durations: durations),
              others.count == PrintLayout.allCases.count - 1, others[current.layout] == nil
        else { return false }
        return others.allSatisfy { $0.key == $0.value.layout && $0.value.valid(count: count, durations: durations) }
            && history.allSatisfy { layout, stack in
                stack.count <= 30 && stack.allSatisfy { $0.layout == layout && $0.valid(count: count, durations: durations) }
            }
    }

    /// A read-only snapshot for the layout picker. Switching the live session
    /// just to draw a mark would also change its undo target.
    public func edit(for layout: PrintLayout) -> PrintEdit? {
        layout == current.layout ? current : others[layout]
    }

    public mutating func select(_ layout: PrintLayout) {
        guard let next = others.removeValue(forKey: layout) else { return }
        others[current.layout] = current
        current = next
    }

    public enum UndoKind: Sendable, Equatable { case replacement, mood, frame, sound, crop, lock }

    /// Inspect the actual undo stack so an open draft and a restored one
    /// describe the same operation, without persisting a second history.
    public var undoKind: UndoKind? {
        guard let last = history[current.layout]?.last else { return nil }
        if last.indices != current.indices { return .replacement }
        if last.locks != current.locks { return .lock }
        if last.crops != current.crops { return .crop }
        if last.peaks != current.peaks { return .frame }
        if last.mood != current.mood { return .mood }
        if last.muted != current.muted { return .sound }
        return nil
    }

    /// A replaced photo may also lose an override. Only announce an actual
    /// frame undo, and only when there is one unambiguous panel.
    public var undoFrameSlot: Int? {
        guard undoKind == .frame, let last = history[current.layout]?.last else { return nil }
        let changed = current.indices.indices.filter { slot in
            let index = current.indices[slot]
            return last.peaks[index] != current.peaks[index]
        }
        return changed.count == 1 ? changed.first : nil
    }

    public var canUndo: Bool { undoKind != nil }
    public mutating func undo() {
        if let edit = history[current.layout]?.popLast() { current = edit }
    }

    private mutating func change(_ body: (inout PrintEdit) -> Void) {
        let prior = current
        body(&current)
        guard prior != current else { return }
        history[current.layout, default: []].append(prior)
        if history[current.layout, default: []].count > 30 { history[current.layout]?.removeFirst() }
    }

    public mutating func setMood(_ mood: Mood) { change { $0.mood = mood } }
    /// Every preview in the same gesture branches from the touch-down copy.
    /// Do not rewind if a different edit or a layout change intervened.
    public mutating func setMood(_ mood: Mood, startingAt origin: Self) {
        var expected = origin
        expected.setMood(current.mood)
        guard expected == self, current.mood != mood else { return }
        self = origin
        setMood(mood)
    }

    public mutating func toggleMute() { change { $0.muted.toggle() } }

    /// A manual choice stays explicit even if its time equals the suggestion.
    /// Passing nil removes only this source's override and restores automatic focus.
    public mutating func setPeak(_ seconds: Double?, slot: Int, duration: Double) {
        guard current.indices.indices.contains(slot) else { return }
        if let seconds {
            guard seconds.isFinite, duration.isFinite,
                  seconds >= 0.9, seconds <= duration - 0.9 else { return }
        }
        change { $0.peaks[$0.indices[slot]] = seconds }
    }

    public mutating func setCrop(_ crop: TileCrop?, slot: Int) {
        guard current.indices.indices.contains(slot), crop?.isValid != false else { return }
        change { edit in
            var values = edit.crops ?? [:]
            values[edit.indices[slot]] = crop
            edit.crops = values.isEmpty ? nil : values
        }
    }

    public mutating func restorePanel(_ slot: Int) {
        guard current.indices.indices.contains(slot) else { return }
        change { edit in
            let source = edit.indices[slot]
            edit.peaks[source] = nil
            edit.crops?[source] = nil
            if edit.crops?.isEmpty == true { edit.crops = nil }
        }
    }

    public mutating func extend(to total: Int) throws {
        guard total > count, Journey.size.contains(total) else { throw ImportFailure.count(total) }
        count = total
    }

    public mutating func toggleLock(_ slot: Int) {
        guard current.indices.indices.contains(slot) else { return }
        change {
            var pins = $0.locks
            if !pins.insert(slot).inserted { pins.remove(slot) }
            $0.pinned = pins.isEmpty ? nil : pins
        }
    }

    public mutating func arrange(_ selection: [Int]) {
        guard current.layout == .triptych else { return }
        remix(selection)
    }

    public mutating func remix(_ selection: [Int]) {
        guard current.accepts(selection), selection.allSatisfy({ (0..<count).contains($0) }),
              current.indices != selection else { return }
        change {
            let guide = $0.framingSources ?? $0.indices
            $0.move(to: selection)
            $0.framingSources = $0.locks.isEmpty ? selection : guide
        }
    }

    /// A reviewed remix is one undo step, including any framing correction.
    public mutating func refine(_ selection: [Int], crop: TileCrop, slot: Int) {
        guard current.accepts(selection), selection.indices.contains(slot), !current.locks.contains(slot),
              selection.allSatisfy({ (0..<count).contains($0) }), crop.isValid else { return }
        var proposal = self
        proposal.remix(selection)
        guard proposal.current.crop(slot: slot) == nil, proposal.current.peaks[selection[slot]] == nil else { return }
        proposal.setCrop(crop, slot: slot)
        change { $0 = proposal.current }
    }

    /// One explicit tap can swap two occupied slots, including in a three-photo roll.
    @discardableResult
    public mutating func choose(_ source: Int, slot: Int) -> Bool {
        guard current.indices.indices.contains(slot), (0..<count).contains(source),
              !current.locks.contains(slot), source != current.indices[slot] else { return false }
        var selection = current.indices
        if let other = selection.firstIndex(of: source) {
            guard !current.locks.contains(other) else { return false }
            selection.swapAt(slot, other)
        } else { selection[slot] = source }
        change {
            if $0.framingSources == nil && !$0.locks.isEmpty { $0.framingSources = $0.indices }
            $0.move(to: selection)
        }
        return true
    }

    @discardableResult
    public mutating func replace(slot: Int, alternatives: [Int]) -> Bool {
        guard current.indices.indices.contains(slot), !current.locks.contains(slot) else { return false }
        let choices = alternatives.filter { (0..<count).contains($0) && $0 != current.indices[slot] }
        if let next = choices.first(where: { !current.indices.contains($0) }) {
            return choose(next, slot: slot)
        }
        if current.layout == .contact, let other = choices.first { return choose(other, slot: slot) }
        return false
    }
}
