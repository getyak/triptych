import Foundation
import MediaEngine

/// Times are seconds relative to the effective video range, independent of
/// QuickTime edit-list offsets. The optional cover is observed, never guessed.
public struct Moment: Sendable {
    public let peak: Double
    public let duration: Double
    public let cover: Double?
    /// Upright image coordinates with a top-left origin.
    public internal(set) var protectedArea: CGRect?
    public let hasAudio: Bool
    public let score: Int
    /// Original movie display dimensions after applying the track transform.
    public internal(set) var uprightSize: CGSize? = nil
    public internal(set) var prefersPortrait = false
    public internal(set) var focalArea: CGRect? = nil

    let people: Bool
    let brightness: Int
    let fingerprint: UInt64

    /// A proxy for scene continuity, with no face descriptors or location.
    func matches(_ other: Moment) -> Bool {
        (fingerprint ^ other.fingerprint).nonzeroBitCount <= 10
            && abs(brightness - other.brightness) <= 28
    }

    var feasible: Bool {
        duration.isFinite && duration >= 1.8 && peak >= 0.9 && duration - peak >= 0.9 - 0.00001
    }
}

public struct Direction: Sendable {
    public private(set) var shots: [Moment]
    let automaticShots: [Moment]
    private let boards: [PrintLayout: [Int]]
    private let ranked: [Int]
    private let scene: [Int]

    /// Zero-based input indices in visual order (the first Hero is the lead).
    public func indices(for layout: PrintLayout) -> [Int] {
        boards[layout, default: []]
    }

    public func alternatives(for index: Int) -> [Int] {
        guard let position = ranked.firstIndex(of: index) else { return [] }
        // Continue after the displayed shot so repeated taps can reach every match.
        return (1..<ranked.count).compactMap { offset in
            let candidate = ranked[(position + offset) % ranked.count]
            return scene[index] == scene[candidate] ? candidate : nil
        }
    }

    // Each edit starts with the original focus, including when undoing the
    // previous edit. The verified boards and scene membership stay identical.
    func applyingFocus(_ updates: [(index: Int, focus: CGRect?, people: CGRect?)]) -> Direction {
        var result = self
        result.shots = automaticShots
        for (index, focus, people) in updates where automaticShots.indices.contains(index) {
            if let people {
                let original = automaticShots[index].protectedArea ?? .null
                result.shots[index].protectedArea = original.union(people)
            }
            result.shots[index].focalArea = result.shots[index].protectedArea == nil ? focus : nil
        }
        return result
    }

    fileprivate mutating func useFocus(_ area: CGRect?, at index: Int) {
        shots[index].focalArea = area
    }

    init(shots: [Moment]) throws {
        let ids = shots.indices.compactMap { ShotID($0 + 1) }
        guard ids.count == shots.count else { throw ImportFailure.count(shots.count) }
        let journey = try Journey(source: .today, shots: ids)
        let ranked = shots.indices.sorted {
            shots[$0].score == shots[$1].score ? $0 < $1 : shots[$0].score > shots[$1].score
        }
        var scenes: [Int] = []
        var repeats: [Int] = []
        // Similarity is not transitive. Assign each shot once to the first
        // matching representative so that swapping never drifts to a new group.
        var membership = Array(shots.indices)
        for index in ranked {
            if let first = scenes.first(where: { shots[index].matches(shots[$0]) }) {
                membership[index] = first
                repeats.append(index)
            } else {
                scenes.append(index)
            }
        }
        let shortlist = (scenes + repeats).prefix(12)
        let story = Self.story(from: shortlist.sorted(), shots: shots)
        let contact = Array(shortlist.prefix(6)).sorted()
        let candidates: [(Board, [Int])] = [
            (.triptych, story),
            (.hero, Self.hero(for: story, shots: shots)),
            (.best, [ranked[0]]),
            (.contact, contact)
        ]
        var boards: [PrintLayout: [Int]] = [:]
        for (board, indices) in candidates {
            let proposal = Proposal(layout: board, slots: indices.map { $0 + 1 },
                                    motion: .aligned, mood: .automatic)
            let cut = try ProposalGate().resolve(
                proposal, in: journey, sheet: ids,
                cropIsSafe: { shot, _, _ in
                    guard let area = shots[shot.index - 1].protectedArea else { return true }
                    // Renderer must fit the upright image if the union will not fit a fill crop.
                    return !area.isEmpty && SubjectProtection.canvas.contains(area)
                },
                motionIsFeasible: { cut in cut.shots.allSatisfy { shots[$0.index - 1].feasible } }
            )
            boards[cut.layout] = cut.shots.map { $0.index - 1 }
        }
        self.scene = membership
        self.shots = shots
        self.automaticShots = shots
        self.ranked = ranked
        self.boards = boards
    }

