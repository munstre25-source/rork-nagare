import Foundation
import SQLite3
import ZIPFoundation
import libzstd

nonisolated enum VocabularyImport {
    static let maxWords = 10_000
    private static let maxDatabaseBytes = 160 * 1024 * 1024
    private static let maxTextBytes = 12 * 1024 * 1024

    struct Word: Sendable, Hashable {
        let surface: String
        var reading = ""
        var meaning = ""
        var sentence = ""
    }

    enum Failure: LocalizedError {
        case unsupported, unreadable, tooLarge, empty, invalidCSV

        var errorDescription: String? {
            switch self {
            case .unsupported: "Choose a text list, CSV, TSV, or Anki .apkg file."
            case .unreadable: "This file could not be read. Check the export and try again."
            case .tooLarge: "Import up to \(maxWords.formatted()) words at a time from a smaller export."
            case .empty: "No Japanese headwords were found in this import."
            case .invalidCSV: "The file has an unterminated quoted field."
            }
        }
    }

    static func load(_ url: URL) throws -> [Word] {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let result: [Word]
        switch url.pathExtension.lowercased() {
        case "apkg":
            guard bytes <= maxDatabaseBytes else { throw Failure.tooLarge }
            result = try ankiWords(url)
        case "csv", "tsv", "txt":
            guard bytes <= maxTextBytes else { throw Failure.tooLarge }
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
                throw Failure.unreadable
            }
            result = try words(from: text, csv: url.pathExtension.lowercased() == "csv")
        default:
            throw Failure.unsupported
        }
        guard !result.isEmpty else { throw Failure.empty }
        return result
    }

    static func words(from text: String, csv: Bool = false) throws -> [Word] {
        guard text.utf8.count <= maxTextBytes else { throw Failure.tooLarge }
        let text = text.first == "\u{FEFF}" ? String(text.dropFirst()) : text
        let delimiter: Character = csv ? "," : "\t"
        let rows = try tabularRows(text, delimiter: delimiter)
        let header = rows.first?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() } ?? []
        let surfaceColumn = column(in: header, aliases: ["word", "japanese", "headword", "surface", "front", "expression", "term", "日本語", "単語"])
        let readingColumn = column(in: header, aliases: ["reading", "kana", "furigana", "読み"])
        let meaningColumn = column(in: header, aliases: ["meaning", "gloss", "definition", "definitions", "english", "back", "translation", "意味"])
        let sentenceColumn = column(in: header, aliases: ["sentence", "context", "example", "例文"])
        let imported = (surfaceColumn == nil ? rows[...] : rows.dropFirst()).compactMap { fields -> Word? in
            let surface = fields[safe: surfaceColumn ?? 0] ?? ""
            let reading = readingColumn.flatMap { fields[safe: $0] } ?? ""
            let meaning = meaningColumn.flatMap { fields[safe: $0] } ?? (surfaceColumn == nil ? fields[safe: 1] ?? "" : "")
            let sentence = sentenceColumn.flatMap { fields[safe: $0] } ?? ""
            return makeWord(surface: surface, reading: reading, meaning: meaning, sentence: sentence)
        }
        return unique(imported)
    }

    private static func column(in header: [String], aliases: Set<String>) -> Int? {
        header.firstIndex(where: aliases.contains)
    }

    private static func tabularRows(_ text: String, delimiter: Character) throws -> [[String]] {
        var result: [[String]] = []
        var row: [String] = []
        var field = ""
        var quoted = false
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            text.formIndex(after: &index)
            if character == "\"" && (quoted || field.isEmpty) {
                if quoted && index < text.endIndex && text[index] == "\"" {
                    field.append(character)
                    text.formIndex(after: &index)
                } else {
                    quoted.toggle()
                }
            } else if !quoted && character == delimiter {
                row.append(field)
                field = ""
            } else if !quoted && character.isNewline {
                row.append(field)
                if row.contains(where: { !$0.isEmpty }) && !row[0].hasPrefix("#") { result.append(row) }
                guard result.count <= maxWords + 1 else { throw Failure.tooLarge }
                row = []
                field = ""
            } else {
                field.append(character)
            }
        }
        guard !quoted else { throw Failure.invalidCSV }
        if !field.isEmpty || !row.isEmpty {
            row.append(field)
            if !row[0].hasPrefix("#") { result.append(row) }
        }
        guard result.count <= maxWords + 1 else { throw Failure.tooLarge }
        return result
    }

    private static func makeWord(surface: String, reading: String, meaning: String, sentence: String = "") -> Word? {
        let word = clean(surface)
            .replacingOccurrences(of: #"\[[ぁ-ゖァ-ヺー]+\]"#, with: "", options: .regularExpression)
            .precomposedStringWithCompatibilityMapping
        guard word.count <= 80, hasJapanese(word) else { return nil }
        return Word(surface: word, reading: String(clean(reading).prefix(200)),
                    meaning: String(clean(meaning).prefix(3_000)), sentence: String(clean(sentence).prefix(1_000)))
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: #"(?i)<(?:br|/div|/p)\s*/?>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"<[^>]*>|\[sound:[^\]]*\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func hasJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { JapaneseText.isKana($0) || JapaneseText.isKanji($0) }
    }

    private static func unique(_ words: [Word]) -> [Word] {
        var seen: Set<String> = []
        return words.filter { seen.insert($0.surface + "\u{1F}" + JapaneseText.hiragana($0.reading)).inserted }
    }

    private static func ankiWords(_ url: URL) throws -> [Word] {
        let archive = try Archive(url: url, accessMode: .read)
        let modern = archive["collection.anki21b"]
        guard let entry = modern ?? archive["collection.anki21"] ?? archive["collection.anki2"],
              entry.type == .file else { throw Failure.unreadable }
        guard entry.uncompressedSize <= UInt64(maxDatabaseBytes) else { throw Failure.tooLarge }
        let scratch = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let database = scratch.appending(path: "collection.sqlite")
        if modern != nil {
            let compressed = scratch.appending(path: "collection.zst")
            _ = try archive.extract(entry, to: compressed)
            try decompressZstd(compressed, to: database)
        } else {
            _ = try archive.extract(entry, to: database)
        }

        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              let connection else { throw Failure.unreadable }
        sqlite3_exec(connection, "PRAGMA trusted_schema=OFF", nil, nil, nil)
        _ = sqlite3_limit(connection, SQLITE_LIMIT_LENGTH, 1_024 * 1_024)
        let query = "SELECT flds FROM notes WHERE EXISTS (SELECT 1 FROM sqlite_schema WHERE name='notes' AND type='table') LIMIT \(maxWords + 1)"
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(connection, query, -1, &statement, nil) == SQLITE_OK,
              let statement else { throw Failure.unreadable }
        var result: [Word] = []
        var rawCount = 0
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            rawCount += 1
            guard rawCount <= maxWords else { throw Failure.tooLarge }
            if let field = sqlite3_column_text(statement, 0) {
                let fields = String(cString: field).components(separatedBy: "\u{1F}").map(clean)
                if let japaneseIndex = fields.firstIndex(where: hasJapanese) {
                    let remainder = fields.enumerated().filter { $0.offset != japaneseIndex }.map(\.element)
                    let reading = remainder.first { value in
                        !value.isEmpty && value.unicodeScalars.allSatisfy { JapaneseText.isKana($0) || $0 == "ー" }
                    } ?? ""
                    let meaning = remainder.first { !$0.isEmpty && !hasJapanese($0) } ?? ""
                    if let word = makeWord(surface: fields[japaneseIndex], reading: reading, meaning: meaning) {
                        result.append(word)
                    }
                }
            }
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw Failure.unreadable }
        return unique(result)
    }

    private static func decompressZstd(_ source: URL, to destination: URL) throws {
        guard let stream = ZSTD_createDCtx() else { throw Failure.unreadable }
        defer { ZSTD_freeDCtx(stream) }
        let parameter = ZSTD_DCtx_setParameter(stream, ZSTD_d_windowLogMax, 27)
        guard ZSTD_isError(parameter) == 0 else { throw Failure.unreadable }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw Failure.unreadable }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var chunk = Data(count: 128 * 1024)
        var written = 0
        var remaining = 1
        while let bytes = try input.read(upToCount: 128 * 1024), !bytes.isEmpty {
            try bytes.withUnsafeBytes { (sourceBytes: UnsafeRawBufferPointer) in
                var inBuffer = ZSTD_inBuffer(src: sourceBytes.baseAddress, size: sourceBytes.count, pos: 0)
                while inBuffer.pos < inBuffer.size {
                    let previous = inBuffer.pos
                    let count = chunk.withUnsafeMutableBytes { (targetBytes: UnsafeMutableRawBufferPointer) in
                        var outBuffer = ZSTD_outBuffer(dst: targetBytes.baseAddress, size: targetBytes.count, pos: 0)
                        remaining = ZSTD_decompressStream(stream, &outBuffer, &inBuffer)
                        return outBuffer.pos
                    }
                    guard ZSTD_isError(remaining) == 0, count > 0 || inBuffer.pos > previous else {
                        throw Failure.unreadable
                    }
                    written += count
                    guard written <= maxDatabaseBytes else { throw Failure.tooLarge }
                    if count > 0 { try output.write(contentsOf: chunk.prefix(count)) }
                }
            }
        }
        guard remaining == 0, written > 0 else { throw Failure.unreadable }
    }
}
