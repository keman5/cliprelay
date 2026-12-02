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
}

struct HubHistoryEntry: Codable, Equatable {
    let id: UUID
    let pinned: Bool
    let expires: Date?
    var captured: Date? = nil
}

struct SavedPhrase: Identifiable, Codable, Equatable {
    var id = UUID()
    var text = ""
    var code = ""
    var folder = ""
    func validate() throws {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, text.count <= 500,
              text.utf8.count <= 32_768, code.utf8.count <= 10,
              code.utf8.allSatisfy({ (97...122).contains($0) }), folder.count <= 32,
              ![text, folder].contains(where: { $0.utf8.contains(0) }) else { throw RelayFailure.invalid }
    }
}

final class Library {
    let root: URL
    private let database: SQLiteConnection
    private typealias Value = SQLiteConnection.Value
    let deliveries: DeliveryQueue
    private struct PageKey: Equatable {
        let kind: String, search: String, offset: Int
        let pinnedFirst: Bool
    }
    private var cachedPages: [(key: PageKey, rows: [Summary])] = []
    private var cacheVersion: (local: Int64, external: Int64) = (-1, -1)
    static func directory() throws -> URL {
        #if os(iOS)
        guard let root = AppGroup.container else { throw RelayFailure.storage }
        return root.appendingPathComponent("Library/ClipRelay")
        #else
        return try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true).appendingPathComponent("cc.macseek.cliprelay")
        #endif
    }
    init(_ root: URL) throws {
        self.root = root
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        database = try SQLiteConnection(root.appendingPathComponent("history.sqlite"), readOnly: false)
        deliveries = DeliveryQueue(database: database)
        try LibrarySchema.prepare(database) { phrase in
            if (try? phrase.validate()) != nil, try phraseCount() < 1000 { try savePhrase(phrase) }
        }
    }

    func phraseCount() throws -> Int {
        try database.query("SELECT COUNT(*) FROM phrases") { Int(sqlite3_column_int($0,0)) }.first ?? 0
    }
    func phrases(offset: Int = 0, limit: Int = 30, code: String = "") throws -> [SavedPhrase] {
        try database.query("SELECT id,body,code,folder FROM phrases WHERE ?='' OR code=? ORDER BY rank DESC,id LIMIT CAST(? AS INTEGER) OFFSET CAST(? AS INTEGER)",
                  [.text(code), .text(code), .text(String(limit)), .text(String(offset))]) { row in
            SavedPhrase(id: UUID(uuidString: SQLiteColumn.text(row,0))!, text: SQLiteColumn.text(row,1), code: SQLiteColumn.text(row,2), folder: SQLiteColumn.text(row,3))
        }
    }
    func savePhrase(_ p: SavedPhrase) throws {
        try p.validate()
        let id = p.id.uuidString
        try database.run("""
            INSERT INTO phrases(id,body,code,folder,rank) SELECT ?,?,?,?,COALESCE(MAX(rank),0)+1 FROM phrases
            HAVING COUNT(*)<1000 OR EXISTS(SELECT 1 FROM phrases WHERE id=?)
            ON CONFLICT(id) DO UPDATE SET body=excluded.body,code=excluded.code,folder=excluded.folder
            """, [.text(id), .text(p.text), .text(p.code), .text(p.folder), .text(id)])
        guard try database.query("SELECT 1 FROM phrases WHERE id=?", [.text(id)], {_ in true}).first == true else { throw RelayFailure.storage }
    }
    func movePhraseFirst(_ id: UUID) throws {
        try database.run("UPDATE phrases SET rank=(SELECT MAX(rank)+1 FROM phrases) WHERE id=?", [.text(id.uuidString)])
    }
    func deletePhrase(_ id: UUID) throws { try database.run("DELETE FROM phrases WHERE id=?", [.text(id.uuidString)]) }
    struct Usage {
        let entries: Int64, historyBytes: Int64, jobs: Int64, queuedBytes: Int64
    }
    func usage() throws -> Usage {
        let sql = """
            SELECT COUNT(DISTINCT content_key),COALESCE(SUM(length(data)),0),
            \(DeliveryQueue.usageColumns)
            FROM clips
            """
        guard let value = try database.query(sql, [], { row in
            Usage(entries: sqlite3_column_int64(row, 0), historyBytes: sqlite3_column_int64(row, 1),
                  jobs: sqlite3_column_int64(row, 2), queuedBytes: sqlite3_column_int64(row, 3))
        }).first else { throw RelayFailure.storage }
        return value
    }
    private func insert(_ clip: Clip, source: String, pinned: Bool = false, key: String, received: Bool? = false,
                        captured: Date? = nil) throws {
        var clip = clip
        if received == false && clip.sourceDevice == nil { clip.sourceDevice = SourceDevice.current?.rawValue }
        try database.run("INSERT INTO clips(id,name,kind,source,pinned,data,content_key,captured,uti,shared,received,source_device) VALUES(?,?,?,?,CAST(? AS INTEGER),?,?,CAST(? AS REAL),?,CAST(? AS INTEGER),CAST(NULLIF(?,'') AS INTEGER),NULLIF(?,''))",
                [.text(clip.id.uuidString), .text(clip.name), .text(clip.kind), .text(source),
                 .text(pinned ? "1" : "0"), .bytes(try Codec.pack(clip)), .text(key),
                 .text(String((captured ?? clip.date).timeIntervalSince1970)), .text(clip.type), .text(received == true ? "1" : "0"),
                 .text(received.map { $0 ? "1" : "0" } ?? ""), .text(clip.sourceDevice ?? "")])
    }

    // Incoming messages and archives retain their original IDs for retries and acknowledgements.
    func save(_ clip: Clip, source: String, sendToPeers: Bool = false, received: Bool = false,
              privateToDevice: Bool = false, targeted: (sender: Identity, peers: [Peer])? = nil,
              terminalReceipt: (receipt: TerminalReceipt, peer: Peer, wire: Data)? = nil) throws {
        try database.write {
            try clip.validate()
            let id = clip.id.uuidString
            let stored = try database.query("SELECT data FROM clips WHERE id=?", [.text(id)], {SQLiteColumn.blob($0,0)}).first
            if let previous = stored {
                let existing = try Codec.read(Clip.self, previous)
                guard existing.bytes == clip.bytes, existing.type == clip.type, existing.plain == clip.plain,
                      existing.kind == clip.kind else { throw RelayFailure.invalid }
            } else {
                let key = clip.historyContentKey
                let duplicate = received ? try database.query("SELECT id FROM clipboard_history WHERE content_key=?", [.text(key)]) {
                    SQLiteColumn.text($0, 0)
                }.first : nil
                try insert(clip, source: source, key: key, received: received, captured: received ? .now : nil)
                if let duplicate {
                    try database.run("""
                        UPDATE clips SET (expires,expiry_seconds)=
                            (SELECT expires,expiry_seconds FROM clips WHERE id=?)
                        WHERE id=?
                        """, [.text(duplicate), .text(id)])
                }
            }
            if sendToPeers {
                try deliveries.enqueueSharedCopies(id)
            }
            if privateToDevice || clip.deviceOnly == true || targeted != nil {
                try database.run("INSERT OR IGNORE INTO private_clips VALUES(?)", [.text(id)])
            }
            if let targeted {
                let allowed = try peers()
                guard !targeted.peers.isEmpty, targeted.peers.allSatisfy(allowed.contains) else {
                    throw RelayFailure.unauthorized
                }
                try deliveries.enqueueTargeted(self.clip(id), clipID: id, from: targeted.sender, to: targeted.peers,
                                               resending: stored != nil)
            }
            if let (receipt, peer, wire) = terminalReceipt {
                try deliveries.enqueueReceipt(receipt, to: peer, wire: wire)
            }
            try prune(protecting: [id])
        }
    }

    @discardableResult
    func saveCopies(_ clips: [Clip], source: String, sendToPeers: Bool = false, privateToDevice: Bool = false) throws -> Set<String> {
        return try database.write {
            let shouldQueue = try sendToPeers && !database.query("SELECT 1 FROM effective_peers LIMIT 1") { _ in true }.isEmpty
            var saved: Set<String> = []
            for clip in clips {
                try clip.validate()
                let key = clip.historyContentKey
                let incomingID = clip.id.uuidString
                let previous = try database.query("""
                    SELECT data FROM clips WHERE content_key=? AND (expires IS NULL OR expires > unixepoch())
                    AND received=0 AND id NOT IN (SELECT id FROM hub_history)
                    ORDER BY captured DESC, rowid DESC LIMIT 1
                    """, [.text(key)]) { SQLiteColumn.blob($0, 0) }.first
                let existing = try previous.map { try Codec.read(Clip.self, $0) }
                let id: String
                if var existing, existing.type == clip.type, existing.name == clip.name, existing.plain == clip.plain,
                   existing.isFile == clip.isFile, existing.bytes == clip.bytes, !shouldQueue || existing.id == clip.id {
                    id = existing.id.uuidString
                    try markRecent(id)
                    try database.run("UPDATE clips SET source=?, captured=MAX(captured, CAST(? AS REAL)) WHERE id=?",
                            [.text(source), .text(String(clip.date.timeIntervalSince1970)), .text(id)])
                    if let device = clip.sourceDevice ?? SourceDevice.current?.rawValue, device != existing.sourceDevice {
                        existing.sourceDevice = device
                        try database.run("UPDATE clips SET source_device=?,data=? WHERE id=?",
                                [.text(device), .bytes(try Codec.pack(existing)), .text(id)])
                    }
                } else {
                    id = incomingID
                    try insert(clip, source: source, key: key)
                    if privateToDevice {
                        try database.run("INSERT OR IGNORE INTO private_clips VALUES(?)", [.text(id)])
                    }
                    if let existing {
                        try database.run("""
                            UPDATE clips SET (expires,expiry_seconds)=
                                (SELECT expires,expiry_seconds FROM clips WHERE id=?)
                            WHERE id=?
                            """, [.text(existing.id.uuidString), .text(id)])
                    }
                }
                if shouldQueue {
                    try deliveries.enqueueSharedCopies(id)
                }
                saved.insert(id)
            }
            try prune(protecting: saved)
            return saved
        }
    }

    func markRecent(_ id: String) throws {
        try database.run("UPDATE clips SET rowid=(SELECT MAX(rowid)+1 FROM clips) WHERE id=?", [.text(id)])
    }

    private func prune(protecting saved: Set<String>) throws {
        try database.run("""
            DELETE FROM clips WHERE pinned=0 AND id NOT IN (SELECT id FROM hub_history)
            AND rowid NOT IN (
                SELECT rowid FROM clips WHERE id NOT IN (SELECT id FROM hub_history) ORDER BY rowid DESC LIMIT 1000
            )
            AND id NOT IN (\(DeliveryQueue.queuedClipIDs))
            """)
        var size = try database.query("SELECT COALESCE(SUM(length(data)),0) FROM clips WHERE id NOT IN (SELECT id FROM hub_history)") { sqlite3_column_int64($0, 0) }.first ?? 0
        guard size > 160_000_000 else { return }
        let removable = try database.query("""
            SELECT id,length(data) FROM clips WHERE pinned=0
            AND id NOT IN (\(DeliveryQueue.queuedClipIDs))
            AND id NOT IN (SELECT id FROM hub_history)
            ORDER BY rowid
            """) { (SQLiteColumn.text($0, 0), sqlite3_column_int64($0, 1)) }
        for (id, bytes) in removable where !saved.contains(id) {
            try database.run("DELETE FROM clips WHERE id=?", [.text(id)])
            size -= bytes
            if size <= 150_000_000 { break }
        }
        guard size <= 160_000_000 else { throw RelayFailure.storage }
    }

    func recordCount(kind: String, search: String = "") throws -> Int {
        try purgeExpired()
        return try database.query("SELECT COUNT(*) FROM clipboard_history WHERE (?='' OR kind=? OR (?='Pinned' AND history_pinned=1)) AND instr(lower(name),lower(?))>0", [.text(kind), .text(kind), .text(kind), .text(search)]) {
            Int(sqlite3_column_int64($0, 0))
        }.first ?? 0
    }
    func changeVersion() throws -> (Int64, Int64) {
        database.lock(); defer { database.unlock() }
        // External connections and this connection have separate SQLite change counters.
        let external = try database.query("PRAGMA data_version") { sqlite3_column_int64($0, 0) }.first ?? 0
        return (database.totalChanges, external)
    }
    func page(kind:String="",search:String="",offset:Int=0,pinnedFirst:Bool=false) throws -> [Summary] {
        database.lock(); defer { database.unlock() }
        try purgeExpired()
        let version = try changeVersion()
        if version != cacheVersion {
            cachedPages.removeAll(keepingCapacity: true)
            cacheVersion = version
        }
        let key = PageKey(kind: kind, search: search, offset: max(0, offset), pinnedFirst: pinnedFirst)
        if let index = cachedPages.firstIndex(where: { $0.key == key }) {
            let hit = cachedPages.remove(at: index)
            cachedPages.append(hit)
            return hit.rows
        }
        let order = (pinnedFirst ? "history_pinned DESC, " : "") + "(SELECT MAX(position) FROM hub_history WHERE id=clipboard_history.id) DESC, history_rowid DESC"
        let rows = try database.query("SELECT \(Self.summaryColumns) FROM clipboard_history WHERE (?='' OR kind=? OR (?='Pinned' AND history_pinned=1)) AND instr(lower(name),lower(?))>0 ORDER BY \(order) LIMIT 30 OFFSET CAST(? AS INTEGER)",[.text(kind),.text(kind),.text(kind),.text(search),.text(String(key.offset))]) { s in
            self.summary(s)
        }
        if cachedPages.count == 4 { cachedPages.removeFirst() }
        cachedPages.append((key, rows))
        return rows
    }
    private static let summaryColumns = "id,name,kind,source,history_pinned,captured,uti,history_burn,expires,shared,expiry_seconds,received,last_copied,history_rowid,EXISTS(SELECT 1 FROM hub_history WHERE id=clipboard_history.id),source_device"

    private func summary(_ statement: OpaquePointer) -> Summary {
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

    func hubHistory() throws -> [HubHistoryEntry] {
        database.lock(); defer { database.unlock() }
        try purgeExpired()
        let entries = try database.query("SELECT id,history_pinned,expires,captured FROM clipboard_history WHERE history_burn=0 AND id NOT IN (SELECT id FROM private_clips) ORDER BY history_pinned DESC,history_rowid DESC") { row in
            let expires = sqlite3_column_type(row, 2) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(row, 2))
            return UUID(uuidString: SQLiteColumn.text(row, 0)).map {
                HubHistoryEntry(id: $0, pinned: sqlite3_column_int(row, 1) != 0, expires: expires,
                                captured: Date(timeIntervalSince1970: sqlite3_column_double(row, 3)))
            }
        }
        return entries.compactMap { $0 }
    }

    func hubClip(_ id: UUID) throws -> Clip {
        let clip = try database.query("""
            SELECT data,source_device FROM clips WHERE id=? AND (expires IS NULL OR expires > unixepoch())
            AND id NOT IN (SELECT id FROM private_clips)
            AND NOT EXISTS (
                SELECT 1 FROM clips AS duplicate WHERE duplicate.content_key=clips.content_key
                AND duplicate.burn=1 AND (duplicate.expires IS NULL OR duplicate.expires > unixepoch())
            )
            """, [.text(id.uuidString)], storedClip).first
        guard let clip else { throw RelayFailure.unavailable }
        return clip
    }

    func existingHistoryIDs() throws -> Set<String> {
        Set(try database.query("SELECT id FROM clips") { SQLiteColumn.text($0, 0) })
    }

    func cacheHubClip(_ clip: Clip, entry: HubHistoryEntry, from hub: Peer) throws {
        try database.write {
            guard try directPeers().contains(where: { $0.id == hub.id }) else { throw RelayFailure.unauthorized }
            let id = clip.id.uuidString
            if try database.query("SELECT 1 FROM clips WHERE id=?", [.text(id)], { _ in true }).isEmpty {
                try clip.validate()
                try insert(clip, source: hub.name, pinned: entry.pinned, key: clip.historyContentKey, received: true)
                try database.run("INSERT INTO hub_history VALUES(?,?,0)", [.text(hub.id), .text(id)])
                try updateHubMetadata(entry)
            }
        }
    }

    func applyHubHistory(_ history: [HubHistoryEntry], from hub: Peer) throws {
        try database.write {
            guard try directPeers().contains(where: { $0.id == hub.id }) else { throw RelayFailure.unauthorized }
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

    private init(readOnly root: URL) throws {
        self.root = root
        database = try SQLiteConnection(root.appendingPathComponent("history.sqlite"), readOnly: true)
        deliveries = DeliveryQueue(database: database)
    }

    func history(search: String = "") throws -> [Summary] {
        if !search.isEmpty { return try Self.scanHistory(in: root, for: search) }
        try purgeExpired()
        return try database.query("SELECT \(Self.summaryColumns) FROM clipboard_history ORDER BY history_pinned DESC, history_rowid DESC", [], summary)
    }

    @concurrent static func searchHistory(in root: URL, for search: String) async throws -> [Summary] {
        try scanHistory(in: root, for: search)
    }

    private static func scanHistory(in root: URL, for search: String) throws -> [Summary] {
        try Task.checkCancellation()
        // A WAL reader keeps full-text scans off the connection used for clipboard writes and UI reads.
        let reader = try Library(readOnly: root)
        let decoder = PropertyListDecoder()
        let matches: [Summary?] = try reader.database.query("""
            SELECT \(summaryColumns), CASE WHEN kind IN ('Text', 'Rich text') THEN data END
            FROM clipboard_history
            """) { statement in
            try Task.checkCancellation()
            let row = reader.summary(statement)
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

    func archiveIDs() throws -> [(id: String, source: String, pinned: Bool, captured: Date)] {
        try purgeExpired()
        return try database.query("SELECT id, source, history_pinned, captured FROM clipboard_history ORDER BY history_rowid") {
            (SQLiteColumn.text($0, 0), SQLiteColumn.text($0, 1), sqlite3_column_int($0, 2) != 0,
             Date(timeIntervalSince1970: sqlite3_column_double($0, 3)))
        }
    }
    func importArchive(_ records: [(clip: Clip, source: String, pinned: Bool)], phrases: [SavedPhrase] = [], sendToPeers: Bool = false) throws -> Int {
        return try database.write {
            if sendToPeers, try peers().isEmpty { throw RelayFailure.unauthorized }
            var added = 0
            for p in phrases {
                if try database.query("SELECT 1 FROM phrases WHERE id=?", [.text(p.id.uuidString)], {_ in true}).first == true { continue }
                try savePhrase(p); added += 1
            }
            for (clip, source, pinned) in records {
                try clip.validate()
                let id = clip.id.uuidString
                if let previous = try database.query("SELECT data FROM clips WHERE id=?", [.text(id)], { SQLiteColumn.blob($0, 0) }).first {
                    let existing = try Codec.read(Clip.self, previous)
                    guard existing.bytes == clip.bytes, existing.type == clip.type, existing.plain == clip.plain,
                          existing.kind == clip.kind else {
                        throw RelayFailure.invalid
                    }
                    continue
                }
                try insert(clip, source: source, pinned: pinned, key: clip.historyContentKey, received: nil)
                if sendToPeers { try deliveries.enqueueSharedCopies(id, allowExisting: false) }
                added += 1
            }
            let size = try database.query("SELECT COALESCE(SUM(length(data)),0) FROM clips") { sqlite3_column_int64($0, 0) }.first ?? 0
            guard size <= 160_000_000 else { throw RelayFailure.storage }
            return added
        }
    }
    func prepareSharedSend(_ id: String, from me: Identity, to peer: Peer, maxBytes: Int = .max) throws -> Bool {
        return try database.write {
            if let size = try deliveries.sharedCopySize(id, to: peer), size <= maxBytes {
                try deliveries.enqueue(id, to: peer, wire: clip(id).sealForDelivery(from: me, to: peer))
                try deliveries.completeSharedSend(id, to: peer)
                return true
            }
            return false
        }
    }
    private func storedClip(_ statement: OpaquePointer) throws -> Clip {
        var clip = try Codec.read(Clip.self, SQLiteColumn.blob(statement, 0))
        clip.sourceDevice = SQLiteColumn.optionalText(statement, 1) ?? clip.sourceDevice
        return clip
    }
    func clip(_ id: String) throws -> Clip {
        let clip = try database.query("SELECT data,source_device FROM clips WHERE id=? AND (expires IS NULL OR expires > unixepoch())",
                             [.text(id)], storedClip).first
        guard let clip else { throw RelayFailure.invalid }
        return clip
    }

    func useClip(_ id: String, _ use: (Clip) throws -> Void) throws {
        try database.write {
            let clip = try self.clip(id)
            let burn = try database.query("SELECT MAX(burn) FROM clips WHERE content_key=(SELECT content_key FROM clips WHERE id=?) AND (expires IS NULL OR expires > unixepoch())", [.text(id)]) {
                sqlite3_column_int($0, 0) != 0
            }.first ?? false
            try use(clip)
            if burn {
                try removeMatchingClips(id)
            } else {
                try markRecent(id)
                try database.run("UPDATE clips SET last_copied=CAST(? AS REAL) WHERE id=?",
                        [.text(String(Date.now.timeIntervalSince1970)), .text(id)])
            }
        }
    }

    func setBurn(_ id: String, _ enabled: Bool) throws {
        try database.run("UPDATE clips SET burn=CAST(? AS INTEGER) WHERE content_key=(SELECT content_key FROM clips WHERE id=?)",
                [.text(enabled ? "1" : "0"), .text(id)])
    }

    func setExpiry(_ id: String, after seconds: TimeInterval?, now: Date = .now) throws {
        let expiry = seconds.map { String(floor(now.timeIntervalSince1970 + $0)) } ?? ""
        try database.run("""
                UPDATE clips SET expires=CAST(NULLIF(?, '') AS REAL), expiry_seconds=CAST(NULLIF(?, '') AS REAL)
                WHERE content_key=(SELECT content_key FROM clips WHERE id=?)
                """,
                [.text(expiry), .text(seconds.map { String($0) } ?? ""), .text(id)])
    }

    @discardableResult func purgeExpired() throws -> Bool {
        let hours = ClipRelayPreferences.historyRetentionHours
        let now = Date.now.timeIntervalSince1970
        let cutoff = now - Double(hours) * 3_600
        let condition = "expires <= CAST(? AS REAL)" + (hours > 0 ? " OR (pinned=0 AND captured <= CAST(? AS REAL))" : "")
        let args: [Value] = [.text(String(now))] + (hours > 0 ? [.text(String(cutoff))] : [])
        database.lock(); defer { database.unlock() }
        let ids = try database.query("SELECT id FROM clips WHERE " + condition, args) { SQLiteColumn.text($0, 0) }
        guard !ids.isEmpty else { return false }
        try database.write {
            for id in ids {
                let stillExpired = try database.query("SELECT 1 FROM clips WHERE id=? AND (" + condition + ")",
                                             [.text(id)] + args) { _ in true }.first ?? false
                if stillExpired { try removeClip(id) }
            }
        }
        return true
    }

    func clearHistory() throws {
        try database.write {
            try deliveries.clearPending()
            try database.run("DELETE FROM hub_history")
            try database.run("DELETE FROM clips")
        }
    }

    func clearReadCache() {
        database.lock(); defer { database.unlock() }
        cachedPages.removeAll()
    }

    func pairingDate(_ peer: Peer) throws -> Date? {
        try database.query("SELECT date FROM pairing_dates WHERE peer=?", [.text(peer.id)]) {
            Date(timeIntervalSince1970: sqlite3_column_double($0, 0))
        }.first
    }

    func pin(_ id: String) throws {
        try database.run("""
            UPDATE clips SET pinned=1-(SELECT history_pinned FROM clipboard_history
                WHERE content_key=(SELECT content_key FROM clips WHERE id=?))
            WHERE content_key=(SELECT content_key FROM clips WHERE id=?)
            AND (expires IS NULL OR expires > unixepoch())
            """, [.text(id), .text(id)])
    }

    func setPinned(_ ids: Set<String>) throws {
        try database.write {
            for id in ids {
                try database.run("UPDATE clips SET pinned=1 WHERE content_key=(SELECT content_key FROM clips WHERE id=?)", [.text(id)])
            }
        }
    }

    func delete(_ id: String) throws { try deleteClips([id]) }

    func deleteClips(_ ids: Set<String>) throws {
        try database.write {
            for id in ids { try removeMatchingClips(id) }
        }
    }

    private func removeMatchingClips(_ id: String) throws {
        let ids = try database.query("SELECT id FROM clips WHERE content_key=(SELECT content_key FROM clips WHERE id=?)", [.text(id)]) {
            SQLiteColumn.text($0, 0)
        }
        for id in ids { try removeClip(id) }
    }

    private func removeClip(_ id: String) throws {
        try database.run("DELETE FROM clips WHERE id=?", [.text(id)])
        try database.run("DELETE FROM hub_history WHERE id=?", [.text(id)])
        try deliveries.removePending(forClip: id)
    }
    func pair(_ peer: Peer, address: String? = nil) throws {
        let sql = "INSERT OR REPLACE INTO peers VALUES(?,?)"
        let values: [Value] = [.text(peer.id), .bytes(try Codec.pack(peer))]
        guard let address else {
            try database.run(sql, values)
            return
        }
        try database.write {
            try database.run(sql, values)
            try setLANAddress(address, peer: peer)
        }
    }
    func peers()throws->[Peer] {try database.query("SELECT card FROM effective_peers"){SQLiteColumn.blob($0,0)}.map{try Codec.read(Peer.self,$0)}}
    func directPeers() throws -> [Peer] {
        try database.query("SELECT card FROM peers ORDER BY id"){SQLiteColumn.blob($0,0)}.map{try Codec.read(Peer.self,$0)}
    }
    func trustedDirectoryDevices() throws -> [Peer] {
        try database.query("SELECT card FROM peers JOIN trusted_directory_devices ON owner=id ORDER BY id") {
            SQLiteColumn.blob($0,0)
        }.map { try Codec.read(Peer.self, $0) }
    }
    func setDirectoryTrust(_ trusted: Bool, for owner: String) throws {
        try database.write {
            if trusted {
                guard try !database.query("SELECT 1 FROM peers WHERE id=?", [.text(owner)], { _ in true }).isEmpty
                else { throw RelayFailure.unauthorized }
                try database.run("INSERT OR IGNORE INTO trusted_directory_devices VALUES(?)", [.text(owner)])
            } else {
                try removeDirectoryTrust(from: owner)
                try deliveries.pruneUntrustedPeers()
            }
        }
    }
    func publishedDirectory(_ nonce: UUID, requester: String) throws -> MemberDirectory {
        let rows = try database.query("SELECT value,card FROM directory_revision CROSS JOIN peers WHERE EXISTS(SELECT 1 FROM peers WHERE id=?) ORDER BY id LIMIT 13",
                             [.text(requester)]) { (sqlite3_column_int64($0,0),SQLiteColumn.blob($0,1)) }
        guard let revision = rows.first?.0, rows.count <= 12 else { throw RelayFailure.unavailable }
        return MemberDirectory(nonce: nonce, revision: revision, members: try rows.map { try Codec.read(Peer.self, $0.1) })
    }
    func applyDirectory(_ update: MemberDirectory, from owner: Peer, selfID: String) throws {
        let members = update.members
        guard update.revision >= 0, members.count <= 12, members.contains(where: { $0.id == selfID }),
              Set(members.map(\.id)).count == members.count else { throw RelayFailure.invalid }
        for peer in members { _ = try Peer.parse(peer.code()) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let digest = Codec.hash(try encoder.encode(members.sorted { $0.id < $1.id }))
        try database.write {
            guard try trustedDirectoryDevices().contains(owner) else { throw RelayFailure.unauthorized }
            if let old = try database.query("SELECT revision,digest FROM directory_state WHERE owner=?", [.text(owner.id)], {
                (sqlite3_column_int64($0,0),SQLiteColumn.text($0,1))
            }).first {
                guard update.revision > old.0 || update.revision == old.0 && digest == old.1 else { throw RelayFailure.unauthorized }
            }
            try database.run("INSERT OR REPLACE INTO directory_state VALUES(?,?,?)", [.text(owner.id),.text(String(update.revision)),.text(digest)])
            try database.run("DELETE FROM directory_members WHERE owner=?", [.text(owner.id)])
            for peer in members where peer.id != selfID && peer.id != owner.id {
                try database.run("INSERT INTO directory_members VALUES(?,?,?,unixepoch()+?)",
                        [.text(owner.id),.text(peer.id),.bytes(try Codec.pack(peer)),.text(String(Int(MemberDirectory.lease)))])
            }
            try deliveries.pruneUntrustedPeers()
        }
    }
    private func removeDirectoryTrust(from owner: String) throws {
        try database.run("DELETE FROM trusted_directory_devices WHERE owner=?", [.text(owner)])
        try database.run("DELETE FROM directory_members WHERE owner=?", [.text(owner)])
    }
    func unpair(_ peer:Peer)throws {
        try database.write {
            let copies = try database.query("SELECT id FROM hub_history WHERE hub=?", [.text(peer.id)]) { SQLiteColumn.text($0, 0) }
            for id in copies { try removeHubCopy(id, from: peer) }
            let wasDirectory = try trustedDirectoryDevices().contains { $0.id == peer.id }
            try database.run("DELETE FROM peers WHERE id=?",[.text(peer.id)])
            try database.run("DELETE FROM lan_addresses WHERE peer=?", [.text(peer.id)])
            if wasDirectory {
                try removeDirectoryTrust(from: peer.id)
                try deliveries.pruneUntrustedPeers()
            }
            try deliveries.removePending(forPeer: peer)
        }
    }
    func lanAddress(_ peer: Peer) throws -> String {
        try database.query("SELECT address FROM lan_addresses WHERE peer=?", [.text(peer.id)]) { SQLiteColumn.text($0, 0) }.first ?? ""
    }
    func setLANAddress(_ value: String, peer: Peer) throws {
        guard try peers().contains(peer) else { throw RelayFailure.unauthorized }
        try database.run("INSERT OR REPLACE INTO lan_addresses VALUES(?,?)", [.text(peer.id), .text(value)])
    }
}