    private static func hero(for story: [Int], shots: [Moment]) -> [Int] {
        let opening = story[0], lead = story[1], closing = story[2]
        let original = [lead, opening, closing]
        guard shots[lead].prefersPortrait else { return original }

        // A poster can open on another strong view from the same scene
        // sequence. Stay inside the selected story's time span, favour a
        // neighbouring beat, and keep the lead and the opener as context.
        let threshold = max(shots[opening].score, shots[closing].score) - 1_000
        if opening < closing, let alternate = (opening...closing).filter({ i in
            !story.contains(i) && !shots[i].prefersPortrait && !shots[i].people
                && shots[i].score >= threshold
                && !story.contains(where: { shots[i].matches(shots[$0]) })
        }).min(by: { a, b in
            let da = abs(a - lead), db = abs(b - lead)
            if da != db { return da < db }
            return shots[a].score > shots[b].score
        }) {
            // Avoid using the same establishing frame in every print. A
            // strong nearby detail can carry the small supporting panel.
            let support = shots.indices.filter { i in
                i != alternate && !story.contains(i) && !shots[i].people
                    && !shots[i].prefersPortrait && shots[i].score >= threshold
                    && ![opening, lead, closing, alternate].contains(where: { shots[i].matches(shots[$0]) })
            }.max { a, b in
                let aValue = shots[a].score - 160 * abs(a - alternate)
                let bValue = shots[b].score - 160 * abs(b - alternate)
                return aValue < bValue
            }
            return [alternate, lead, support ?? opening]
        }
        // Keep the protected lead in the second, upright slot. The promoted
        // scene's frame and audio stay together.
        let canOpen = !shots[opening].prefersPortrait && !shots[opening].people
        let canClose = !shots[closing].prefersPortrait && !shots[closing].people
        // A closing scene within two points on a 100-point scale gives the
        // poster a different opening from the triptych without a large quality loss.
        if canClose && (!canOpen || shots[closing].score + 200 >= shots[opening].score) {
            return [closing, lead, opening]
        }
        return canOpen ? story : original
    }

    /// At most 1,320 ordered triples. Ties retain lexicographic input order.
    /// Prefer a wide opening, a strong human/detail beat and an ordered close.
    private static func story(from pool: [Int], shots: [Moment]) -> [Int] {
        var highest = Int.min
        var result: [Int] = []
        for a in pool {
            for b in pool where b != a {
                for c in pool where c != a && c != b {
                    let first = shots[a], lead = shots[b], last = shots[c]
                    let order = (a < b ? 2_000 : 0) + (b < c ? 2_000 : 0)
                    let story = order + (lead.people ? 3_000 : 0) + (first.people ? 0 : 1_000)
                        + lead.score / 5
                    let repeated = first.matches(lead) || lead.matches(last) || first.matches(last)
                    let variety = repeated ? 0 : 10_000
                    let margin = min(first.margin, lead.margin, last.margin)
                    let range = max(first.brightness, lead.brightness, last.brightness)
                        - min(first.brightness, lead.brightness, last.brightness)
                    let tone = 10_000 - range * 39
                    let quality = (first.score + lead.score + last.score) / 3
                    let value = 55 * quality + 15 * story + 12 * variety + 10 * margin + 8 * tone
                    if value > highest {
                        highest = value
                        result = [a, b, c]
                    }
                }
            }
        }
        return result
    }
}

private extension Moment {
    var margin: Int {
        guard feasible else { return 0 }
        return Int(min(1, min(peak, duration - peak) / 1.2) * 10_000)
    }
}

/// Dependencies of a finished print. Only normalized crop bounds, frame times and
/// sound availability travel with the edit. No images, scene hashes or Photos IDs.
public struct PrintRecipe: Sendable, Codable, Equatable {
    private struct Frame: Sendable, Codable, Equatable {
        let time: Double
        let bounds: CGRect?
        let sound: Bool
        let tall: Bool
        let focus: CGRect?
    }
    private let edit: PrintEdit
    private let frames: [Frame]
    private let recipeVersion: Int
    private let filmProcess: FilmProcess?
    private let adjustedPanels: [CGRect]?

    /// Keep the actual saved point of interest for an unchanged exposure.
    /// Vision can propose slightly different boxes for the same movie frame.
    func restoringFocus(in direction: Direction, for current: PrintEdit) -> Direction {
        guard edit.layout == current.layout, edit.indices == current.indices,
              frames.count == current.indices.count else { return direction }
        var result = direction
        for (index, frame) in zip(current.indices, frames) where direction.shots.indices.contains(index) {
            let shot = direction.shots[index]
            guard frame.bounds == nil, shot.protectedArea == nil,
                  edit.peaks[index] == current.peaks[index],
                  frame.time == (current.peaks[index] ?? shot.peak) else { continue }
            if let area = frame.focus {
                guard area.size.width > 0, area.size.height > 0,
                      SubjectProtection.canvas.contains(area) else { continue }
            }
            result.useFocus(frame.focus, at: index)
        }
        return result
    }

    /// Only a protected triptych with a portrait row can gain a different
    /// split when a v7 edit is composed with upright movie dimensions.
    var canChangeSplit: Bool {
        recipeVersion == 7 && adjustedPanels == nil && edit.layout == .triptych
            && frames.contains(where: \.tall) && frames.contains { $0.bounds != nil }
    }

    /// Changing film or sound must not recompose a saved portrait.
    public func matchesFraming(of other: PrintRecipe) -> Bool {
        recipeVersion == other.recipeVersion && adjustedPanels == other.adjustedPanels
            && edit.layout == other.edit.layout && edit.indices == other.edit.indices && frames == other.frames
    }

    public init?(_ edit: PrintEdit, in direction: Direction, adjustedPanels: [CGRect]? = nil,
                 process: FilmProcess = .refined) {
        self.adjustedPanels = adjustedPanels
        // Omit this key for earlier recipes and for grades with identical output.
        self.filmProcess = process == .refined && (edit.mood == .clear || edit.mood == .night) ? process : nil
        guard edit.indices.allSatisfy(direction.shots.indices.contains) else { return nil }
        self.edit = edit
        self.frames = edit.indices.map { index in
            let shot = direction.shots[index]
            return Frame(time: edit.peaks[index] ?? shot.peak, bounds: shot.protectedArea,
                         sound: shot.hasAudio, tall: shot.prefersPortrait, focus: shot.focalArea)
        }
        // Unchanged v7 layouts remain identical to already saved proofs.
        self.recipeVersion = adjustedPanels == nil ? 7 : 8
    }
}
