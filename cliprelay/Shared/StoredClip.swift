import Foundation

enum StoredClip {
    static let columns = "data,source_device"
    static let unexpired = "(expires IS NULL OR expires > unixepoch())"

    static func read(_ id: String, from database: SQLiteConnection) throws -> Clip? {
        try database.query("SELECT \(columns) FROM clips WHERE id=? AND \(unexpired)",
                           [.text(id)], decode).first
    }

    static func decode(_ statement: OpaquePointer) throws -> Clip {
        var clip = try Codec.read(Clip.self, SQLiteColumn.blob(statement, 0))
        clip.sourceDevice = SQLiteColumn.optionalText(statement, 1) ?? clip.sourceDevice
        return clip
    }
}
