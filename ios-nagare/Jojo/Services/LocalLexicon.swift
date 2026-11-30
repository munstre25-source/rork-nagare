import Foundation
import SQLite3

/// Bundled local dictionary, checked synchronously before any network call.
nonisolated struct LocalLexicon: Sendable {
    let entries: [String: DictionaryEntry]
    private let englishIndexURL: URL?
    private let englishNameIndexURL: URL?

    static let empty = LocalLexicon(entries: [:])

    init(entries: [String: DictionaryEntry], englishIndexURL: URL? = nil, englishNameIndexURL: URL? = nil) {
        self.entries = entries
        self.englishIndexURL = englishIndexURL
        self.englishNameIndexURL = englishNameIndexURL
    }

    func entry(for surface: String) -> DictionaryEntry? {
        let normalized = surface.precomposedStringWithCompatibilityMapping
        for key in [surface, normalized, JapaneseText.hiragana(normalized)] {
            if let entry = entries[key],
               !WordExplanation.meaningfulDefinitions(entry.definitions).isEmpty
                || !WordExplanation.meaningfulDefinitions(entry.jaDefinitions).isEmpty {
                return entry
            }
        }
        return nil
    }

    /// Prefer the transcript's base form. If it is absent, resolve common inflections
    /// against real dictionary entries; never assign a meaning by a suffix alone.
    private func entry(for token: Token) -> DictionaryEntry? {
        entry(for: token) { spelling, _ in entry(for: spelling) }
    }

    private func entry(for token: Token, lookup: (String, String?) -> DictionaryEntry?) -> DictionaryEntry? {
        if let exact = lookup(token.surface, token.reading) { return exact }
        if let base = token.baseForm, let exact = lookup(base, token.baseReading) { return exact }
        let pos = token.pos.lowercased()
        let isVerb = pos.contains("verb") && !pos.contains("adverb")
        let rules: [(String, String)]
        if isVerb {
            rules = [
                ("きました", "くる"), ("きます", "くる"), ("きた", "くる"), ("きて", "くる"),
                ("しました", "する"), ("します", "する"), ("した", "する"), ("して", "する"),
                ("来ました", "来る"), ("来ます", "来る"), ("来た", "来る"), ("来て", "来る"),
                ("ませんでした", "る"), ("ました", "る"), ("ません", "る"), ("ます", "る"),
                ("なかった", "る"), ("ない", "る"), ("た", "る"), ("て", "る"),
                ("った", "う"), ("った", "つ"), ("った", "る"),
                ("んだ", "む"), ("んだ", "ぶ"), ("んだ", "ぬ"),
                ("いた", "く"), ("いだ", "ぐ"), ("した", "す"),
                ("って", "う"), ("って", "つ"), ("って", "る"),
                ("んで", "む"), ("んで", "ぶ"), ("んで", "ぬ"),
                ("いて", "く"), ("いで", "ぐ")
            ]
        } else if pos.contains("adj") {
            rules = [("くなかった", "い"), ("くない", "い"), ("かった", "い")]
        } else {
            return nil
        }
        var matches: [String: DictionaryEntry] = [:]
        for (suffix, ending) in rules where token.surface.hasSuffix(suffix) {
            let stem = String(token.surface.dropLast(suffix.count))
            guard !stem.isEmpty || (suffix.count >= 2 && ending.count >= 2),
                  let candidate = lookup(stem + ending, nil) else { continue }
            let candidatePOS = candidate.pos.lowercased()
            guard (isVerb && candidatePOS.contains("verb") && !candidatePOS.contains("adverb"))
                || (pos.contains("adj") && candidatePOS.contains("adj")) else { continue }
            matches[candidate.surface] = candidate
        }
        // Ambiguous forms keep their saved sentence context rather than a guessed definition.
        return matches.count == 1 ? matches.values.first : nil
    }

    /// Use transcript lemmas first and only infer an omitted lemma through the local lexicon.
    func dictionaryIdentity(for token: Token) -> (surface: String, reading: String) {
        let entry = token.baseForm == nil ? entry(for: token) : nil
        let surface = token.baseForm ?? entry?.baseForm ?? entry?.surface ?? token.surface
        let entryReadings = self.entry(for: surface)?.readings ?? []
        let uniqueReadings = Set(entryReadings.map(Self.normalizeReading))
        let transcriptReading = surface == token.surface ? token.reading : nil
        let reading = [token.baseReading, entry?.baseReading, transcriptReading]
            .compactMap { $0 }.first { !$0.isEmpty }
            ?? (uniqueReadings.count == 1 ? uniqueReadings.first : nil)
            ?? (surface.unicodeScalars.allSatisfy(JapaneseText.isKana) ? surface : "")
        return (surface.precomposedStringWithCompatibilityMapping, Self.normalizeReading(reading))
    }

    private static func normalizeReading(_ reading: String) -> String {
        JapaneseText.hiragana(reading.precomposedStringWithCompatibilityMapping)
    }

    /// Instant explanation: seed token data first, then the local dictionary (surface, then base form).
    func instantExplanation(for token: Token) -> WordExplanation? {
        let seeded = WordExplanation.fromToken(token)
        if let seeded, seeded.hasEnglishMeaning, !seeded.jaDefinitions.isEmpty { return seeded }
        var local = seeded
        if let entry = entry(for: token) {
            var explanation = Self.explanation(for: token, entry: entry)
            if !explanation.hasEnglishMeaning, let base = token.baseForm, let lemma = entryForLemma(base, token: token) {
                explanation = explanation.fillingMissingDefinitions(from: lemma)
            }
            local = local?.fillingMissingDefinitions(from: explanation) ?? explanation
        }
        if local?.hasEnglishMeaning == true { return local }
        if let gloss = Self.numberGloss(for: token.surface) {
            var explanation = local ?? .fallback(for: token)
            explanation.definitions = [gloss]
            return explanation
        }
        if let indexed = indexedEntry(for: token) {
            let explanation = Self.explanation(for: token, entry: indexed)
            return local?.fillingMissingDefinitions(from: explanation) ?? explanation
        }
        if GrammarFormNotes.isGrammarOnly(token), let note = GrammarFormNotes.note(for: token) {
            var explanation = local ?? .fallback(for: token)
            explanation.definitions = [note.meaning]
            return explanation
        }
        if let name = indexedName(for: token) {
            let explanation = Self.explanation(for: token, entry: name)
            return local?.fillingMissingDefinitions(from: explanation) ?? explanation
        }
        return local
    }

    private static func numberGloss(for surface: String) -> String? {
        let normalized = normalizeReading(surface)
        let digits = normalized.prefix { $0.isASCII && $0.isNumber }
        guard let count = Int(digits) else { return nil }
        let suffix = normalized.dropFirst(digits.count)
        switch suffix {
        case "": return count.formatted(.number.locale(Locale(identifier: "en_US")))
        case "年": return count == 1 ? "1 year" : "\(count) years"
        case "年前": return count == 1 ? "1 year ago" : "\(count) years ago"
        case "日分": return "enough for \(count) day\(count == 1 ? "" : "s")"
        case "日目": return "day \(count)"
        case "回": return count == 1 ? "once" : "\(count) times"
        case "時": return "\(count) o’clock"
        case "時半": return "\(count):30"
        case "時半過ぎ": return "after \(count):30"
        case "秒", "びょう": return count == 1 ? "1 second" : "\(count) seconds"
        case "杯目": return "cup or glass number \(count)"
        case "個": return count == 1 ? "1 item" : "\(count) items"
        case "個目": return "item number \(count)"
        case "点": return count == 1 ? "1 point" : "\(count) points"
        case "歳", "才": return "\(count) year\(count == 1 ? "" : "s") old"
        case "階": return "floor \(count)"
        case "階さん": return "floor \(count), used as a form of address"
        case "千", "万":
            let multiplier = suffix == "千" ? 1_000 : 10_000
            let value = count.multipliedReportingOverflow(by: multiplier)
            return value.overflow ? nil : value.partialValue.formatted(.number.locale(Locale(identifier: "en_US")))
        default: return nil
        }
    }

    private static func explanation(for token: Token, entry: DictionaryEntry) -> WordExplanation {
        var explanation = WordExplanation.fromDictionary(entry, surface: token.surface)
        explanation.readings = token.allReadings.isEmpty ? entry.readings : token.allReadings
        explanation.romaji = token.romaji.isEmpty ? entry.romaji : token.romaji
        return explanation
    }

    private func entryForLemma(_ base: String, token: Token) -> WordExplanation? {
        guard base != token.surface, let lemma = entry(for: base) else { return nil }
        if let reading = token.baseReading, !lemma.readings.isEmpty,
           !lemma.readings.map(Self.normalizeReading).contains(Self.normalizeReading(reading)) {
            return nil
        }
        return WordExplanation.fromDictionary(lemma, surface: token.surface)
    }

    private nonisolated struct IndexedMeaning: Decodable {
        let readings: [String]
        let romaji: String
        let pos: String
        let definitions: [String]
    }

    private func indexedEntry(for token: Token) -> DictionaryEntry? {
        Self.readIndex(at: englishIndexURL) { database in
            entry(for: token) { spelling, reading in
                Self.indexedEntry(spelling: spelling, reading: reading, database: database)
            }
        }
    }

    private static func readIndex<T>(at url: URL?, lookup: (OpaquePointer?) -> T?) -> T? {
        guard let url else { return nil }
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return nil }
        return lookup(database)
    }

    private static func indexedEntry(spelling: String, reading: String?, database: OpaquePointer?) -> DictionaryEntry? {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let query = """
        SELECT meanings.payload, MAX(spellings.reading = ?2) AS reading_match, MAX(spellings.common) AS priority
        FROM spellings JOIN meanings ON meanings.id = spellings.meaning_id
        WHERE spellings.spelling = ?1
        GROUP BY meanings.id ORDER BY reading_match DESC, priority DESC, meanings.id LIMIT 4
        """
        let spellingKey = normalizeReading(spelling)
        let readingKey = reading.map(normalizeReading) ?? ""
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_text(statement, 1, spellingKey, -1, transient) == SQLITE_OK,
              sqlite3_bind_text(statement, 2, readingKey, -1, transient) == SQLITE_OK
        else { return nil }
        var bestMatch: Int32?
        var bestPriority: Int32?
        var candidates: [IndexedMeaning] = []
        let decoder = JSONDecoder()
        while sqlite3_step(statement) == SQLITE_ROW {
            let match = sqlite3_column_int(statement, 1)
            let priority = sqlite3_column_int(statement, 2)
            if let bestMatch, let bestPriority, match != bestMatch || priority != bestPriority { break }
            if let payload = sqlite3_column_text(statement, 0),
               let candidate = try? decoder.decode(IndexedMeaning.self, from: Data(String(cString: payload).utf8)) {
                bestMatch = match
                bestPriority = priority
                candidates.append(candidate)
            }
        }
        guard let first = candidates.first else { return nil }
        let readings = WordExplanation.meaningfulDefinitions(candidates.flatMap(\.readings))
        let definitions = WordExplanation.meaningfulDefinitions(candidates.flatMap(\.definitions))
        return DictionaryEntry(surface: spelling, readings: readings, romaji: first.romaji,
                               pos: first.pos, definitions: Array(definitions.prefix(8)))
    }

    private func indexedName(for token: Token) -> DictionaryEntry? {
        let pos = token.pos.lowercased()
        let suffixes = [("ちゃん", "with an affectionate suffix"), ("さん", "with a polite suffix"),
                        ("くん", "with a familiar suffix"), ("様", "with an honorific suffix")]
        let suffix = suffixes.first { token.surface.hasSuffix($0.0) && token.surface.count > $0.0.count }
        let containsKatakana = token.surface.unicodeScalars.contains { (0x30A1...0x30FA).contains($0.value) }
        guard pos.contains("proper") || pos.contains("name") || token.containsKanji || containsKatakana || suffix != nil
        else { return nil }

        return Self.readIndex(at: englishNameIndexURL) { db in
            if let exact = Self.readName(token.surface, reading: token.reading ?? "", database: db) {
                return exact
            }
            guard let (ending, explanation) = suffix else { return nil }
            let name = String(token.surface.dropLast(ending.count))
            let reading = token.reading ?? ""
            let suffixReading = ending == "様" ? "さま" : ending
            let nameReading = reading.hasSuffix(suffixReading) ? String(reading.dropLast(suffixReading.count)) : ""
            guard var entry = Self.readName(name, reading: nameReading, database: db) else { return nil }
            entry.definitions = entry.definitions.map { "\($0) (\(explanation))" }
            return entry
        }
    }

    private static func readName(_ spelling: String, reading: String, database: OpaquePointer?) -> DictionaryEntry? {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = """
        SELECT reading, english FROM names
        WHERE spelling = ?1 AND (?2 = '' OR reading = ?2)
        ORDER BY reading, english LIMIT 4
        """
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              sqlite3_bind_text(statement, 1, normalizeReading(spelling), -1, transient) == SQLITE_OK,
              sqlite3_bind_text(statement, 2, normalizeReading(reading), -1, transient) == SQLITE_OK
        else { return nil }
        var readings: [String] = []
        var definitions: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if let kana = sqlite3_column_text(statement, 0) { readings.append(String(cString: kana)) }
            if let english = sqlite3_column_text(statement, 1) { definitions.append(String(cString: english)) }
        }
        guard !definitions.isEmpty else { return nil }
        return DictionaryEntry(surface: spelling, readings: readings, romaji: "", pos: "proper noun",
                               definitions: WordExplanation.meaningfulDefinitions(definitions))
    }

    /// Enriches a token with dictionary data (used for remote clips that ship without definitions).
    func enriched(_ token: Token) -> Token {
        guard token.tappable else { return token }
        guard token.definitions.isEmpty || token.jaDefinitions.isEmpty else { return token }
        guard let entry = entry(for: token) else { return token }
        var copy = token
        if copy.definitions.isEmpty { copy.definitions = entry.definitions }
        if copy.jaDefinitions.isEmpty { copy.jaDefinitions = entry.jaDefinitions }
        if copy.jlpt == nil { copy.jlpt = entry.jlpt }
        if copy.conjugationClass == nil { copy.conjugationClass = entry.conjugationClass }
        if copy.reading == nil, copy.containsKanji { copy.reading = entry.readings.first }
        if copy.romaji.isEmpty { copy.romaji = entry.romaji }
        return copy
    }
}

