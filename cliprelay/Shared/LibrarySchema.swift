import Foundation
import SQLite3

enum LibrarySchema {
    private static let currentVersion: Int32 = 9

    static func prepare(_ database: SQLiteConnection, migratePhrase: (SavedPhrase) throws -> Void) throws {
        try database.executeScript("""
            PRAGMA journal_mode=WAL;
            CREATE TABLE IF NOT EXISTS clips(id TEXT PRIMARY KEY, name TEXT, kind TEXT, source TEXT, pinned INTEGER DEFAULT 0, data BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS peers(id TEXT PRIMARY KEY, card BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS pending(id TEXT,peer TEXT,wire BLOB NOT NULL,PRIMARY KEY(id,peer));
            CREATE TABLE IF NOT EXISTS forward(id TEXT, origin TEXT, peer TEXT, wire BLOB NOT NULL, PRIMARY KEY(id,origin,peer));
            """)
        try database.run("CREATE TABLE IF NOT EXISTS share_send(id TEXT, peer TEXT, PRIMARY KEY(id, peer))")
        try database.run("CREATE TABLE IF NOT EXISTS private_clips(id TEXT PRIMARY KEY)")
        try database.run("CREATE TABLE IF NOT EXISTS delivery_receipts(id TEXT, peer TEXT, state TEXT NOT NULL, PRIMARY KEY(id,peer))")
        try database.run("CREATE TABLE IF NOT EXISTS relay_delivery_digests(id TEXT, peer TEXT, digest TEXT NOT NULL, PRIMARY KEY(id,peer))")
        try database.run("CREATE TABLE IF NOT EXISTS receipt_outbox(id TEXT PRIMARY KEY, peer TEXT, digest TEXT, wire BLOB NOT NULL, UNIQUE(peer,digest))")
        try database.run("CREATE TABLE IF NOT EXISTS resend_events(clip TEXT, peer TEXT, event TEXT UNIQUE NOT NULL, PRIMARY KEY(clip,peer))")
        try database.run("""
            CREATE TRIGGER IF NOT EXISTS clear_resend_events AFTER DELETE ON clips BEGIN
                DELETE FROM pending WHERE id IN (SELECT event FROM resend_events WHERE clip=OLD.id);
                DELETE FROM delivery_receipts WHERE id IN (SELECT event FROM resend_events WHERE clip=OLD.id);
                DELETE FROM resend_events WHERE clip=OLD.id;
            END
            """)
        try database.run("""
            CREATE TRIGGER IF NOT EXISTS clear_relay_digest AFTER DELETE ON delivery_receipts BEGIN
                DELETE FROM relay_delivery_digests WHERE id=OLD.id AND peer=OLD.peer;
            END
            """)
        try database.run("""
            CREATE TRIGGER IF NOT EXISTS clear_clip_delivery AFTER DELETE ON clips BEGIN
                DELETE FROM private_clips WHERE id=OLD.id;
                DELETE FROM delivery_receipts WHERE id=OLD.id;
            END
            """)
        try database.run("CREATE TABLE IF NOT EXISTS hub_history(hub TEXT, id TEXT, position INTEGER NOT NULL, PRIMARY KEY(hub,id))")
        try database.run("CREATE INDEX IF NOT EXISTS hub_history_items ON hub_history(id,position)")
        try database.run("CREATE TABLE IF NOT EXISTS pairing_dates(peer TEXT PRIMARY KEY, date REAL NOT NULL)")
        try database.run("CREATE TRIGGER IF NOT EXISTS save_pairing_date AFTER INSERT ON peers BEGIN INSERT OR IGNORE INTO pairing_dates VALUES(NEW.id, unixepoch()); END")
        try database.run("CREATE TRIGGER IF NOT EXISTS remove_pairing_date AFTER DELETE ON peers BEGIN DELETE FROM pairing_dates WHERE peer=OLD.id; END")
        try database.run("CREATE TABLE IF NOT EXISTS lan_addresses(peer TEXT PRIMARY KEY,address TEXT NOT NULL)")
        try database.run("CREATE TABLE IF NOT EXISTS phrases(id TEXT PRIMARY KEY, body TEXT NOT NULL, code TEXT NOT NULL, folder TEXT NOT NULL, rank INTEGER NOT NULL)")
        try database.executeScript("""
            CREATE TABLE IF NOT EXISTS directory_revision(value INTEGER NOT NULL);
            INSERT INTO directory_revision SELECT 0 WHERE NOT EXISTS (SELECT 1 FROM directory_revision);
            CREATE TRIGGER IF NOT EXISTS directory_insert AFTER INSERT ON peers BEGIN UPDATE directory_revision SET value=value+1; END;
            CREATE TRIGGER IF NOT EXISTS directory_delete AFTER DELETE ON peers BEGIN UPDATE directory_revision SET value=value+1; END;
            CREATE TABLE IF NOT EXISTS directory_state(owner TEXT PRIMARY KEY, revision INTEGER NOT NULL, digest TEXT NOT NULL);
            """)
        guard try version(of: database) < currentVersion else { return }
        try database.write {
            // Another app or extension can migrate while this connection waits for the writer lock.
            let installed = try version(of: database)
            guard installed < currentVersion else { return }
            for fromVersion in installed..<currentVersion {
                switch fromVersion {
                case 0:
                    let old = try database.query("SELECT id FROM clips WHERE pinned=1 AND kind IN ('Text','Rich text') AND length(data)<65536 ORDER BY rowid DESC LIMIT 1000") { SQLiteColumn.text($0,0) }
                    for id in old.reversed() {
                        if let text = try readClip(id, from: database).text {
                            try migratePhrase(SavedPhrase(text: text))
                        }
                    }
                case 1:
                    try database.run("ALTER TABLE clips ADD COLUMN content_key TEXT")
                    try updateContentKeys(database)
                    try database.run("CREATE INDEX clips_content_key ON clips(content_key)")
                case 2:
                    try database.run("ALTER TABLE clips ADD COLUMN captured REAL")
                    try database.run("ALTER TABLE clips ADD COLUMN uti TEXT")
                    try database.run("ALTER TABLE clips ADD COLUMN burn INTEGER NOT NULL DEFAULT 0")
                    try database.run("ALTER TABLE clips ADD COLUMN expires REAL")
                    try database.run("ALTER TABLE clips ADD COLUMN expiry_seconds REAL")
                    try database.run("ALTER TABLE clips ADD COLUMN shared INTEGER NOT NULL DEFAULT 1")
                    let ids = try database.query("SELECT id FROM clips") { SQLiteColumn.text($0, 0) }
                    for id in ids {
                        let clip = try readClip(id, from: database)
                        try database.run("UPDATE clips SET captured=CAST(? AS REAL), uti=? WHERE id=?",
                                [.text(String(clip.date.timeIntervalSince1970)), .text(clip.type), .text(id)])
                    }
                    try database.run("CREATE INDEX clips_expires ON clips(expires) WHERE expires IS NOT NULL")
                case 3:
                    try database.run("ALTER TABLE clips ADD COLUMN received INTEGER")
                case 4:
                    try database.run("ALTER TABLE clips ADD COLUMN last_copied REAL")
                case 5:
                    try updateContentKeys(database)
                    // Keep event IDs available for delivery and hub cache bookkeeping.
                    try database.run("""
                        CREATE VIEW clipboard_history AS
                        SELECT clips.*, clips.rowid AS history_rowid, ranked.history_pinned, ranked.history_burn
                        FROM (
                            SELECT rowid,
                                   ROW_NUMBER() OVER (content ORDER BY captured DESC, rowid DESC) AS copy_rank,
                                   MAX(pinned) OVER (content) AS history_pinned,
                                   MAX(burn) OVER (content) AS history_burn
                            FROM clips WHERE expires IS NULL OR expires > unixepoch()
                            WINDOW content AS (PARTITION BY content_key)
                        ) AS ranked JOIN clips ON clips.rowid=ranked.rowid
                        WHERE ranked.copy_rank=1
                        """)
                case 6:
                    try database.run("CREATE TABLE IF NOT EXISTS directory_settings(slot INTEGER PRIMARY KEY, owner TEXT NOT NULL)")
                    try database.run("CREATE TABLE IF NOT EXISTS directory_members(id TEXT PRIMARY KEY, card BLOB NOT NULL, expires INTEGER NOT NULL)")
                    try database.run("CREATE TABLE trusted_directory_devices(owner TEXT PRIMARY KEY NOT NULL)")
                    try database.run("""
                        INSERT INTO trusted_directory_devices
                        SELECT DISTINCT owner FROM directory_settings JOIN peers ON peers.id=owner
                        """)
                    try database.run("DROP VIEW IF EXISTS effective_peers")
                    try database.run("ALTER TABLE directory_members RENAME TO legacy_directory_members")
                    try database.run("""
                        CREATE TABLE directory_members(
                            owner TEXT NOT NULL, id TEXT NOT NULL, card BLOB NOT NULL, expires INTEGER NOT NULL,
                            PRIMARY KEY(owner,id)
                        )
                        """)
                    try database.run("""
                        INSERT INTO directory_members
                        SELECT t.owner,m.id,m.card,m.expires FROM legacy_directory_members m
                        CROSS JOIN trusted_directory_devices t
                        """)
                    try database.run("DROP TABLE legacy_directory_members")
                    try database.run("DROP TABLE directory_settings")
                    try database.run("""
                        CREATE VIEW effective_peers AS
                        SELECT id,card FROM peers
                        UNION ALL
                        SELECT id,card FROM (
                            SELECT m.id,m.card,ROW_NUMBER() OVER (
                                PARTITION BY m.id ORDER BY m.expires DESC,m.owner
                            ) AS member_rank
                            FROM directory_members m
                            JOIN trusted_directory_devices t ON t.owner=m.owner
                            JOIN peers p ON p.id=m.owner
                            WHERE m.expires>unixepoch() AND m.id NOT IN (SELECT id FROM peers)
                        ) WHERE member_rank=1
                        """)
                case 7:
                    try database.run("ALTER TABLE clips ADD COLUMN source_device TEXT")
                case 8:
                    // Version 8 inferred a device for old local rows without recording it in the clip.
                    struct StoredOrigin: Decodable { let sourceDevice: String? }
                    let inferredIDs = try database.query("""
                        SELECT id,data FROM clips WHERE received=0 AND source_device IS NOT NULL
                        """) { row -> String? in
                        let origin = try? Codec.read(StoredOrigin.self, SQLiteColumn.blob(row, 1))
                        return origin?.sourceDevice == nil ? SQLiteColumn.text(row, 0) : nil
                    }.compactMap { $0 }
                    for id in inferredIDs {
                        try database.run("UPDATE clips SET source_device=NULL WHERE id=?", [.text(id)])
                    }
                default:
                    throw RelayFailure.storage
                }
                try database.run("PRAGMA user_version=\(fromVersion + 1)")
            }
        }
    }

    private static func updateContentKeys(_ database: SQLiteConnection) throws {
        let ids = try database.query("SELECT id FROM clips") { SQLiteColumn.text($0, 0) }
        for id in ids {
            let key = try readClip(id, from: database).historyContentKey
            try database.run("UPDATE clips SET content_key=? WHERE id=?", [.text(key), .text(id)])
        }
    }

    private static func readClip(_ id: String, from database: SQLiteConnection) throws -> Clip {
        let data = try database.query("SELECT data FROM clips WHERE id=?", [.text(id)]) {
            SQLiteColumn.blob($0, 0)
        }.first
        guard let data else { throw RelayFailure.invalid }
        return try Codec.read(Clip.self, data)
    }

    private static func version(of database: SQLiteConnection) throws -> Int32 {
        try database.query("PRAGMA user_version") { sqlite3_column_int($0, 0) }.first ?? 0
    }
}
