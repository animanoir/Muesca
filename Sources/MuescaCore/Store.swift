import Foundation
import SQLite3

public struct StoreError: Error, CustomStringConvertible {
    public let description: String
}

/// A cache on disk of what the folders contain. Only `folders` cannot be rebuilt by scanning.
/// Not thread safe: use it from one queue, which is what makes `@unchecked Sendable` true.
public final class Store: @unchecked Sendable {
    private var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// A second store on the same file, only for `peaks`, can live on another thread: readers do not wait for the writer.
    public init(url: URL, readOnly: Bool = false) throws {
        guard sqlite3_open_v2(url.path, &db, readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else { throw lastError() }
        sqlite3_busy_timeout(db, 2000)
        if readOnly { return }
        try execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;")
        try execute("""
            CREATE TABLE IF NOT EXISTS folders (path TEXT PRIMARY KEY, position INTEGER NOT NULL);
            CREATE TABLE IF NOT EXISTS sounds (
                path TEXT PRIMARY KEY, size INTEGER NOT NULL, modified REAL NOT NULL,
                duration REAL, rate REAL, channels INTEGER, peaks BLOB
            ) WITHOUT ROWID;
            """)
        var version: Int64 = 0
        try query("PRAGMA user_version") { version = sqlite3_column_int64($0, 0) }
        // 2: tags kept inside the file. Added to the table that is there, so no waveform has to be read again.
        if version < 2 { try transaction { try execute("ALTER TABLE sounds ADD COLUMN tags TEXT; PRAGMA user_version = 2;") } }
        // 3: creation dates. The next scan fills them in.
        if version < 3 { try transaction { try execute("ALTER TABLE sounds ADD COLUMN created REAL; PRAGMA user_version = 3;") } }
    }

    deinit { sqlite3_close_v2(db) }

    // MARK: Folders

    public func folders() throws -> [String] {
        var out: [String] = []
        try query("SELECT path FROM folders ORDER BY position") { out.append(text($0, 0)) }
        return out
    }

    public func setFolders(_ paths: [String]) throws {
        try transaction {
            try execute("DELETE FROM folders")
            for (i, path) in paths.enumerated() {
                try query("INSERT INTO folders VALUES (?, ?)", bind: { self.bind($0, 1, path); sqlite3_bind_int64($0, 2, Int64(i)) })
            }
        }
    }

    // MARK: Sounds

    public func sounds() throws -> [Sound] {
        var out: [Sound] = []
        try query("SELECT path, size, modified, duration, rate, channels, tags, created FROM sounds") { row in
            // Taking file names apart leaves temporary objects behind: without this they pile up until the last row.
            draining {
                var info: AudioInfo?
                if sqlite3_column_type(row, 3) != SQLITE_NULL {
                    info = AudioInfo(duration: sqlite3_column_double(row, 3), sampleRate: sqlite3_column_double(row, 4), channels: Int(sqlite3_column_int64(row, 5)))
                }
                out.append(Sound(path: text(row, 0), size: sqlite3_column_int64(row, 1), modified: sqlite3_column_double(row, 2), created: sqlite3_column_double(row, 7), ownTags: sqlite3_column_type(row, 6) == SQLITE_NULL ? nil : OwnTags.split(text(row, 6)), info: info))
            }
        }
        return out
    }

    /// The waveform of one sound, or empty when it has not been read or cannot be.
    public func peaks(_ path: String) throws -> [UInt8] {
        var out: [UInt8] = []
        try query("SELECT peaks FROM sounds WHERE path = ?", bind: { self.bind($0, 1, path) }, row: { row in
            guard let bytes = sqlite3_column_blob(row, 0) else { return }
            out = [UInt8](UnsafeRawBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(row, 0))))
        })
        return out
    }

    /// A sound saved without its peaks loses the ones it had: it is a new version of the file.
    public func save(_ sounds: [Sound], peaks: [String: [UInt8]] = [:]) throws {
        try transaction {
            for sound in sounds {
                try query("INSERT OR REPLACE INTO sounds VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", bind: { row in
                    self.bind(row, 1, sound.path)
                    sqlite3_bind_int64(row, 2, sound.size)
                    sqlite3_bind_double(row, 3, sound.modified)
                    sqlite3_bind_double(row, 9, sound.created)
                    if let tags = sound.ownTags { self.bind(row, 8, tags.joined(separator: ",")) }
                    guard let info = sound.info else { return } // unbound parameters are NULL
                    sqlite3_bind_double(row, 4, info.duration)
                    sqlite3_bind_double(row, 5, info.sampleRate)
                    sqlite3_bind_int64(row, 6, Int64(info.channels))
                    _ = (peaks[sound.path] ?? []).withUnsafeBytes { sqlite3_bind_blob(row, 7, $0.baseAddress, Int32($0.count), Store.transient) }
                })
            }
        }
    }

    /// Follows files to their new names. Everything known about them comes along.
    public func move(_ changes: [Retag]) throws {
        try transaction {
            for change in changes {
                try query("UPDATE OR REPLACE sounds SET path = ?, tags = ? WHERE path = ?", bind: { row in
                    self.bind(row, 1, change.to)
                    if let tags = change.after { self.bind(row, 2, tags.joined(separator: ",")) }
                    self.bind(row, 3, change.from)
                })
            }
        }
    }

    /// Creation dates of sounds that are already here.
    public func date(_ dates: [String: Double]) throws {
        try transaction {
            for (path, created) in dates {
                try query("UPDATE sounds SET created = ? WHERE path = ?", bind: { sqlite3_bind_double($0, 1, created); self.bind($0, 2, path) })
            }
        }
    }

    public func remove(_ paths: [String]) throws {
        try transaction {
            for path in paths { try query("DELETE FROM sounds WHERE path = ?", bind: { self.bind($0, 1, path) }) }
        }
    }

    // MARK: SQLite

    private func draining(_ work: () -> Void) {
        #if canImport(ObjectiveC)
        autoreleasepool(invoking: work)
        #else
        work()
        #endif
    }

    private func lastError() -> StoreError {
        StoreError(description: db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite could not open the library")
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw lastError() }
    }

    private func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do { try body(); try execute("COMMIT") } catch { try? execute("ROLLBACK"); throw error }
    }

    private func query(_ sql: String, bind: (OpaquePointer?) -> Void = { _ in }, row: (OpaquePointer?) -> Void = { _ in }) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw lastError() }
        defer { sqlite3_finalize(statement) }
        bind(statement)
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return
            default: throw lastError()
            }
        }
    }

    private func query(_ sql: String, _ row: (OpaquePointer?) -> Void) throws { try query(sql, bind: { _ in }, row: row) }

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, Store.transient)
    }

    private func text(_ statement: OpaquePointer?, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }
}
