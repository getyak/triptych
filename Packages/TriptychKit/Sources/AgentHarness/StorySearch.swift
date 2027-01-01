import Foundation
import MediaEngine

/// A roll is immutable. Search only among distinct source slots and never
/// change a selected PTS to manufacture a motion beat.
struct StorySearch {
    enum Rhythm { case cascade, aligned, pause, free }

    private struct Story {
        let indices: [Int]
        let rhythm: Rhythm
        let score: Int
        let sound: Int
    }

    let contact: [Int]
    let options: [[Int]]

    init(shots: [Moment], ranked: [Int]) {
        let shortlist = Self.shortlist(shots, ranked: ranked)
        contact = shortlist.prefix(6).sorted()
        let pool = shortlist.sorted()
        var stories: [Story] = []
        for a in pool {
            for b in pool where b != a {
                for c in pool where c != a && c != b {
                    stories.append(Self.evaluate([a, b, c], shots: shots))
                }
            }
        }
        let sorted = stories.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.sound != b.sound { return a.sound > b.sound }
            return a.indices.lexicographicallyPrecedes(b.indices)
        }
        // Keep only comparably strong stories. A rearrangement of the same
        // three sources, a near-copy, or a grade change cannot fill a page.
        let winner = sorted[0]
        var accepted = [winner]
        let eligible = sorted.dropFirst().prefix { winner.score - $0.score <= 800 }
        while accepted.count < 3 {
            var next: Story?
            var best = Int.min
            for story in eligible {
                let gains = accepted.map { Self.novelty(story, from: $0, shots: shots) }
                guard let gain = gains.min(), gain > 0, story.score + gain > best else { continue }
                best = story.score + gain
                next = story
            }
            guard let next else { break }
            accepted.append(next)
        }
        options = accepted.map(\.indices)
    }

    /// Preserve the strongest examples of different framings within a
    /// scene, even when twelve higher-scoring backgrounds are available.
    private static func shortlist(_ shots: [Moment], ranked: [Int]) -> [Int] {
        var varied: [Int] = [], copies: [Int] = []
        for index in ranked {
            if varied.contains(where: { shots[index].isCopy(of: shots[$0]) }) {
                copies.append(index)
            } else {
                varied.append(index)
            }
        }
        let pool = varied + copies
        var kept: [Int] = []
        func reserve(_ index: Int) {
            if !kept.contains(index) && kept.count < 12 { kept.append(index) }
        }
        reserve(ranked[0])
        // Reserve one representative per measured event. Without dates,
        // use the user's order as context and never assume a time gap.
        let dated = varied.compactMap { index in
            shots[index].cues.captured.map { (index, $0) }
        }.sorted { $0.1 < $1.1 }
        var event = [Int: Int]()
        var previous: Date?
        var number = 0
        for (index, time) in dated {
            if let previous, time.timeIntervalSince(previous) > 90 * 60 { number += 1 }
            event[index] = number
            previous = time
        }
        var represented = Set<Int>()
        for index in varied {
            if let key = event[index], represented.insert(key).inserted { reserve(index) }
        }
        if let person = varied.first(where: { shots[$0].people }) { reserve(person) }
        if let wide = varied.first(where: { shots[$0].wide }) { reserve(wide) }
        if let detail = varied.first(where: { shots[$0].detail }) { reserve(detail) }
        if let action = varied.first(where: { shots[$0].active }) { reserve(action) }
        for index in pool { reserve(index) }
        return kept
    }

    static func rhythm(of sequence: [Moment]) -> Rhythm {
        let active = sequence.filter(\.active).compactMap(\.cues.motion)
        if active.count == 3 {
            let offsets = active.map(\.offsetMS)
            if offsets[1] - offsets[0] >= 100 && offsets[2] - offsets[1] >= 100 { return .cascade }
            if (offsets.max() ?? 0) - (offsets.min() ?? 0) <= 100 { return .aligned }
        }
        if !active.isEmpty, let last = sequence.last?.cues.motion, last.strength <= 15 { return .pause }
        return .free
    }

    private static func evaluate(_ ids: [Int], shots: [Moment]) -> Story {
        let a = shots[ids[0]], b = shots[ids[1]], c = shots[ids[2]]
        let rhythm = rhythm(of: [a, b, c])
        // Keep creation/order, shot scale, and the continuity of a movement
        // separate. Missing motion, subject, and time evidence stays neutral.
        let links = a.connection(to: b, forward: ids[0] < ids[1])
            + b.connection(to: c, forward: ids[1] < ids[2])
        let opening = a.wide ? 1_000 : 0
        let emphasis = b.people ? 2_500 : b.detail ? 1_800 : b.active ? 1_200 : 0
        let closing = c.wide && (b.detail || b.people) ? 600 : 200
        let story = min(10_000, links + opening + emphasis + closing + b.score / 8)
        let variety = min(a.variety(with: b), b.variety(with: c), a.variety(with: c))
        let margin = min(a.margin, b.margin, c.margin)
        let beat: Int
        switch rhythm {
        case .cascade: beat = 10_000
        case .pause: beat = 9_500
        case .aligned: beat = 9_000
        case .free: beat = 5_000
        }
        let timing = (margin * 2 + beat) / 3
        let tone = 10_000 - max(a.colorDistance(b), b.colorDistance(c), a.colorDistance(c))
        let nested = [a,b,c].filter(\.divided).count
        let quality = max(0, (a.score + b.score + c.score) / 3 - 2_000 * nested)
        let total = 55 * quality + 15 * story + 12 * variety + 10 * timing + 8 * tone
        return Story(indices: ids, rhythm: rhythm, score: (total + 50) / 100,
                     sound: b.hasAudio ? (b.cues.sound ?? 0) : 0)
    }

    private static func novelty(_ candidate: Story, from prior: Story, shots: [Moment]) -> Int {
        let fresh = candidate.indices.filter { i in
            !prior.indices.contains(where: { i == $0 || shots[i].isCopy(of: shots[$0]) })
        }
        let newRhythm = candidate.rhythm != prior.rhythm && candidate.rhythm != .free
        guard fresh.count >= 2 || fresh.contains(candidate.indices[1]) || (!fresh.isEmpty && newRhythm)
        else { return 0 }
        return fresh.count * 120 + (newRhythm ? 100 : 0)
    }
}

