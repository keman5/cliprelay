import Foundation
import SQLite3

enum DeliveryState: String {
    case pending, received, relayed
}

final class DeliveryQueue {
    private typealias Value = SQLiteConnection.Value
    private struct DeliveryKey: Hashable {
        let id: String
        let peer: String
    }

    private let database: SQLiteConnection
    private var sending: Set<DeliveryKey> = []
    private var pullLeases: [DeliveryKey: Date] = [:]

    init(database: SQLiteConnection) {
        self.database = database
    }

    // History maintenance uses these projections without splitting a database snapshot.
    static let usageColumns = """
        (SELECT COUNT(*) FROM pending)+(SELECT COUNT(*) FROM forward)+(SELECT COUNT(*) FROM receipt_outbox)
        +(SELECT COUNT(*) FROM share_send s WHERE NOT EXISTS (SELECT 1 FROM pending p WHERE p.id=s.id AND p.peer=s.peer)),
        (SELECT COALESCE(SUM(length(wire)),0) FROM pending)+(SELECT COALESCE(SUM(length(wire)),0) FROM forward)
        +(SELECT COALESCE(SUM(length(wire)),0) FROM receipt_outbox)
        """

    static let queuedClipIDs = """
        SELECT id FROM pending
        UNION ALL SELECT id FROM share_send
        UNION ALL SELECT clip FROM resend_events JOIN pending ON event=pending.id
        """

    func enqueueSharedCopies(_ id: String, allowExisting: Bool = true) throws {
        let insert = allowExisting ? "INSERT OR IGNORE" : "INSERT"
        try database.run("\(insert) INTO share_send SELECT ?, id FROM effective_peers", [.text(id)])
    }

    func prepareSharedCopy(_ id: String, from sender: Identity, to peer: Peer, maxBytes: Int = .max) throws -> Bool {
        try database.write {
            let size = try database.query("SELECT length(data) FROM clips JOIN share_send USING(id) WHERE id=? AND peer=?",
                                          [.text(id), .text(peer.id)]) { sqlite3_column_int64($0, 0) }.first
            guard let size, size <= maxBytes else { return false }
            guard let clip = try StoredClip.read(id, from: database) else { throw RelayFailure.invalid }
            try enqueue(id, to: peer, wire: clip.sealForDelivery(from: sender, to: peer))
            try completeSharedSend(id, to: peer)
            return true
        }
    }

    // Library calls this in the transaction that saves the clip and checks the recipients.
    func enqueueTargeted(_ clip: Clip, clipID: String, from sender: Identity, to peers: [Peer], resending: Bool) throws {
        var outgoing = clip
        outgoing.deviceOnly = true
        outgoing.date = .now
        for peer in peers {
            let previous = try deliveryEvent(clipID, to: peer)
            guard try pending(previous, peer: peer) == nil else { continue }
            if resending {
                // Each deliberate resend needs a unique receipt and relay object.
                outgoing.id = UUID()
            }
            let event = resending ? outgoing.id.uuidString : clipID
            try enqueue(event, to: peer, wire: outgoing.sealForDelivery(from: sender, to: peer))
            if resending {
                try database.run("INSERT OR REPLACE INTO resend_events VALUES(?,?,?)",
                                 [.text(clipID), .text(peer.id), .text(event)])
                try database.run("DELETE FROM delivery_receipts WHERE id=? AND peer=?", [.text(previous), .text(peer.id)])
                try completeSharedSend(clipID, to: peer)
            }
        }
    }

    func enqueueReceipt(_ receipt: TerminalReceipt, to peer: Peer, wire: Data) throws {
        try database.run("INSERT OR IGNORE INTO receipt_outbox VALUES(?,?,?,?)",
                         [.text(receipt.id.uuidString), .text(peer.id), .text(receipt.digest), .bytes(wire)])
    }

    func clearPending() throws {
        try database.run("DELETE FROM share_send")
        try database.run("DELETE FROM pending")
        try database.run("DELETE FROM forward")
        try database.run("DELETE FROM receipt_outbox")
    }

    func removePending(forClip id: String) throws {
        try database.run("DELETE FROM share_send WHERE id=?", [.text(id)])
        try database.run("DELETE FROM pending WHERE id=?", [.text(id)])
        try database.run("DELETE FROM forward WHERE id=?", [.text(id)])
    }

    func removePending(forPeer peer: Peer) throws {
        try database.run("DELETE FROM pending WHERE peer=?", [.text(peer.id)])
        try database.run("DELETE FROM forward WHERE origin=? OR peer=?", [.text(peer.id), .text(peer.id)])
        try database.run("DELETE FROM share_send WHERE peer=?", [.text(peer.id)])
        try database.run("DELETE FROM receipt_outbox WHERE peer=?", [.text(peer.id)])
    }

