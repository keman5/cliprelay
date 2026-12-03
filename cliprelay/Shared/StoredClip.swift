import Foundation
import SQLite3

enum StoredClip {
    enum Origin {
        case local, received, archive

        var received: Bool? {
            switch self {
            case .local: false
            case .received: true
            case .archive: nil
            }
        }
    }

    static let columns = "data,source_device"
    static func unexpired(_ expiryColumn: String = "expires") -> String {
        "(\(expiryColumn) IS NULL OR \(expiryColumn) > unixepoch())"
    }

    static func read(_ id: String, from database: SQLiteConnection) throws -> Clip? {
        try database.query("SELECT \(columns) FROM clips WHERE id=? AND \(unexpired())",
                           [.text(id)], decode).first
    }

    static func readForExport(_ id: String, from database: SQLiteConnection) throws -> Clip? {
        try database.query("""
            SELECT \(columns),id IN (SELECT id FROM private_clips) FROM clips WHERE id=?
            """, [.text(id)]) { row in
            var clip = try decode(row)
            if sqlite3_column_int(row, 2) != 0 { clip.deviceOnly = true }
            return clip
        }.first
    }

    static func decode(_ statement: OpaquePointer) throws -> Clip {
        var clip = try decodePayload(statement)
        clip.sourceDevice = SQLiteColumn.optionalText(statement, 1) ?? clip.sourceDevice
        return clip
    }

    private static func insert(_ clip: Clip, source: String, pinned: Bool = false, key: String,
                               origin: Origin, captured: Date? = nil, into database: SQLiteConnection) throws {
        var clip = clip
        let received = origin.received
        if received == false { clip.sourceDevice = localSourceDevice(for: clip) }
        try database.run("""
            INSERT INTO clips(id,name,kind,source,pinned,data,content_key,captured,uti,shared,received,source_device)
            VALUES(?,?,?,?,CAST(? AS INTEGER),?,?,CAST(? AS REAL),?,CAST(? AS INTEGER),CAST(NULLIF(?,'') AS INTEGER),NULLIF(?,''))
            """, [.text(clip.id.uuidString), .text(clip.name), .text(clip.kind), .text(source),
                  .text(pinned ? "1" : "0"), .bytes(try Codec.pack(clip)), .text(key),
                  .text(String((captured ?? clip.date).timeIntervalSince1970)), .text(clip.type),
                  .text(received == true ? "1" : "0"), .text(received.map { $0 ? "1" : "0" } ?? ""),
                  .text(clip.sourceDevice ?? "")])
    }

    static func insertHubCopy(_ clip: Clip, source: String, pinned: Bool, into database: SQLiteConnection) throws {
        try clip.validate()
        try insert(clip, source: source, pinned: pinned, key: clip.historyContentKey, origin: .received, into: database)
    }

    // Returns false for an exact-ID replay. Capture metadata belongs to the original stored row.
    static func insertIfNew(_ clip: Clip, source: String, pinned: Bool = false, origin: Origin,
                            into database: SQLiteConnection) throws -> Bool {
        try clip.validate()
        guard try !containsMatchingID(for: clip, in: database) else { return false }

        let key = clip.historyContentKey
        let isReceived = origin == .received
        let previousID = isReceived ? try database.query("SELECT id FROM clipboard_history WHERE content_key=?", [.text(key)]) {
            SQLiteColumn.text($0, 0)
        }.first : nil
        try insert(clip, source: source, pinned: pinned, key: key, origin: origin,
                   captured: isReceived ? .now : nil, into: database)
        if let previousID { try inheritExpiry(from: previousID, to: clip.id.uuidString, in: database) }
        return true
    }

    // A replay may carry different capture metadata, but its payload must match the stored ID.
    private static func containsMatchingID(for clip: Clip, in database: SQLiteConnection) throws -> Bool {
        let existing = try database.query("SELECT data FROM clips WHERE id=?",
                                          [.text(clip.id.uuidString)], decodePayload).first
        guard let existing else { return false }
        guard existing.bytes == clip.bytes, existing.type == clip.type,
              existing.plain == clip.plain, existing.kind == clip.kind else { throw RelayFailure.invalid }
        return true
    }

    static func recordLocalCopy(_ clip: Clip, source: String, requiresOwnID: Bool, privateToDevice: Bool,
                                in database: SQLiteConnection) throws -> String {
        let key = clip.historyContentKey
        let latest = try latestLocalCopy(key: key, in: database)
        let existing = latest?.clip
        if let existing, existing.type == clip.type, existing.name == clip.name, existing.plain == clip.plain,
           existing.isFile == clip.isFile, existing.bytes == clip.bytes, !requiresOwnID || existing.id == clip.id,
           !privateToDevice || latest?.isPrivate == true {
            try refreshLocalCopy(existing, with: clip, source: source, in: database)
            return existing.id.uuidString
        }

        let id = clip.id.uuidString
        try insert(clip, source: source, key: key, origin: .local, into: database)
        if privateToDevice { try markPrivate(id, in: database) }
        if let existing { try inheritExpiry(from: existing.id.uuidString, to: id, in: database) }
        return id
    }

    static func markPrivate(_ id: String, in database: SQLiteConnection) throws {
        try database.run("INSERT OR IGNORE INTO private_clips VALUES(?)", [.text(id)])
    }