private extension Moment {
    var active: Bool { (cues.motion?.strength ?? 0) >= 30 }
    var detail: Bool {
        guard let box = cues.subject else { return false }
        return box.width * box.height >= 0.22
    }
    var wide: Bool { !people && !detail }

    var margin: Int {
        guard feasible else { return 0 }
        return Int(min(1, min(peak, duration - peak) / 1.2) * 10_000)
    }

    func isCopy(of other: Moment) -> Bool {
        // A timestamp alone cannot turn a repeated view into a new print.
        guard resembles(other), people == other.people, detail == other.detail,
              prefersPortrait == other.prefersPortrait, active == other.active else { return false }
        if let a = cues.subject, let b = other.cues.subject,
           abs(a.midX - b.midX) > 0.20 || abs(a.midY - b.midY) > 0.20 { return false }
        if active, let a = cues.motion, let b = other.cues.motion,
           abs(a.offsetMS - b.offsetMS) >= 180 || a.horizontal * b.horizontal < 0 { return false }
        return true
    }

    func variety(with other: Moment) -> Int {
        if isCopy(of: other) { return 0 }
        guard resembles(other) else { return 10_000 }
        // A measured same-scene movement can carry a sequence on its own.
        return active && other.active ? 9_500 : 8_000
    }

    func connection(to other: Moment, forward: Bool) -> Int {
        var result = forward ? 1_600 : 0
        if let a = cues.captured, let b = other.cues.captured {
            let gap = b.timeIntervalSince(a)
            if (0...5_400).contains(gap) { result += 450 }
        } else { result += 200 }
        if active && other.active, let a = cues.motion, let b = other.cues.motion {
            let direction = a.horizontal * b.horizontal
            if direction > 0 { result += 300 }
            if direction < 0 { result -= 300 }
        }
        return result
    }

    func colorDistance(_ other: Moment) -> Int {
        var distance = abs(brightness - other.brightness) * 25
        if let a = cues.warmth, let b = other.cues.warmth { distance += abs(a - b) * 32 }
        if let a = cues.tint, let b = other.cues.tint { distance += abs(a - b) * 24 }
        return min(10_000, distance)
    }
}

