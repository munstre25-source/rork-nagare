import Foundation
import CoreGraphics
import SQLite3

@MainActor
enum StudyReference {
    struct Glyph {
        let strokes: [[CGPoint]]
        let onReadings: [String]
        let kunReadings: [String]
    }

    struct Accent: Hashable {
        let reading: String
        let drop: Int
    }

    private static var lastGlyph: (character: String, value: Glyph?)?

    private static let database: OpaquePointer? = {
        guard let url = Bundle.main.url(forResource: "StudyReference", withExtension: "sqlite") else { return nil }
        var database: OpaquePointer?
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            if let database { sqlite3_close(database) }
            return nil
        }
        return database
    }()

    static func glyph(_ character: String) -> Glyph? {
        if let lastGlyph, lastGlyph.character == character { return lastGlyph.value }
        let value = query("SELECT strokes, on_readings, kun_readings FROM glyph WHERE character = ?", key: character) { row in
            let blob = sqlite3_column_blob(row, 0)
            let count = Int(sqlite3_column_bytes(row, 0))
            let strokes = blob.map { decodeStrokes(Data(bytes: $0, count: count)) } ?? []
            let on = text(row, 1).split(separator: "\t").map(String.init)
            let kun = text(row, 2).split(separator: "\t").map(String.init)
            return Glyph(strokes: strokes, onReadings: on, kunReadings: kun)
        }.first
        lastGlyph = (character, value)
        return value
    }

    static func accents(word: String, readings: [String]) -> [Accent] {
        let knownReadings = Set(readings.filter { !$0.isEmpty }.map {
            JapaneseText.hiragana($0.precomposedStringWithCompatibilityMapping)
        })
        let patterns = query("SELECT reading, drop_at FROM pitch WHERE word = ? ORDER BY reading, drop_at",
                             key: word.precomposedStringWithCompatibilityMapping) { row in
            Accent(reading: text(row, 0), drop: Int(sqlite3_column_int(row, 1)))
        }
        return patterns.filter { knownReadings.isEmpty || knownReadings.contains($0.reading) }
    }

    private static func query<T>(_ sql: String, key: String, read: (OpaquePointer) -> T) -> [T] {
        guard let database else { return [] }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return [] }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK else { return [] }
        var result: [T] = []
        while sqlite3_step(statement) == SQLITE_ROW { result.append(read(statement)) }
        return result
    }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(row, column).map { String(cString: $0) } ?? ""
    }

    private static func decodeStrokes(_ data: Data) -> [[CGPoint]] {
        var offset = 0
        var result: [[CGPoint]] = []
        while offset + 2 <= data.count {
            let length = Int(data[offset]) + (Int(data[offset + 1]) << 8)
            offset += 2
            guard length >= 4, length.isMultiple(of: 2), offset + length <= data.count else { return [] }
            result.append(stride(from: offset, to: offset + length, by: 2).map {
                CGPoint(x: CGFloat(data[$0]) / 218, y: CGFloat(data[$0 + 1]) / 218)
            })
            offset += length
        }
        return result
    }
}
