import Foundation
import SQLite3

struct HubHistoryEntry: Codable, Equatable {
    let id: UUID
    let pinned: Bool
    let expires: Date?
    var captured: Date? = nil
}

struct HubHistoryStore {
    let database: SQLiteConnection

    func publishedHistory() throws -> [HubHistoryEntry] {
        let entries = try database.query("""
            SELECT published.id,history.history_pinned,published.expires,published.captured
            FROM clipboard_history AS history
            JOIN clips AS published ON published.rowid = CASE
                WHEN history.id NOT IN (SELECT id FROM private_clips) THEN history.history_rowid
                ELSE (
                    SELECT rowid FROM clips
                    WHERE content_key=history.content_key AND \(StoredClip.unexpired())
                    AND id NOT IN (SELECT id FROM private_clips)
                    ORDER BY captured DESC,rowid DESC LIMIT 1
                )
            END
            WHERE history.history_burn=0
            ORDER BY history.history_pinned DESC,published.rowid DESC
            """) { row in
            let expires = sqlite3_column_type(row, 2) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 2))
            return UUID(uuidString: SQLiteColumn.text(row, 0)).map {
                HubHistoryEntry(id: $0, pinned: sqlite3_column_int(row, 1) != 0, expires: expires,
                                captured: Date(timeIntervalSince1970: sqlite3_column_double(row, 3)))
            }
        }
        return entries.compactMap { $0 }
    }

    func publishedClip(_ id: UUID) throws -> Clip {
        let clip = try database.query("""
            SELECT \(StoredClip.columns) FROM clips WHERE id=? AND \(StoredClip.unexpired())
            AND id NOT IN (SELECT id FROM private_clips)
            AND NOT EXISTS (
                SELECT 1 FROM clips AS duplicate WHERE duplicate.content_key=clips.content_key
                AND duplicate.burn=1 AND \(StoredClip.unexpired("duplicate.expires"))
            )
            """, [.text(id.uuidString)], StoredClip.decode).first
        guard let clip else { throw RelayFailure.unavailable }
        return clip
    }

    // The caller has already checked trust in the same write transaction.
    func cache(_ clip: Clip, entry: HubHistoryEntry, from hub: Peer) throws {
        guard clip.id == entry.id else { throw RelayFailure.invalid }
        let id = entry.id.uuidString
        let exists = try database.query("SELECT 1 FROM clips WHERE id=?", [.text(id)]) { _ in true }.first == true
        guard !exists else { return }
        try StoredClip.insertHubCopy(clip, source: hub.name, pinned: entry.pinned, into: database)
        try database.run("INSERT INTO hub_history VALUES(?,?,0)", [.text(hub.id), .text(id)])
        try updateHubMetadata(entry)
    }

    func apply(_ history: [HubHistoryEntry], from hub: Peer) throws {
        let positions = try database.query("SELECT id,position FROM hub_history WHERE hub=?", [.text(hub.id)]) {
            (SQLiteColumn.text($0, 0), sqlite3_column_int64($0, 1))
        }
        let previous = Dictionary(uniqueKeysWithValues: positions)
        let requested = Set(history.map { $0.id.uuidString })
        for id in previous.keys where !requested.contains(id) { try removeHubCopy(id, from: hub) }
        for (index, entry) in history.enumerated() {
            let id = entry.id.uuidString
            let position = Int64(history.count - index)
            if previous[id] != position {
                try database.run("""
                    INSERT OR REPLACE INTO hub_history SELECT ?,id,CAST(? AS INTEGER) FROM clips
                    WHERE id=? AND received=1
                    """, [.text(hub.id), .text(String(position)), .text(id)])
            }
            try updateHubMetadata(entry)
        }
    }

    func removeAll(from hub: Peer) throws {
        let copies = try database.query("SELECT id FROM hub_history WHERE hub=?", [.text(hub.id)]) {
            SQLiteColumn.text($0, 0)
        }
        for id in copies { try removeHubCopy(id, from: hub) }
    }

    func removeLinks(for id: String) throws {
        try database.run("DELETE FROM hub_history WHERE id=?", [.text(id)])
    }

    func clearLinks() throws {
        try database.run("DELETE FROM hub_history")
    }

    private func updateHubMetadata(_ entry: HubHistoryEntry) throws {
        let pinned = entry.pinned ? "1" : "0"
        let expires = entry.expires.map { String($0.timeIntervalSince1970) } ?? ""
        let captured = entry.captured.map { String($0.timeIntervalSince1970) } ?? ""
        try database.run("""
            UPDATE clips SET pinned=CAST(? AS INTEGER),expires=CAST(NULLIF(?,'') AS REAL),
                             captured=COALESCE(CAST(NULLIF(?,'') AS REAL),captured)
            WHERE id=? AND id IN (SELECT id FROM hub_history)
            AND (pinned IS NOT CAST(? AS INTEGER) OR expires IS NOT CAST(NULLIF(?,'') AS REAL)
                 OR (NULLIF(?,'') IS NOT NULL AND captured IS NOT CAST(? AS REAL)))
            """, [.text(pinned), .text(expires), .text(captured), .text(entry.id.uuidString),
                  .text(pinned), .text(expires), .text(captured), .text(captured)])
    }

    private func removeHubCopy(_ id: String, from hub: Peer) throws {
        try database.run("DELETE FROM hub_history WHERE hub=? AND id=?", [.text(hub.id), .text(id)])
        try database.run("DELETE FROM clips WHERE id=? AND received=1 AND id NOT IN (SELECT id FROM hub_history)", [.text(id)])
    }
}
