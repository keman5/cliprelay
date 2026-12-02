import Foundation
import SQLite3

struct HistoryCapacity {
    static let byteLimit: Int64 = 160_000_000
    static let recentLimit = 1_000
    static let storedBytes = "COALESCE(SUM(length(data)),0)"
    private static let trimTarget: Int64 = 150_000_000
    private static let outsideHubCache = "id NOT IN (SELECT id FROM hub_history)"

    let database: SQLiteConnection

    // Called inside the transaction that saved these records.
    func pruneAfterSave(protecting saved: Set<String>) throws {
        try database.run("""
            DELETE FROM clips WHERE pinned=0 AND \(Self.outsideHubCache)
            AND rowid NOT IN (
                SELECT rowid FROM clips WHERE \(Self.outsideHubCache)
                ORDER BY rowid DESC LIMIT \(Self.recentLimit)
            )
            AND id NOT IN (\(DeliveryQueue.queuedClipIDs))
            """)
        var size = try database.query("""
            SELECT \(Self.storedBytes) FROM clips WHERE \(Self.outsideHubCache)
            """) { sqlite3_column_int64($0, 0) }.first ?? 0
        guard size > Self.byteLimit else { return }

        let removable = try database.query("""
            SELECT id,length(data) FROM clips WHERE pinned=0
            AND id NOT IN (\(DeliveryQueue.queuedClipIDs))
            AND \(Self.outsideHubCache)
            ORDER BY rowid
            """) { (SQLiteColumn.text($0, 0), sqlite3_column_int64($0, 1)) }
        for (id, bytes) in removable where !saved.contains(id) {
            try database.run("DELETE FROM clips WHERE id=?", [.text(id)])
            size -= bytes
            if size <= Self.trimTarget { break }
        }
        guard size <= Self.byteLimit else { throw RelayFailure.storage }
    }

    // Archive import reserves space for all stored history, including the device cache.
    func validateImport() throws {
        let size = try database.query("SELECT \(Self.storedBytes) FROM clips") {
            sqlite3_column_int64($0, 0)
        }.first ?? 0
        guard size <= Self.byteLimit else { throw RelayFailure.storage }
    }
}