    func pruneUntrustedPeers() throws {
        try database.run("DELETE FROM pending WHERE peer NOT IN (SELECT id FROM effective_peers)")
        try database.run("DELETE FROM share_send WHERE peer NOT IN (SELECT id FROM effective_peers)")
        try database.run("DELETE FROM forward WHERE origin NOT IN (SELECT id FROM effective_peers) OR peer NOT IN (SELECT id FROM effective_peers)")
        try database.run("DELETE FROM receipt_outbox WHERE peer NOT IN (SELECT id FROM effective_peers)")
    }

    func sharedSends(_ peer: Peer) throws -> [String] {
        try database.query("SELECT id FROM share_send WHERE peer=? ORDER BY rowid LIMIT 30", [.text(peer.id)]) { SQLiteColumn.text($0, 0) }
    }
    private func completeSharedSend(_ id: String, to peer: Peer) throws {
        try database.run("DELETE FROM share_send WHERE id=? AND peer=?", [.text(id), .text(peer.id)])
    }

    private func enqueue(_ id: String, to peer: Peer, wire: Data) throws {
        try database.run("""
            INSERT OR IGNORE INTO pending
            SELECT ?, ?, ? WHERE EXISTS(SELECT 1 FROM effective_peers WHERE id=?)
            AND (SELECT COALESCE(SUM(length(wire)),0) FROM pending) + ? <= 100000000
            """, [.text(id), .text(peer.id), .bytes(wire), .text(peer.id), .text(String(wire.count))])
        guard try pending(id, peer: peer) != nil else { throw RelayFailure.storage }
    }

    func pending(_ id: String, peer: Peer) throws -> Data? {
        try database.query("SELECT wire FROM pending WHERE id=? AND peer=?", [.text(id), .text(peer.id)]) {
            SQLiteColumn.blob($0, 0)
        }.first
    }

    func pendingIDs(_ peer: Peer) throws -> [String] {
        try database.query("SELECT id FROM pending WHERE peer=? ORDER BY rowid LIMIT 30", [.text(peer.id)]) {
            SQLiteColumn.text($0, 0)
        }
    }

    func deliveryEvent(_ id: String, to peer: Peer) throws -> String {
        try database.query("SELECT event FROM resend_events WHERE clip=? AND peer=?", [.text(id), .text(peer.id)]) {
            SQLiteColumn.text($0, 0)
        }.first ?? id
    }
    func deliveryStates(_ id: String) throws -> [String: DeliveryState] {
        let rows = try database.query("""
            WITH events AS (
                SELECT peer, event FROM resend_events WHERE clip=?
                UNION ALL SELECT id, ? FROM effective_peers WHERE id NOT IN (SELECT peer FROM resend_events WHERE clip=?)
            )
            SELECT events.peer, state FROM events JOIN delivery_receipts d ON d.id=event AND d.peer=events.peer
            UNION ALL SELECT events.peer, 'pending' FROM events JOIN pending p ON p.id=event AND p.peer=events.peer
            UNION ALL SELECT events.peer, 'pending' FROM events JOIN share_send s ON s.id=event AND s.peer=events.peer
            """, [.text(id), .text(id), .text(id)]) {
                (SQLiteColumn.text($0, 0), DeliveryState(rawValue: SQLiteColumn.text($0, 1)) ?? .pending)
            }
        return Dictionary(rows, uniquingKeysWith: { $1 })
    }

    func cancelPendingDelivery(_ id: String, to peer: Peer) throws -> Bool {
        database.lock(); defer { database.unlock() }
        let event = try deliveryEvent(id, to: peer)
        let key = DeliveryKey(id: event, peer: peer.id)
        guard !sending.contains(key), !hasPullLease(key) else { return false }
        let args: [Value] = [.text(event), .text(peer.id)]
        return try database.write {
            let exists = try database.query("""
                SELECT 1 FROM pending WHERE id=? AND peer=?
                UNION ALL SELECT 1 FROM share_send WHERE id=? AND peer=?
                """, args + args) { _ in true }.first ?? false
            if exists {
                try database.run("INSERT OR IGNORE INTO private_clips SELECT id FROM clips WHERE id=?", [.text(id)])
                try database.run("DELETE FROM pending WHERE id=? AND peer=?", args)
                try completeSharedSend(event, to: peer)
            }
            return exists
        }
    }

    private func hasPullLease(_ key: DeliveryKey) -> Bool {
        pullLeases[key, default: .distantPast] > .now
    }

    func claimPending(_ id: String, to peer: Peer, forPull: Bool = false) throws -> Data? {
        database.lock(); defer { database.unlock() }
        let key = DeliveryKey(id: id, peer: peer.id)
        guard !sending.contains(key), !hasPullLease(key), let wire = try pending(id, peer: peer) else { return nil }
        if forPull {
            pullLeases = pullLeases.filter { $0.value > .now }
            // The requester allows eight seconds for the response before retrying.
            pullLeases[key] = .now.addingTimeInterval(8)
        } else {
            sending.insert(key)
        }
        return wire
    }

    func releasePending(_ id: String, to peer: Peer) {
        database.lock(); defer { database.unlock() }
        sending.remove(DeliveryKey(id: id, peer: peer.id))
    }