    private static func latestLocalCopy(key: String, in database: SQLiteConnection) throws -> (clip: Clip, isPrivate: Bool)? {
        try database.query("""
            SELECT data,id IN (SELECT id FROM private_clips) FROM clips WHERE content_key=? AND \(unexpired())
            AND received=0 AND id NOT IN (SELECT id FROM hub_history)
            ORDER BY captured DESC, rowid DESC LIMIT 1
            """, [.text(key)]) { row in
            (try decodePayload(row), sqlite3_column_int(row, 1) != 0)
        }.first
    }

    private static func refreshLocalCopy(_ existing: Clip, with clip: Clip, source: String, in database: SQLiteConnection) throws {
        let id = existing.id.uuidString
        let captured = String(clip.date.timeIntervalSince1970)
        try markRecent(id, in: database)
        try database.run("UPDATE clips SET source=?, captured=MAX(captured, CAST(? AS REAL)) WHERE id=?",
                         [.text(source), .text(captured), .text(id)])
        if let device = localSourceDevice(for: clip), device != existing.sourceDevice {
            var updated = existing
            updated.sourceDevice = device
            try database.run("UPDATE clips SET source_device=?,data=? WHERE id=?",
                             [.text(device), .bytes(try Codec.pack(updated)), .text(id)])
        }
    }

    private static func inheritExpiry(from previousID: String, to id: String, in database: SQLiteConnection) throws {
        try database.run("""
            UPDATE clips SET (expires,expiry_seconds)=
                (SELECT expires,expiry_seconds FROM clips WHERE id=?)
            WHERE id=?
            """, [.text(previousID), .text(id)])
    }

    private static let sameContent = "content_key=(SELECT content_key FROM clips WHERE id=?)"

    static func deleteMatchingContent(_ id: String, in database: SQLiteConnection) throws -> [String] {
        try deleteRows(where: sameContent, arguments: [.text(id)], in: database)
    }

    struct Expiration {
        private let condition: String
        private let arguments: [SQLiteConnection.Value]

        init(now: Date, retentionHours: Int) {
            let timestamp = now.timeIntervalSince1970
            if retentionHours > 0 {
                let cutoff = timestamp - Double(retentionHours) * 3_600
                condition = "expires <= CAST(? AS REAL) OR (pinned=0 AND captured <= CAST(? AS REAL))"
                arguments = [.text(String(timestamp)), .text(String(cutoff))]
            } else {
                condition = "expires <= CAST(? AS REAL)"
                arguments = [.text(String(timestamp))]
            }
        }

        func hasMatches(in database: SQLiteConnection) throws -> Bool {
            try !database.query("SELECT 1 FROM clips WHERE \(condition) LIMIT 1", arguments) { _ in () }.isEmpty
        }

        func deleteMatches(in database: SQLiteConnection) throws -> [String] {
            try StoredClip.deleteRows(where: condition, arguments: arguments, in: database)
        }
    }

    private static func deleteRows(where condition: String, arguments: [SQLiteConnection.Value],
                                   in database: SQLiteConnection) throws -> [String] {
        try database.query("DELETE FROM clips WHERE \(condition) RETURNING id", arguments) {
            SQLiteColumn.text($0, 0)
        }
    }

    static func burnsAfterUse(_ id: String, in database: SQLiteConnection) throws -> Bool {
        try database.query("SELECT MAX(burn) FROM clips WHERE \(sameContent) AND \(unexpired())", [.text(id)]) {
            sqlite3_column_int($0, 0) != 0
        }.first ?? false
    }

    static func recordUse(_ id: String, at date: Date, in database: SQLiteConnection) throws {
        try markRecent(id, in: database)
        try database.run("UPDATE clips SET last_copied=CAST(? AS REAL) WHERE id=?",
                         [.text(String(date.timeIntervalSince1970)), .text(id)])
    }

    static func setBurn(_ id: String, _ enabled: Bool, in database: SQLiteConnection) throws {
        try database.run("UPDATE clips SET burn=CAST(? AS INTEGER) WHERE \(sameContent)",
                         [.text(enabled ? "1" : "0"), .text(id)])
    }

    static func setExpiry(_ id: String, after seconds: TimeInterval?, at date: Date, in database: SQLiteConnection) throws {
        let expiry = seconds.map { String(floor(date.timeIntervalSince1970 + $0)) } ?? ""
        try database.run("""
            UPDATE clips SET expires=CAST(NULLIF(?, '') AS REAL), expiry_seconds=CAST(NULLIF(?, '') AS REAL)
            WHERE \(sameContent)
            """, [.text(expiry), .text(seconds.map { String($0) } ?? ""), .text(id)])
    }

    static func togglePin(_ id: String, in database: SQLiteConnection) throws {
        try database.run("""
            UPDATE clips SET pinned=1-(SELECT history_pinned FROM clipboard_history WHERE \(sameContent))
            WHERE \(sameContent) AND \(unexpired())
            """, [.text(id), .text(id)])
    }

    static func setPinned(_ id: String, in database: SQLiteConnection) throws {
        try database.run("UPDATE clips SET pinned=1 WHERE \(sameContent)", [.text(id)])
    }

    private static func markRecent(_ id: String, in database: SQLiteConnection) throws {
        try database.run("UPDATE clips SET rowid=(SELECT MAX(rowid)+1 FROM clips) WHERE id=?", [.text(id)])
    }

    private static func localSourceDevice(for clip: Clip) -> String? {
        clip.sourceDevice ?? SourceDevice.current?.rawValue
    }

    private static func decodePayload(_ statement: OpaquePointer) throws -> Clip {
        try Codec.read(Clip.self, SQLiteColumn.blob(statement, 0))
    }
}
