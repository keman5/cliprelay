import Foundation
import SQLite3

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

struct PhraseStore {
    static let capacity = 1_000
    let database: SQLiteConnection

    func count() throws -> Int {
        try database.query("SELECT COUNT(*) FROM phrases") { Int(sqlite3_column_int64($0, 0)) }.first ?? 0
    }

    func list(offset: Int = 0, limit: Int = 30, code: String = "") throws -> [SavedPhrase] {
        try database.query("""
            SELECT id,body,code,folder FROM phrases WHERE ?='' OR code=?
            ORDER BY rank DESC,id LIMIT CAST(? AS INTEGER) OFFSET CAST(? AS INTEGER)
            """, [.text(code), .text(code), .text(String(limit)), .text(String(offset))]) { row in
            guard let id = UUID(uuidString: SQLiteColumn.text(row, 0)) else { throw RelayFailure.storage }
            return SavedPhrase(id: id, text: SQLiteColumn.text(row, 1), code: SQLiteColumn.text(row, 2),
                               folder: SQLiteColumn.text(row, 3))
        }
    }

    func save(_ phrase: SavedPhrase) throws {
        try phrase.validate()
        let id = phrase.id.uuidString
        let saved = try database.query("""
            INSERT INTO phrases(id,body,code,folder,rank) SELECT ?,?,?,?,COALESCE(MAX(rank),0)+1 FROM phrases
            HAVING COUNT(*)<\(Self.capacity) OR EXISTS(SELECT 1 FROM phrases WHERE id=?)
            ON CONFLICT(id) DO UPDATE SET body=excluded.body,code=excluded.code,folder=excluded.folder
            RETURNING id
            """, [.text(id), .text(phrase.text), .text(phrase.code), .text(phrase.folder), .text(id)]) { _ in true }
        guard saved.first == true else { throw RelayFailure.storage }
    }

    func moveToFirst(_ id: UUID) throws {
        try database.run("UPDATE phrases SET rank=(SELECT MAX(rank)+1 FROM phrases) WHERE id=?", [.text(id.uuidString)])
    }
    func delete(_ id: UUID) throws { try database.run("DELETE FROM phrases WHERE id=?", [.text(id.uuidString)]) }

    func page(index: Int, pageSize: Int) throws -> (count: Int, index: Int, rows: [SavedPhrase]) {
        guard pageSize > 0 else { throw RelayFailure.invalid }
        return try database.readSnapshot {
            let count = try count()
            let index = min(max(0, index), max(0, (count - 1) / pageSize))
            return try (count, index, list(offset: index * pageSize, limit: pageSize))
        }
    }

    // Called by Library within the transaction that applies the rest of the archive.
    func importMissing(_ phrases: [SavedPhrase]) throws -> Int {
        var added = 0
        for phrase in phrases {
            if try exists(phrase.id) { continue }
            try save(phrase)
            added += 1
        }
        return added
    }

    private func exists(_ id: UUID) throws -> Bool {
        try database.query("SELECT 1 FROM phrases WHERE id=?", [.text(id.uuidString)]) { _ in true }.first == true
    }
}
