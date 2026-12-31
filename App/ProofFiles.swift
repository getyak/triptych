import AgentHarness
import Foundation
import MediaEngine

/// Local draft preferences and disposable render folders are kept separate.
actor ProofFiles {
    private let fm = FileManager.default

    private func root() throws -> URL {
        var root = URL.applicationSupportDirectory.appending(path: "Prints", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
                               attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        return root
    }

    func begin() throws {
        let directory = try root()
        for file in try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where file.pathExtension == "proof" {
            try fm.removeItem(at: file)
        }
    }

    func folder() throws -> URL {
        let url = try root().appending(path: UUID().uuidString + ".proof", directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: false,
                               attributes: [.protectionKey: FileProtectionType.complete])
        return url
    }

    func retire(_ folder: URL?) {
        if let folder, folder.pathExtension == "proof" { try? fm.removeItem(at: folder) }
    }

    func restore(_ id: UUID, durations: [Double]) throws -> Draft? {
        let file = try root().appending(path: id.uuidString + ".json")
        guard fm.fileExists(atPath: file.path) else { return nil }
        let draft = try Draft.restore(Data(contentsOf: file))
        guard draft.session.isValid(durations: durations) else { throw PhotoIssue.invalid }
        return draft
    }

    func record(_ draft: Draft, id: UUID) throws {
        let file = try root().appending(path: id.uuidString + ".json")
        try JSONEncoder().encode(draft).write(to: file, options: [.atomic, .completeFileProtection])
    }

    func forget(_ id: UUID) {
        try? fm.removeItem(at: root().appending(path: id.uuidString + ".json"))
    }
}

struct Draft: Codable, Sendable {
    var session: PrintSession
    var saved: [PrintLayout: PrintRecipe] = [:]
    var pending: PrintRecipe?
    var priorWrite: Bool?

    static func restore(_ data: Data) throws -> Draft {
        let decoder = JSONDecoder()
        if let draft = try? decoder.decode(Draft.self, from: data) { return draft }
        // Older development builds did not record all recipe dependencies.
        // Recover user edits, but never assert that a newly computed image is
        // the one in Photos. Still ask about an interrupted transaction.
        struct Legacy: Decodable {
            let session: PrintSession
            let pending: Pending?
            struct Pending: Decodable {}
        }
        let old = try decoder.decode(Legacy.self, from: data)
        return Draft(session: old.session, priorWrite: old.pending != nil)
    }
}