/// Romaji/kana normalization helpers for search.
nonisolated enum JapaneseText {
    /// Converts katakana to hiragana so searches match either script.
    static func hiragana(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.map { scalar in
            if (0x30A1...0x30F6).contains(scalar.value), let converted = Unicode.Scalar(scalar.value - 0x60) {
                return converted
            }
            return scalar
        }))
    }

    static func normalizedRomaji(_ text: String) -> String {
        text.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: "ā", with: "aa")
            .replacingOccurrences(of: "ō", with: "ou")
            .replacingOccurrences(of: "ū", with: "uu")
    }

    /// Hiragana or katakana (including prolonged sound mark).
    static func isKana(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x3041...0x3096).contains(v)
            || (0x30A1...0x30FA).contains(v)
            || v == 0x30FC
            || v == 0x309D || v == 0x309E
            || v == 0x30FD || v == 0x30FE
    }

    /// CJK unified ideograph or iteration mark 々.
    static func isKanji(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v) || v == 0x3005
    }

    /// Stable FNV-1a hash of a sentence with whitespace and punctuation stripped.
    static func sentenceHash(_ sentence: String) -> String {
        let normalized = sentence.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0)
                && !"、。!?!?「」…".unicodeScalars.contains($0)
        }
        var hash: UInt64 = 0xcbf29ce484222325
        for scalar in normalized {
            for byte in String(scalar).utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x100000001b3
            }
        }
        return String(hash, radix: 16)
    }
}

