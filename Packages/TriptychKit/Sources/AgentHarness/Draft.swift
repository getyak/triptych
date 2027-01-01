import Foundation
import MediaEngine

/// A local edit session and the most recent confirmed write for each layout.
public struct Draft: Codable, Sendable {
    public var session: PrintSession
    private var saved: [PrintLayout: PrintRecipe] = [:]
    public var pending: PrintRecipe?
    private var priorWrite: Bool?
    private var storedProcess: FilmProcess?
    /// Older rolls must never acquire a new grade just by reopening them.
    public private(set) var colorPlan: [TileGrade]?

    public func grade(for index: Int, layout: PrintLayout) -> TileGrade {
        guard layout != .best, let colorPlan, colorPlan.indices.contains(index) else { return .identity }
        return colorPlan[index]
    }
    public var filmProcess: FilmProcess { storedProcess ?? .original }

    // Missing only on pre-migration drafts. An explicit empty list prevents
    // later unadjusted prints (also v7) from becoming legacy on each reopen.
    private var originalSplits: [PrintRecipe]? = []

    public init(session: PrintSession, colorPlan: [TileGrade]? = nil) {
        self.colorPlan = colorPlan
        self.session = session
        self.storedProcess = .refined
    }

    /// The original sources keep their indices, grades, undo stack and receipts.
    public mutating func extend(to count: Int, grades: [TileGrade]) throws {
        guard !needsConfirmation, let prior = session.summary, count - grades.count == prior.count
        else { throw ImportFailure.unavailable }
        try session.extend(to: count)
        colorPlan?.append(contentsOf: grades)
    }

    public var needsConfirmation: Bool { pending != nil || priorWrite == true }

    public func isSaved(_ recipe: PrintRecipe) -> Bool {
        saved[session.current.layout] == recipe
    }

    public mutating func resolveSave(alreadySaved: Bool) {
        if alreadySaved, let pending { saved[session.current.layout] = pending }
        pending = nil
        priorWrite = nil
    }

    public func restoringFocus(in direction: Direction, for edit: PrintEdit) -> Direction {
        let proof = pending ?? saved[edit.layout]
        return proof?.restoringFocus(in: direction, for: edit) ?? direction
    }

    public func keepsOriginalFraming(_ original: PrintRecipe) -> Bool {
        guard original.canChangeSplit else { return false }
        if let saved = saved[.triptych], original.matchesFraming(of: saved) { return true }
        if let pending, original.matchesFraming(of: pending) { return true }
        return originalSplits?.contains(where: original.matchesFraming(of:)) == true
    }

    public static func restore(_ data: Data) throws -> Draft {
        let decoder = JSONDecoder()
        if var draft = try? decoder.decode(Draft.self, from: data) {
            if let colors = draft.colorPlan, colors.count != draft.session.summary?.count {
                throw ImportFailure.unavailable
            }
            if draft.originalSplits == nil {
                // At most two existing compositions. Neither is proof of a
                // successful write after saved or pending changes.
                var splits: [PrintRecipe] = []
                for case let recipe? in [draft.saved[.triptych], draft.pending]
                    where recipe.canChangeSplit && !splits.contains(where: recipe.matchesFraming(of:)) {
                    splits.append(recipe)
                }
                draft.originalSplits = splits
            }
            return draft
        }
        // Older development builds did not record all recipe dependencies.
        // Recover user edits, but never assert that a newly computed image is
        // the one in Photos. Still ask about an interrupted transaction.
        // A malformed modern recipe is not a legacy draft.
        struct Keys: Decodable { let colorPlan: [TileGrade]? }
        if try decoder.decode(Keys.self, from: data).colorPlan != nil { throw ImportFailure.unavailable }
        struct Legacy: Decodable {
            let session: PrintSession
            let pending: Pending?
            struct Pending: Decodable {}
        }
        let old = try decoder.decode(Legacy.self, from: data)
        var draft = Draft(session: old.session)
        draft.storedProcess = nil
        draft.priorWrite = old.pending != nil
        return draft
    }
}
