import Foundation
import SQLite3

final class Library {
    static let databaseFilename = "history.sqlite"
    let root: URL
    var databaseURL: URL { root.appendingPathComponent(Self.databaseFilename) }
    private let database: SQLiteConnection
    private typealias Value = SQLiteConnection.Value
    let devices: PeerDirectory
    let deliveries: DeliveryQueue
    let phrases: PhraseStore
    private let historyReader: HistoryReader
    private let capacity: HistoryCapacity
    private let hubCache: HubHistoryStore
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
        database = try SQLiteConnection(root.appendingPathComponent(Self.databaseFilename), readOnly: false)
        historyReader = HistoryReader(database: database)
        capacity = HistoryCapacity(database: database)
        hubCache = HubHistoryStore(database: database)
        deliveries = DeliveryQueue(database: database)
        phrases = PhraseStore(database: database)
        devices = PeerDirectory(database: database, deliveries: deliveries)
        try LibrarySchema.prepare(database) { phrase in
            if (try? phrase.validate()) != nil, try phrases.count() < PhraseStore.capacity { try phrases.save(phrase) }
        }
    }

    struct Usage {
        let entries: Int64, historyBytes: Int64, jobs: Int64, queuedBytes: Int64
    }
    func usage() throws -> Usage {
        let sql = """
            SELECT COUNT(DISTINCT content_key),\(HistoryCapacity.storedBytes),
            \(DeliveryQueue.usageColumns)
            FROM clips
            """
        guard let value = try database.query(sql, [], { row in
            Usage(entries: sqlite3_column_int64(row, 0), historyBytes: sqlite3_column_int64(row, 1),
                  jobs: sqlite3_column_int64(row, 2), queuedBytes: sqlite3_column_int64(row, 3))
        }).first else { throw RelayFailure.storage }
        return value
    }
    enum LocalSave {
        case history
        case privateToDevice
        case sendToPeers
    }

    typealias PendingReceipt = (receipt: TerminalReceipt, peer: Peer, wire: Data)

    func save(_ clip: Clip, source: String, mode: LocalSave = .history) throws {
        try writeClip(clip, source: source, origin: .local, privateToDevice: mode == .privateToDevice) { id, _ in
            if mode == .sendToPeers { try deliveries.enqueueSharedCopies(id) }
        }
    }

    func receive(_ clip: Clip, source: String, receipt: PendingReceipt? = nil) throws {
        try writeClip(clip, source: source, origin: .received) { _, _ in
            if let receipt { try deliveries.enqueueReceipt(receipt.receipt, to: receipt.peer, wire: receipt.wire) }
        }
    }

    func queueTargeted(_ clip: Clip, source: String = "Local", from sender: Identity, to peers: [Peer]) throws {
        try writeClip(clip, source: source, origin: .local, privateToDevice: true) { id, alreadyStored in
            let allowed = try devices.peers()
            guard !peers.isEmpty, peers.allSatisfy(allowed.contains) else { throw RelayFailure.unauthorized }
            try deliveries.enqueueTargeted(self.clip(id), clipID: id, from: sender, to: peers, resending: alreadyStored)
        }
    }

    // Received clips keep their original IDs for retries and acknowledgements.
    private func writeClip(_ clip: Clip, source: String, origin: StoredClip.Origin, privateToDevice: Bool = false,
                           afterSave: (String, Bool) throws -> Void) throws {
        try database.write {
            try clip.validate()
            let id = clip.id.uuidString
            let alreadyStored = try StoredClip.containsMatchingID(for: clip, in: database)
            if !alreadyStored {
                let key = clip.historyContentKey
                let received = origin == .received
                let duplicate = received ? try database.query("SELECT id FROM clipboard_history WHERE content_key=?", [.text(key)]) {
                    SQLiteColumn.text($0, 0)
                }.first : nil
                try StoredClip.insert(clip, source: source, key: key, origin: origin,
                                      captured: received ? .now : nil, into: database)
                if let duplicate { try StoredClip.inheritExpiry(from: duplicate, to: id, in: database) }
            }
            if privateToDevice || clip.deviceOnly == true {
                try database.run("INSERT OR IGNORE INTO private_clips VALUES(?)", [.text(id)])
            }
            try afterSave(id, alreadyStored)
            try capacity.pruneAfterSave(protecting: [id])
        }
    }

    @discardableResult
    func saveCopies(_ clips: [Clip], source: String, sendToPeers: Bool = false, privateToDevice: Bool = false) throws -> Set<String> {
        return try database.write {
            let shouldQueue = try sendToPeers && devices.hasPeers()
            var saved: Set<String> = []
            for clip in clips {
                try clip.validate()
                let key = clip.historyContentKey
                let incomingID = clip.id.uuidString
                let existing = try StoredClip.latestLocalCopy(key: key, in: database)
                let id: String
                if let existing, existing.type == clip.type, existing.name == clip.name, existing.plain == clip.plain,
                   existing.isFile == clip.isFile, existing.bytes == clip.bytes, !shouldQueue || existing.id == clip.id {
                    id = existing.id.uuidString
                    try StoredClip.refreshLocalCopy(existing, with: clip, source: source, in: database)
                } else {
                    id = incomingID
                    try StoredClip.insert(clip, source: source, key: key, origin: .local, into: database)
                    if privateToDevice {
                        try database.run("INSERT OR IGNORE INTO private_clips VALUES(?)", [.text(id)])
                    }
                    if let existing {
                        try StoredClip.inheritExpiry(from: existing.id.uuidString, to: id, in: database)
                    }
                }
                if shouldQueue {
                    try deliveries.enqueueSharedCopies(id)
                }
                saved.insert(id)
            }
            try capacity.pruneAfterSave(protecting: saved)
            return saved
        }
    }

    func recordCount(kind: String, search: String = "") throws -> Int {
        try purgeExpired()
        return try historyReader.count(kind: kind, search: search)
    }

    func changeVersion() throws -> (Int64, Int64) {
        try database.changeVersion()
    }

    func page(kind: String = "", search: String = "", offset: Int = 0, pinnedFirst: Bool = false) throws -> [Summary] {
        database.lock()
        defer { database.unlock() }
        try purgeExpired()
        return try historyReader.page(kind: kind, search: search, offset: offset, pinnedFirst: pinnedFirst)
    }

    func keyboardHistoryPage(kind: String, index: Int) throws -> HistoryReader.Page {
        try purgeExpired()
        return try historyReader.keyboardPage(kind: kind, index: index)
    }

    func hubHistory() throws -> [HubHistoryEntry] {
        database.lock()
        defer { database.unlock() }
        try purgeExpired()
        return try hubCache.publishedHistory()
    }

    func hubClip(_ id: UUID) throws -> Clip {
        try hubCache.publishedClip(id)
    }

    func existingHistoryIDs() throws -> Set<String> {
        Set(try database.query("SELECT id FROM clips") { SQLiteColumn.text($0, 0) })
    }

    func cacheHubClip(_ clip: Clip, entry: HubHistoryEntry, from hub: Peer) throws {
        try database.write {
            guard try devices.directPeers().contains(where: { $0.id == hub.id }) else { throw RelayFailure.unauthorized }
            guard clip.id == entry.id else { throw RelayFailure.invalid }
            try hubCache.cache(entry, from: hub) {
                try clip.validate()
                try StoredClip.insert(clip, source: hub.name, pinned: entry.pinned, key: clip.historyContentKey,
                                      origin: .received, into: database)
            }
        }
    }

    func applyHubHistory(_ history: [HubHistoryEntry], from hub: Peer) throws {
        try database.write {
            guard try devices.directPeers().contains(where: { $0.id == hub.id }) else { throw RelayFailure.unauthorized }
            try hubCache.apply(history, from: hub)
        }
    }

    func history(search: String = "") throws -> [Summary] {
        if !search.isEmpty { return try HistoryReader.search(at: databaseURL, for: search) }
        try purgeExpired()
        return try historyReader.all()
    }

    @concurrent static func searchHistory(in root: URL, for search: String) async throws -> [Summary] {
        try HistoryReader.search(at: root.appendingPathComponent(databaseFilename), for: search)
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
            if sendToPeers, try devices.peers().isEmpty { throw RelayFailure.unauthorized }
            var added = try self.phrases.importMissing(phrases)
            for (clip, source, pinned) in records {
                try clip.validate()
                let id = clip.id.uuidString
                if try StoredClip.containsMatchingID(for: clip, in: database) { continue }
                try StoredClip.insert(clip, source: source, pinned: pinned, key: clip.historyContentKey,
                                      origin: .archive, into: database)
                if sendToPeers { try deliveries.enqueueSharedCopies(id, allowExisting: false) }
                added += 1
            }
            try capacity.validateImport()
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
    func clip(_ id: String) throws -> Clip {
        guard let clip = try StoredClip.read(id, from: database) else { throw RelayFailure.invalid }
        return clip
    }

    func useClip(_ id: String, _ use: (Clip) throws -> Void) throws {
        try database.write {
            let clip = try self.clip(id)
            let burn = try database.query("SELECT MAX(burn) FROM clips WHERE content_key=(SELECT content_key FROM clips WHERE id=?) AND \(StoredClip.unexpired())", [.text(id)]) {
                sqlite3_column_int($0, 0) != 0
            }.first ?? false
            try use(clip)
            if burn {
                try removeMatchingClips(id)
            } else {
                try StoredClip.markRecent(id, in: database)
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

    func purgeExpired() throws {
        let hours = ClipRelayPreferences.historyRetentionHours
        let now = Date.now.timeIntervalSince1970
        let cutoff = now - Double(hours) * 3_600
        let condition = "expires <= CAST(? AS REAL)" + (hours > 0 ? " OR (pinned=0 AND captured <= CAST(? AS REAL))" : "")
        let args: [Value] = [.text(String(now))] + (hours > 0 ? [.text(String(cutoff))] : [])
        // Avoid taking the SQLite write lock during history reads when nothing has expired.
        guard try !database.query("SELECT 1 FROM clips WHERE " + condition + " LIMIT 1", args, { _ in () }).isEmpty else { return }
        try database.write {
            let ids = try database.query("SELECT id FROM clips WHERE " + condition, args) { SQLiteColumn.text($0, 0) }
            for id in ids { try removeClip(id) }
        }
    }

    func clearHistory() throws {
        try database.write {
            try deliveries.clearPending()
            try hubCache.clearLinks()
            try database.run("DELETE FROM clips")
        }
    }

    func clearReadCache() {
        historyReader.clearCache()
    }

    func pin(_ id: String) throws {
        try database.run("""
            UPDATE clips SET pinned=1-(SELECT history_pinned FROM clipboard_history
                WHERE content_key=(SELECT content_key FROM clips WHERE id=?))
            WHERE content_key=(SELECT content_key FROM clips WHERE id=?)
            AND \(StoredClip.unexpired())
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
        try hubCache.removeLinks(for: id)
        try deliveries.removePending(forClip: id)
    }
    func unpair(_ peer: Peer) throws {
        try database.write {
            try hubCache.removeAll(from: peer)
            try devices.removePairing(peer)
        }
    }
}
