import Foundation
import SQLite3

struct Summary: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    let kind: String
    let source: String
    let pinned: Bool
    var date: Date? = nil
    var type: String? = nil
    var burn = false
    var expires: Date? = nil
    var expirySeconds: Double? = nil
    var localOnly = false
    var received: Bool? = nil
    var lastCopied: Date? = nil
    var historyRank: Int64 = 0
    var fromHub = false
    var sourceDevice: SourceDevice? = nil

    func receivedPeerName(knownPeerNames: Set<String>) -> String? {
        // Old rows can have a source name without a recorded direction.
        let isReceived = received ?? knownPeerNames.contains(source)
        return isReceived ? source : nil
    }
}

final class HistoryReader {
    static let pageSize = 30

    struct Page {
        let count: Int
        let index: Int
        let rows: [Summary]
    }

    private let database: SQLiteConnection
    private struct HistoryFilter: Equatable {
        let kind: String
        let search: String

        // The keyboard uses a name filter. Full-text history search also reads the clip body.
        static let predicate = "(?='' OR kind=? OR (?='Pinned' AND history_pinned=1)) AND instr(lower(name),lower(?))>0"
        var bindings: [SQLiteConnection.Value] { [.text(kind), .text(kind), .text(kind), .text(search)] }
    }

    private struct PageKey: Equatable {
        let filter: HistoryFilter
        let offset: Int
        let pinnedFirst: Bool
    }
    private var cachedPages: [(key: PageKey, rows: [Summary])] = []
    private var cacheVersion: (local: Int64, external: Int64) = (-1, -1)

    init(database: SQLiteConnection) {
        self.database = database
    }

    func clearCache() {
        database.lock()
        defer { database.unlock() }
        cachedPages.removeAll()
    }

    func count(kind: String, search: String) throws -> Int {
        try count(HistoryFilter(kind: kind, search: search))
    }

    private func count(_ filter: HistoryFilter) throws -> Int {
        try database.query("SELECT COUNT(*) FROM clipboard_history WHERE \(HistoryFilter.predicate)", filter.bindings) {
            Int(sqlite3_column_int64($0, 0))
        }.first ?? 0
    }

    func all() throws -> [Summary] {
        try database.query("SELECT \(Self.summaryColumns) FROM clipboard_history ORDER BY history_pinned DESC, history_rowid DESC",
                           [], Self.summary)
    }

    func page(kind: String, search: String, offset: Int, pinnedFirst: Bool) throws -> [Summary] {
        database.lock()
        defer { database.unlock() }
        return try page(PageKey(filter: HistoryFilter(kind: kind, search: search),
                                offset: max(0, offset), pinnedFirst: pinnedFirst))
    }

    func keyboardPage(kind: String, index: Int) throws -> Page {
        try database.readSnapshot {
            let filter = HistoryFilter(kind: kind, search: "")
            let count = try count(filter)
            let last = max(0, (count - 1) / Self.pageSize)
            let index = min(max(0, index), last)
            let key = PageKey(filter: filter, offset: index * Self.pageSize, pinnedFirst: true)
            return try Page(count: count, index: index, rows: page(key))
        }
    }

    private func page(_ key: PageKey) throws -> [Summary] {
        let version = try database.changeVersion()
        if version != cacheVersion {
            cachedPages.removeAll(keepingCapacity: true)
            cacheVersion = version
        }
        if let index = cachedPages.firstIndex(where: { $0.key == key }) {
            let hit = cachedPages.remove(at: index)
            cachedPages.append(hit)
            return hit.rows
        }
        let order = (key.pinnedFirst ? "history_pinned DESC, " : "") +
            "(SELECT MAX(position) FROM hub_history WHERE id=clipboard_history.id) DESC, history_rowid DESC"
        let rows = try database.query("""
            SELECT \(Self.summaryColumns) FROM clipboard_history WHERE \(HistoryFilter.predicate)
            ORDER BY \(order) LIMIT \(Self.pageSize) OFFSET CAST(? AS INTEGER)
            """, key.filter.bindings + [.text(String(key.offset))], Self.summary)
        if cachedPages.count == 4 { cachedPages.removeFirst() }
        cachedPages.append((key, rows))
        return rows
    }

    private static let summaryColumns = "id,name,kind,source,history_pinned,captured,uti,history_burn,expires,shared,expiry_seconds,received,last_copied,history_rowid,EXISTS(SELECT 1 FROM hub_history WHERE id=clipboard_history.id),source_device"

    private static func summary(_ statement: OpaquePointer) -> Summary {
        func date(_ column: Int32) -> Date? {
            sqlite3_column_type(statement, column) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: sqlite3_column_double(statement, column))
        }
        return Summary(id: SQLiteColumn.text(statement, 0), name: SQLiteColumn.text(statement, 1), kind: SQLiteColumn.text(statement, 2),
                       source: SQLiteColumn.text(statement, 3), pinned: sqlite3_column_int(statement, 4) != 0,
                       date: date(5), type: sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil : SQLiteColumn.text(statement, 6),
                       burn: sqlite3_column_int(statement, 7) != 0, expires: date(8),
                       expirySeconds: sqlite3_column_type(statement, 10) == SQLITE_NULL ? nil : sqlite3_column_double(statement, 10),
                       localOnly: sqlite3_column_int(statement, 9) == 0,
                       received: sqlite3_column_type(statement, 11) == SQLITE_NULL ? nil : sqlite3_column_int(statement, 11) != 0,
                       lastCopied: date(12), historyRank: sqlite3_column_int64(statement, 13),
                       fromHub: sqlite3_column_int(statement, 14) != 0,
                       sourceDevice: SQLiteColumn.optionalText(statement, 15).flatMap(SourceDevice.init(rawValue:)))
    }

    static func search(at databaseURL: URL, for search: String) throws -> [Summary] {
        try Task.checkCancellation()
        // A WAL reader keeps full-text scans off the connection used for clipboard writes and UI reads.
        let reader = try SQLiteConnection(databaseURL, readOnly: true)
        let decoder = PropertyListDecoder()
        let matches: [Summary?] = try reader.query("""
            SELECT \(summaryColumns), CASE WHEN kind IN ('Text', 'Rich text') THEN data END
            FROM clipboard_history
            """) { statement in
            try Task.checkCancellation()
            let row = summary(statement)
            if row.name.localizedCaseInsensitiveContains(search) { return row }
            guard sqlite3_column_type(statement, 16) != SQLITE_NULL else { return nil }
            let clip = try decoder.decode(Clip.self, from: SQLiteColumn.blob(statement, 16))
            return clip.text?.localizedCaseInsensitiveContains(search) == true ? row : nil
        }
        return matches.compactMap { $0 }.sorted { first, second in
            if first.pinned != second.pinned { return first.pinned }
            return first.historyRank > second.historyRank
        }
    }
}