/// One visual piece of a Japanese word: kana alone, or kanji with optional furigana above.
nonisolated struct RubySegment: Hashable, Sendable {
    var text: String
    var reading: String?

    /// Strip matching leading/trailing kana from `surface`/`reading` so furigana sits
    /// only over the kanji core (動いて → [動:うご][いて]). Ambiguous pairs fall back
    /// to a single whole-word segment.
    static func split(surface: String, reading: String?) -> [RubySegment] {
        guard let raw = reading, !raw.isEmpty else {
            return [RubySegment(text: surface, reading: nil)]
        }
        let hasKanji = surface.unicodeScalars.contains(where: JapaneseText.isKanji)
        guard hasKanji else {
            return [RubySegment(text: surface, reading: nil)]
        }

        var chars = Array(surface)
        var kana = Array(JapaneseText.hiragana(raw))
        var leading: [Character] = []
        var trailing: [Character] = []

        while let first = chars.first,
              let scalar = first.unicodeScalars.first,
              JapaneseText.isKana(scalar),
              let kFirst = kana.first,
              JapaneseText.hiragana(String(first)) == String(kFirst) {
            leading.append(first)
            chars.removeFirst()
            kana.removeFirst()
        }

        while let last = chars.last,
              let scalar = last.unicodeScalars.first,
              JapaneseText.isKana(scalar),
              let kLast = kana.last,
              JapaneseText.hiragana(String(last)) == String(kLast) {
            trailing.insert(last, at: 0)
            chars.removeLast()
            kana.removeLast()
        }

        let core = String(chars)
        let coreReading = String(kana)
        // Core must still contain kanji; otherwise the reading didn't match and we fall back.
        guard !core.isEmpty, core.unicodeScalars.contains(where: JapaneseText.isKanji) else {
            return [RubySegment(text: surface, reading: JapaneseText.hiragana(raw))]
        }
        // Empty core reading with leftover kanji is ambiguous (e.g. mismatched data).
        guard !coreReading.isEmpty else {
            return [RubySegment(text: surface, reading: JapaneseText.hiragana(raw))]
        }

        var segments: [RubySegment] = []
        if !leading.isEmpty {
            segments.append(RubySegment(text: String(leading), reading: nil))
        }
        segments.append(RubySegment(text: core, reading: coreReading))
        if !trailing.isEmpty {
            segments.append(RubySegment(text: String(trailing), reading: nil))
        }
        return segments
    }
}
