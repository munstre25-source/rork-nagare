import Foundation

/// Offline reference list for transcript vocabulary estimates.
///
/// JLPT level assignments are unofficial study references. A clip estimate is based on
/// unique transcript word forms, needs adequate list coverage, and is never presented as
/// an overall rating of listening speed, grammar, or comprehension.
nonisolated enum JLPTVocabulary {
    struct Entry: Decodable, Sendable {
        let word: String
        let reading: String
        let forms: [String]
        let level: String

        init(word: String, reading: String, forms: [String] = [], level: String) {
            self.word = word
            self.reading = reading
            self.forms = forms
            self.level = level
        }

        private enum CodingKeys: String, CodingKey { case word, reading, forms, level }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            word = try container.decode(String.self, forKey: .word)
            reading = try container.decodeIfPresent(String.self, forKey: .reading) ?? ""
            forms = try container.decodeIfPresent([String].self, forKey: .forms) ?? []
            level = try container.decode(String.self, forKey: .level)
        }
    }

    struct Estimate: Sendable, Equatable {
        let level: String
        let matchedWordCount: Int
        let candidateWordCount: Int
        let coverage: Double
    }

    private struct Index: Sendable {
        var bySpellingAndReading: [String: String] = [:]
        var unambiguousBySpelling: [String: String] = [:]
        var ambiguousSpellings: Set<String> = []

        init(entries: [Entry]) {
            for entry in entries {
                let spellings = [entry.word] + entry.forms
                for spelling in spellings {
                    let word = Self.normalize(spelling)
                    guard !word.isEmpty else { continue }
                    if !entry.reading.isEmpty {
                        bySpellingAndReading[Self.key(word, Self.normalizeKana(entry.reading))] = entry.level
                    }
                    if let previous = unambiguousBySpelling[word], previous != entry.level {
                        unambiguousBySpelling.removeValue(forKey: word)
                        ambiguousSpellings.insert(word)
                    } else if !ambiguousSpellings.contains(word) {
                        unambiguousBySpelling[word] = entry.level
                    }
                }
            }
        }

        func level(word: String?, reading: String?) -> String? {
            guard let word else { return nil }
            let normalizedWord = Self.normalize(word)
            guard !normalizedWord.isEmpty else { return nil }
            if let reading, !reading.isEmpty,
               let level = bySpellingAndReading[Self.key(normalizedWord, Self.normalizeKana(reading))] {
                return level
            }
            return unambiguousBySpelling[normalizedWord]
        }

        private static func key(_ word: String, _ reading: String) -> String { "\(word)|\(reading)" }

        private static func normalize(_ value: String) -> String {
            value.trimmingCharacters(in: .whitespacesAndNewlines)
                .precomposedStringWithCompatibilityMapping
        }

        private static func normalizeKana(_ value: String) -> String {
            JapaneseText.hiragana(normalize(value))
        }
    }

    private static let index = Index(entries: loadEntries())

    static func level(for token: Token) -> String? {
        let candidates: [(String?, String?)] = [
            (token.baseForm, token.baseReading),
            (token.surface, token.reading),
            (token.baseForm, nil),
            (token.surface, nil)
        ]
        for (word, reading) in candidates {
            if let level = index.level(word: word, reading: reading) { return level }
        }
        return nil
    }

    static func rank(for level: String?) -> Int? {
        switch level?.uppercased() {
        case "N5": 1
        case "N4": 2
        case "N3": 3
        case "N2": 4
        case "N1": 5
        default: nil
        }
    }

    static func fallbackRank(for readingLevel: ReadingLevel) -> Int {
        switch readingLevel {
        case .beginner: 1
        case .intermediate: 3
        case .advanced: 5
        }
    }

    static func estimate(for tokens: [Token]) -> Estimate? {
        var words = Set<String>()
        var levelsByWord: [String: String] = [:]
        for token in tokens where token.tappable && !token.isPunctuation {
            let spelling = (token.baseForm ?? token.surface)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .precomposedStringWithCompatibilityMapping
            guard !spelling.isEmpty else { continue }
            let key = spelling + "|" + JapaneseText.hiragana(token.baseReading ?? token.reading ?? "")
            words.insert(key)
            if levelsByWord[key] == nil, let level = level(for: token) { levelsByWord[key] = level }
        }

        let candidateCount = words.count
        let levels = levelsByWord.values.compactMap { value -> Int? in
            rank(for: value)
        }.sorted()
        let coverage = candidateCount == 0 ? 0 : Double(levels.count) / Double(candidateCount)

        // Short transcripts and weakly-covered transcripts stay unrated. They do not
        // silently become N5 merely because the reference list has no match.
        guard levels.count >= 4, coverage >= 0.60 else { return nil }
        let upperQuartileIndex = max(0, Int((Double(levels.count) * 0.75).rounded(.up)) - 1)
        let level = ["N5", "N4", "N3", "N2", "N1"][levels[upperQuartileIndex] - 1]
        return Estimate(level: level, matchedWordCount: levels.count,
                        candidateWordCount: candidateCount, coverage: coverage)
    }

    private static func loadEntries() -> [Entry] {
        guard let url = Bundle.main.url(forResource: "JLPTVocabulary", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else {
            return []
        }
        return entries
    }
}
