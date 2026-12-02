import Foundation
import SQLite3

final class SQLiteConnection {
    enum Value { case text(String), bytes(Data) }

    private let connection: OpaquePointer
    private let mutex = NSRecursiveLock()

    init(_ url: URL, readOnly: Bool) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        var pointer: OpaquePointer?
        guard sqlite3_open_v2(url.path, &pointer, flags, nil) == SQLITE_OK, let pointer else {
            sqlite3_close(pointer)
            throw RelayFailure.storage
        }
        connection = pointer
        sqlite3_busy_timeout(connection, 3000)
    }

    deinit { sqlite3_close(connection) }

    // Library also uses this lock for caches and in-memory leases coupled to a transaction.
    func lock() { mutex.lock() }
    func unlock() { mutex.unlock() }

    var lastChanges: Int32 { sqlite3_changes(connection) }

    func changeVersion() throws -> (local: Int64, external: Int64) {
        lock()
        defer { unlock() }
        // SQLite tracks writes from this connection separately from writes by other connections.
        let external = try query("PRAGMA data_version") { sqlite3_column_int64($0, 0) }.first ?? 0
        return (sqlite3_total_changes64(connection), external)
    }

    func write<T>(_ body: () throws -> T) throws -> T {
        try transaction("BEGIN IMMEDIATE", body)
    }

    func readSnapshot<T>(_ body: () throws -> T) throws -> T {
        try transaction("BEGIN DEFERRED", body)
    }

    private func transaction<T>(_ begin: String, _ body: () throws -> T) throws -> T {
        lock()
        defer { unlock() }
        try run(begin)
        do {
            let result = try body()
            try run("COMMIT")
            return result
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    func executeScript(_ script: String) throws {
        lock()
        defer { unlock() }
        guard sqlite3_exec(connection, script, nil, nil, nil) == SQLITE_OK else { throw RelayFailure.storage }
    }

    func run(_ sql: String, _ args: [Value] = []) throws {
        try query(sql, args) { _ in () }
    }

    @discardableResult
    func query<T>(_ sql: String, _ args: [Value] = [], _ map: (OpaquePointer) throws -> T) throws -> [T] {
        lock()
        defer { unlock() }
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &raw, nil) == SQLITE_OK, let statement = raw else {
            throw RelayFailure.storage
        }
        defer { sqlite3_finalize(statement) }

        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in args.enumerated() {
            let index = Int32(offset + 1)
            let status: Int32
            switch value {
            case .text(let text):
                status = sqlite3_bind_text(statement, index, text, -1, copy)
            case .bytes(let bytes):
                status = bytes.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32($0.count), copy) }
            }
            guard status == SQLITE_OK else { throw RelayFailure.storage }
        }

        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(try map(statement))
            case SQLITE_DONE: return rows
            default: throw RelayFailure.storage
            }
        }
    }
}

enum SQLiteColumn {
    static func blob(_ row: OpaquePointer, _ index: Int32) -> Data {
        Data(bytes: sqlite3_column_blob(row, index), count: Int(sqlite3_column_bytes(row, index)))
    }

    static func text(_ row: OpaquePointer, _ index: Int32) -> String {
        String(cString: sqlite3_column_text(row, index))
    }

    static func optionalText(_ row: OpaquePointer, _ index: Int32) -> String? {
        sqlite3_column_type(row, index) == SQLITE_NULL ? nil : text(row, index)
    }
}
