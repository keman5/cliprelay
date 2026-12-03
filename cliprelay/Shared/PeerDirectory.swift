import Foundation
import SQLite3

final class PeerDirectory {
    private let database: SQLiteConnection
    private let deliveries: DeliveryQueue

    init(database: SQLiteConnection, deliveries: DeliveryQueue) {
        self.database = database
        self.deliveries = deliveries
    }

    func pairingDate(_ peer: Peer) throws -> Date? {
        try database.query("SELECT date FROM pairing_dates WHERE peer=?", [.text(peer.id)]) {
            Date(timeIntervalSince1970: sqlite3_column_double($0, 0))
        }.first
    }

    func pair(_ peer: Peer, address: String? = nil) throws {
        let sql = "INSERT OR REPLACE INTO peers VALUES(?,?)"
        let values: [SQLiteConnection.Value] = [.text(peer.id), .bytes(try Codec.pack(peer))]
        guard let address else {
            try database.run(sql, values)
            return
        }
        try database.write {
            try database.run(sql, values)
            try setLANAddress(address, peer: peer)
        }
    }

    func hasPeers() throws -> Bool {
        try !database.query("SELECT 1 FROM effective_peers LIMIT 1") { _ in true }.isEmpty
    }

    func peers() throws -> [Peer] {
        try database.query("SELECT card FROM effective_peers") { try Codec.read(Peer.self, SQLiteColumn.blob($0, 0)) }
    }

    func directPeers() throws -> [Peer] {
        try database.query("SELECT card FROM peers ORDER BY id") { try Codec.read(Peer.self, SQLiteColumn.blob($0, 0)) }
    }

    func isDirectlyPaired(_ id: String) throws -> Bool {
        try !database.query("SELECT 1 FROM peers WHERE id=?", [.text(id)]) { _ in true }.isEmpty
    }

    func trustedDirectoryDevices() throws -> [Peer] {
        try database.query("SELECT card FROM peers JOIN trusted_directory_devices ON owner=id ORDER BY id") {
            try Codec.read(Peer.self, SQLiteColumn.blob($0, 0))
        }
    }

    func setDirectoryTrust(_ trusted: Bool, for owner: String) throws {
        try database.write {
            if trusted {
                guard try isDirectlyPaired(owner) else { throw RelayFailure.unauthorized }
                try database.run("INSERT OR IGNORE INTO trusted_directory_devices VALUES(?)", [.text(owner)])
            } else {
                try removeDirectoryTrust(from: owner)
                try deliveries.pruneUntrustedPeers()
            }
        }
    }

    func publishedDirectory(_ nonce: UUID, requester: String) throws -> MemberDirectory {
        let rows = try database.query("""
            SELECT value,card FROM directory_revision CROSS JOIN peers
            WHERE EXISTS(SELECT 1 FROM peers WHERE id=?) ORDER BY id LIMIT ?
            """, [.text(requester), .text(String(MemberDirectory.maximumMembers + 1))]) {
                (sqlite3_column_int64($0, 0), SQLiteColumn.blob($0, 1))
            }
        guard let revision = rows.first?.0, rows.count <= MemberDirectory.maximumMembers else { throw RelayFailure.unavailable }
        return MemberDirectory(nonce: nonce, revision: revision, members: try rows.map { try Codec.read(Peer.self, $0.1) })
    }

    func applyDirectory(_ update: MemberDirectory, from owner: Peer, selfID: String) throws {
        let members = update.members
        guard update.revision >= 0, members.count <= MemberDirectory.maximumMembers, members.contains(where: { $0.id == selfID }),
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

    // Library removes cached hub history in the same write transaction.
    func removePairing(_ peer: Peer) throws {
        let wasDirectory = try trustedDirectoryDevices().contains { $0.id == peer.id }
        try database.run("DELETE FROM peers WHERE id=?", [.text(peer.id)])
        try database.run("DELETE FROM lan_addresses WHERE peer=?", [.text(peer.id)])
        if wasDirectory {
            try removeDirectoryTrust(from: peer.id)
            try deliveries.pruneUntrustedPeers()
        }
        try deliveries.removePending(forPeer: peer)
    }

    func lanAddress(_ peer: Peer) throws -> String {
        try database.query("SELECT address FROM lan_addresses WHERE peer=?", [.text(peer.id)]) { SQLiteColumn.text($0, 0) }.first ?? ""
    }

    func setLANAddress(_ value: String, peer: Peer) throws {
        guard try peers().contains(peer) else { throw RelayFailure.unauthorized }
        try database.run("INSERT OR REPLACE INTO lan_addresses VALUES(?,?)", [.text(peer.id), .text(value)])
    }
}