extension Direction {
    /// Score substitutes against the panels that will remain on screen.
    public func recommendations(for edit: PrintEdit, slot: Int) -> [Int] {
        guard edit.indices.indices.contains(slot), !edit.locks.contains(slot),
              edit.indices.allSatisfy(shots.indices.contains) else { return [] }
        let rest = edit.indices.enumerated().compactMap { $0.offset == slot ? nil : $0.element }
        var scores: [(index: Int, score: Int)] = []
        for i in shots.indices where !edit.indices.contains(i) && shots[i].feasible {
            scores.append((i, fit(i, alongside: rest, slot: slot, layout: edit.layout)))
        }
        scores.sort { a, b in
            if a.score == b.score { return a.index < b.index }
            return a.score > b.score
        }
        return scores.map(\.index)
    }

    private func fit(_ index: Int, alongside peers: [Int], slot: Int, layout: PrintLayout) -> Int {
        let shot = shots[index]
        let variety = peers.map { shot.variety(with: shots[$0]) }.min() ?? 10_000
        let distance = peers.map { shot.colorDistance(shots[$0]) }.max() ?? 0
        let lead = layout == .triptych ? 1 : 0
        let focus = slot == lead && (shot.people || shot.detail || shot.active) ? 650 : 0
        let opening = layout == .triptych && slot == 0 && shot.wide ? 450 : 0
        let sound = slot == lead && shot.hasAudio ? 150 : 0
        let merit = shot.score + variety / 3 - distance / 6 + focus + opening + sound
        return shot.divided ? merit - 5_000 : merit
    }

    /// Bounded search across the entire roll, even for sources outside the
    /// initial shortlist. Include locked anchors before filling the first hole.
    public func remixes(for edit: PrintEdit, avoiding recent: [[Int]] = [],
                        checked: ProofReview? = nil) -> [[Int]] {
        let open = edit.indices.indices.filter { !edit.locks.contains($0) }
        guard !open.isEmpty, edit.indices.allSatisfy(shots.indices.contains) else { return [] }
        // A full-resolution rendered panel can reveal a divider missed in
        // the small source thumbnail. Exclude that source, not just the slot.
        let suspect = Set((checked?.dividedSlots ?? []).compactMap { slot in
            edit.indices.indices.contains(slot) ? edit.indices[slot] : nil
        })
        let feasible = shots.indices.filter { shots[$0].feasible }
        let pinned = Set(edit.locks.map { edit.indices[$0] })
        let preferred = feasible.filter { pinned.contains($0) || (!suspect.contains($0) && !shots[$0].divided) }
        let pool = preferred.count >= edit.indices.count ? preferred : feasible
        let fresh = pool.contains { !edit.indices.contains($0) }
        guard fresh || open.count > 1 else { return [] }
        var seed = edit.indices
        for slot in open { seed[slot] = -1 }
        var beam: [(ids: [Int], rank: Int)] = [(seed, 0)]
        for slot in open {
            var next: [(ids: [Int], rank: Int)] = []
            for (partial, rank) in beam {
                let peers = partial.filter { $0 >= 0 }
                for index in pool where !peers.contains(index) {
                    var ids = partial
                    ids[slot] = index
                    var merit = fit(index, alongside: peers, slot: slot, layout: edit.layout)
                    if !edit.indices.contains(index) { merit += 900 }
                    if edit.indices[slot] == index { merit -= 240 }
                    if slot == open.last {
                        guard ids != edit.indices, !fresh || ids.contains(where: { !edit.indices.contains($0) })
                        else { continue }
                        if edit.layout == .triptych {
                            merit += StorySearch.storyMerit(ids, shots)
                        }
                        if let position = recent.firstIndex(of: ids) { merit -= max(0, 8_000 - 1000 * position) }
                    }
                    next.append((ids, rank + merit))
                }
            }
            next.sort { $0.rank == $1.rank ? $0.ids.lexicographicallyPrecedes($1.ids) : $0.rank > $1.rank }
            beam = Array(next.prefix(24))
        }
        // Prefer another set of sources before offering alternate permutations.
        var seen = Set<Set<Int>>()
        let varied = beam.map(\.ids).filter { seen.insert(Set($0)).inserted }
        let others = beam.map(\.ids).filter { !varied.contains($0) }
        return Array((varied + others).prefix(3))
    }
}

private extension StorySearch {
    static func storyMerit(_ indices: [Int], _ shots: [Moment]) -> Int {
        evaluate(indices, shots: shots).score * 2
    }
}
