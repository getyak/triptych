import Darwin
import Foundation
import SQLite3

/// Each operation opens a short-lived connection on ImportStore. SQLite serializes
/// writers across the app and extension; no transaction spans an await or media copy.
final class ImportLedger {
    private let db: OpaquePointer

    init(directory: URL) throws {
        // /var is a symlink on Apple platforms. Resolve the approved parent only.
        // Foundation can preserve /var when resolving URLs. SQLite checks every
        // component under NOFOLLOW, including the system /var -> /private/var link.
        guard let resolved = realpath(directory.path, nil) else { throw IntakeError.storage }
        defer { free(resolved) }
        let path = String(cString: resolved) + "/inbox.sqlite"
        var handle: OpaquePointer?
        var flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW
        #if os(iOS)
        flags |= SQLITE_OPEN_FILEPROTECTION_COMPLETE
        #endif
        guard sqlite3_open_v2(path, &handle, flags, nil) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw IntakeError.storage
        }
        db = handle
        sqlite3_busy_timeout(db, 1_500)
        try run("PRAGMA journal_mode=WAL")
        try run("PRAGMA synchronous=FULL")
        try run("""
            CREATE TABLE IF NOT EXISTS rolls (
              id TEXT NOT NULL PRIMARY KEY, created INTEGER NOT NULL DEFAULT (unixepoch()),
              state TEXT NOT NULL DEFAULT 'staging', manifest TEXT,
              owner TEXT, token TEXT
            )
            """)
    }

    deinit { sqlite3_close(db) }

    /// Values are bound as text. The caller only requests non-null text columns.
    @discardableResult
    func run(_ query: String, _ values: [String] = []) throws -> [[String]] {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &prepared, nil) == SQLITE_OK,
              let statement = prepared else { throw IntakeError.storage }
        defer { sqlite3_finalize(statement) }
        for (offset, value) in values.enumerated() {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self) // SQLITE_TRANSIENT
            guard sqlite3_bind_text(statement, Int32(offset + 1), value, -1, transient) == SQLITE_OK
            else { throw IntakeError.storage }
        }
        var rows: [[String]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_DONE: return rows
            case SQLITE_ROW:
                rows.append(try (0..<sqlite3_column_count(statement)).map { column in
                    guard let text = sqlite3_column_text(statement, column) else { throw IntakeError.storage }
                    return String(cString: text)
                })
            default: throw IntakeError.storage
            }
        }
    }

    func change(_ query: String, _ values: [String]) throws {
        try run(query, values)
        guard sqlite3_changes(db) == 1 else { throw IntakeError.lostLease }
    }
}