    func delivered(_ id: String, peer: Peer, state: DeliveryState = .received) throws {
        _ = try recordDelivery(id, peer: peer, state: state)
    }
    private func recordDelivery(_ id: String, peer: Peer, state: DeliveryState, terminalDigest: String? = nil) throws -> Bool {
        database.lock(); defer { database.unlock() }
        let key = DeliveryKey(id: id, peer: peer.id)
        let result: (changed: Bool, releaseLease: Bool) = try database.write {
            let args: [Value] = [.text(id), .text(peer.id)]
            // A fast recipient can respond before the origin finishes recording relay acceptance.
            if let terminalDigest, try pending(id, peer: peer).map(Codec.hash) != terminalDigest {
                try database.run("""
                    UPDATE delivery_receipts SET state='received' WHERE id=? AND peer=? AND state='relayed'
                    AND EXISTS(SELECT 1 FROM relay_delivery_digests
                               WHERE id=delivery_receipts.id AND peer=delivery_receipts.peer AND digest=?)
                    """, args + [.text(terminalDigest)])
                let changed = database.lastChanges != 0
                if changed { try database.run("DELETE FROM relay_delivery_digests WHERE id=? AND peer=?", args) }
                return (changed, false)
            }
            if state == .relayed, let wire = try pending(id, peer: peer) {
                try database.run("INSERT OR REPLACE INTO relay_delivery_digests VALUES(?,?,?)", args + [.text(Codec.hash(wire))])
            }
            try database.run("""
                INSERT INTO delivery_receipts SELECT id, peer, ? FROM pending WHERE id=? AND peer=?
                ON CONFLICT(id,peer) DO UPDATE SET state=excluded.state WHERE state <> 'received'
                """, [.text(state.rawValue)] + args)
            try database.run("UPDATE clips SET shared=1 WHERE id=? AND EXISTS(SELECT 1 FROM pending WHERE id=? AND peer=?)",
                    [.text(id)] + args)
            try database.run("""
                DELETE FROM share_send WHERE id=? AND peer=? AND EXISTS(SELECT 1 FROM pending WHERE id=? AND peer=?)
                """, args + args)
            try database.run("DELETE FROM pending WHERE id=? AND peer=?", args)
            if state == .received { try database.run("DELETE FROM relay_delivery_digests WHERE id=? AND peer=?", args) }
            return (true, true)
        }
        if result.releaseLease { pullLeases.removeValue(forKey: key) }
        return result.changed
    }
    func acceptTerminalReceipt(_ receipt: TerminalReceipt, from peer: Peer) throws -> Bool {
        try recordDelivery(receipt.clip.uuidString, peer: peer, state: .received, terminalDigest: receipt.digest)
    }
    func terminalReceipts(to peer: Peer) throws -> [(id: String, wire: Data)] {
        try database.query("SELECT id,wire FROM receipt_outbox WHERE peer=? ORDER BY rowid LIMIT 30", [.text(peer.id)]) {
            (SQLiteColumn.text($0, 0), SQLiteColumn.blob($0, 1))
        }
    }
    func removeTerminalReceipt(_ id: String, to peer: Peer) throws {
        try database.run("DELETE FROM receipt_outbox WHERE id=? AND peer=?", [.text(id), .text(peer.id)])
    }
    func stageForward(_ id: String, origin: String, peer: String, wire: Data) throws {
        database.lock()
        defer { database.unlock() }
        let key: [Value] = [.text(id), .text(origin), .text(peer)]
        try database.run("""
            INSERT OR IGNORE INTO forward SELECT ?,?,?,?
            WHERE (SELECT COUNT(*) FROM effective_peers WHERE id IN (?,?))=2
            AND (SELECT COALESCE(SUM(length(wire)),0) FROM forward)+? <= 60000000
            """, key + [.bytes(wire), .text(origin), .text(peer), .text(String(wire.count))])
        guard try database.query("SELECT wire FROM forward WHERE id=? AND origin=? AND peer=?", key, {
            SQLiteColumn.blob($0, 0)
        }).first == wire else { throw RelayFailure.storage }
    }
    func forwards(to peer: Peer) throws -> [(id: String, origin: String)] {
        try database.query("SELECT id,origin FROM forward WHERE peer=? ORDER BY rowid LIMIT 30", [.text(peer.id)]) {
            (SQLiteColumn.text($0, 0), SQLiteColumn.text($0, 1))
        }
    }
    func forward(_ id: String, origin: String, to peer: Peer) throws -> Data? {
        try database.query("SELECT wire FROM forward WHERE id=? AND origin=? AND peer=?", [.text(id), .text(origin), .text(peer.id)]) {
            SQLiteColumn.blob($0, 0)
        }.first
    }
    func forwarded(_ id: String, origin: String, to peer: Peer) throws {
        try database.run("DELETE FROM forward WHERE id=? AND origin=? AND peer=?", [.text(id), .text(origin), .text(peer.id)])
    }
}
