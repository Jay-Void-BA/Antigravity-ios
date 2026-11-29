import Foundation
import SQLite3

enum FakefsMetadata {
    struct Entry {
        let path: String
        let mode: UInt32
        var keepExisting = false
    }

    private struct DatabaseError: LocalizedError {
        let code: Int32
        var errorDescription: String? { String(cString: sqlite3_errstr(code)) }
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func write(_ entries: [Entry], to database: URL) throws {
        guard !entries.isEmpty else { return }
        try transaction(in: database) { db in
            let select = try prepare("SELECT inode FROM paths WHERE path = ?", in: db)
            defer { sqlite3_finalize(select) }
            let update = try prepare("UPDATE stats SET stat = ?1 WHERE inode = ?2 AND stat IS NOT ?1", in: db)
            defer { sqlite3_finalize(update) }
            let insertStat = try prepare("INSERT INTO stats (stat) VALUES (?)", in: db)
            defer { sqlite3_finalize(insertStat) }
            let insertPath = try prepare("INSERT INTO paths (path, inode) VALUES (?, last_insert_rowid())", in: db)
            defer { sqlite3_finalize(insertPath) }

            for entry in entries {
                if let inode = try existingInode(for: entry.path, using: select) {
                    guard !entry.keepExisting else { continue }
                    try apply(update) {
                        try bindStat(entry.mode, to: update)
                        try check(sqlite3_bind_int64(update, 2, inode))
                    }
                } else {
                    try apply(insertStat) { try bindStat(entry.mode, to: insertStat) }
                    try apply(insertPath) { try bindPath(entry.path, to: insertPath) }
                }
            }
        }
    }

    static func remove(_ path: String, from database: URL) throws {
        // Paths in fakefs are BLOBs. Increment the trailing slash (0x2F)
        // to get a precise exclusive upper bound for descendants.
        let prefix = path.hasSuffix("/") ? path : path + "/"
        let upperBound = String(prefix.dropLast()) + "0"
        let match = "path = ?1 OR (path >= ?2 AND path < ?3)"
        func bindRange(to statement: OpaquePointer) throws {
            try bindPath(path, to: statement, index: 1)
            try bindPath(prefix, to: statement, index: 2)
            try bindPath(upperBound, to: statement, index: 3)
        }

        try transaction(in: database) { db in
            let select = try prepare("SELECT DISTINCT inode FROM paths WHERE " + match, in: db)
            defer { sqlite3_finalize(select) }
            try bindRange(to: select)
            var inodes: [Int64] = []
            while true {
                let status = sqlite3_step(select)
                if status == SQLITE_DONE { break }
                try check(status, expecting: SQLITE_ROW)
                inodes.append(sqlite3_column_int64(select, 0))
            }
            guard !inodes.isEmpty else { return }

            let deletePaths = try prepare("DELETE FROM paths WHERE " + match, in: db)
            defer { sqlite3_finalize(deletePaths) }
            try apply(deletePaths) { try bindRange(to: deletePaths) }

            let deleteStat = try prepare(
                "DELETE FROM stats WHERE inode = ?1 AND NOT EXISTS (SELECT 1 FROM paths WHERE inode = ?1)", in: db
            )
            defer { sqlite3_finalize(deleteStat) }
            for inode in inodes {
                try apply(deleteStat) { try check(sqlite3_bind_int64(deleteStat, 1, inode)) }
            }
        }
    }

    private static func transaction(in database: URL, _ operation: (OpaquePointer) throws -> Void) throws {
        var connection: OpaquePointer?
        let status = sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READWRITE, nil)
        defer { sqlite3_close(connection) }
        try check(status)
        guard let db = connection else { throw DatabaseError(code: SQLITE_CANTOPEN) }
        try check(sqlite3_busy_timeout(db, 250))

        try check(sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil))
        do {
            try operation(db)
            try check(sqlite3_exec(db, "COMMIT", nil, nil, nil))
        } catch {
            sqlite3_exec(db, "ROLLBACK", nil, nil, nil)
            throw error
        }
    }

    private static func prepare(_ sql: String, in db: OpaquePointer) throws -> OpaquePointer {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &statement, nil))
        guard let statement else { throw DatabaseError(code: SQLITE_ERROR) }
        return statement
    }

    private static func check(_ code: Int32, expecting expected: Int32 = SQLITE_OK) throws {
        guard code == expected else { throw DatabaseError(code: code) }
    }

    private static func apply(_ statement: OpaquePointer, bindings: () throws -> Void) throws {
        defer { sqlite3_reset(statement) }
        try bindings()
        try check(sqlite3_step(statement), expecting: SQLITE_DONE)
    }

    private static func existingInode(for path: String, using statement: OpaquePointer) throws -> Int64? {
        defer { sqlite3_reset(statement) }
        try bindPath(path, to: statement)
        let status = sqlite3_step(statement)
        if status == SQLITE_ROW { return sqlite3_column_int64(statement, 0) }
        try check(status, expecting: SQLITE_DONE)
        return nil
    }

    private static func bindPath(_ path: String, to statement: OpaquePointer, index: Int32 = 1) throws {
        guard let count = Int32(exactly: path.utf8.count) else { throw DatabaseError(code: SQLITE_TOOBIG) }
        try path.withCString { bytes in
            try check(sqlite3_bind_blob(statement, index, bytes, count, transient))
        }
    }

    private static func bindStat(_ mode: UInt32, to statement: OpaquePointer) throws {
        // iSH's ish_stat contains mode, uid, gid, and rdev, all little-endian uint32_t.
        let stat = (mode.littleEndian, UInt32(0), UInt32(0), UInt32(0))
        try withUnsafeBytes(of: stat) { bytes in
            try check(sqlite3_bind_blob(statement, 1, bytes.baseAddress, Int32(bytes.count), transient))
        }
    }
}
