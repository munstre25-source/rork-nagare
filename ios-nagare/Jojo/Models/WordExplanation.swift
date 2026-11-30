import Foundation

/// The resolved explanation shown in the tap-to-understand popup.
nonisolated struct WordExplanation: Codable, Hashable, Sendable {
    enum Source: String, Codable, Sendable {
        case seed, dictionary, cache, live, fallback
    }

    var word: String
    var readings: [String]
    var romaji: String
    var pos: String
    var conjugationClass: String?
    var jlpt: String?
    var definitions: [String]
    var jaDefinitions: [String]
    var formalityNote: String?
    var source: Source

    /// Builds an instant explanation from the token's own seed data, if it has definitions.
    static func fromToken(_ token: Token) -> WordExplanation? {
        guard !meaningfulDefinitions(token.definitions).isEmpty || !meaningfulDefinitions(token.jaDefinitions).isEmpty else { return nil }
        return WordExplanation(
            word: token.surface,
            readings: token.allReadings,
            romaji: token.romaji,
            pos: token.pos,
            conjugationClass: token.conjugationClass,
            jlpt: token.jlpt,
            definitions: token.definitions,
            jaDefinitions: token.jaDefinitions,
            formalityNote: token.formality,
            source: .seed
        )
    }

    static func fromDictionary(_ entry: DictionaryEntry, surface: String) -> WordExplanation {
        WordExplanation(
            word: surface,
            readings: entry.readings,
            romaji: entry.romaji,
            pos: entry.pos,
            conjugationClass: entry.conjugationClass,
            jlpt: entry.jlpt,
            definitions: entry.definitions,
            jaDefinitions: entry.jaDefinitions,
            formalityNote: entry.formality,
            source: .dictionary
        )
    }

    /// Missing meanings stay empty; UI status is never stored as a definition.
    static func fallback(for token: Token) -> WordExplanation {
        WordExplanation(
            word: token.surface,
            readings: token.allReadings,
            romaji: token.romaji,
            pos: token.pos,
            conjugationClass: token.conjugationClass,
            jlpt: token.jlpt,
            definitions: token.definitions,
            jaDefinitions: token.jaDefinitions,
            formalityNote: token.formality,
            source: .fallback
        )
    }

    func displayDefinitions(mode: DictionaryMode) -> [String] {
        let definitions = englishDefinitions
        let jaDefinitions = Self.meaningfulDefinitions(self.jaDefinitions + self.definitions.filter {
            !Self.isEnglishDefinition($0)
                && $0.unicodeScalars.contains { JapaneseText.isKana($0) || JapaneseText.isKanji($0) }
        })
        let values: [String]
        switch mode {
        case .english:
            values = definitions.isEmpty ? jaDefinitions : definitions
        case .japanese:
            if !jaDefinitions.isEmpty {
                values = jaDefinitions
            } else {
                // Soft monolingual fallback when JA gloss isn't available yet.
                values = definitions.map { "（英）\($0)" }
            }
        case .both:
            var out = jaDefinitions
            for d in definitions where !out.contains(d) { out.append(d) }
            values = out
        }
        return Self.meaningfulDefinitions(values)
    }

    var hasMeaning: Bool { !Self.meaningfulDefinitions(definitions).isEmpty || !Self.meaningfulDefinitions(jaDefinitions).isEmpty }
    var englishDefinitions: [String] {
        Self.meaningfulDefinitions(definitions).filter(Self.isEnglishDefinition)
    }

    var hasEnglishMeaning: Bool { !englishDefinitions.isEmpty }

    private static func isEnglishDefinition(_ definition: String) -> Bool {
        let scalars = definition.unicodeScalars
        if scalars.contains(where: { (65...90).contains($0.value) || (97...122).contains($0.value) }) { return true }
        return scalars.contains { (48...57).contains($0.value) }
            && scalars.allSatisfy { (48...57).contains($0.value) || ":.,+−- ".unicodeScalars.contains($0) }
    }

    func fillingMissingDefinitions(from other: WordExplanation) -> WordExplanation {
        var merged = self
        if !hasEnglishMeaning && other.hasEnglishMeaning { merged.definitions = other.englishDefinitions }
        if Self.meaningfulDefinitions(jaDefinitions).isEmpty { merged.jaDefinitions = other.jaDefinitions }
        return merged
    }

    static func meaningfulDefinitions(_ values: [String]) -> [String] {
        var seen = Set<String>()
        return values.compactMap { value in
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = trimmed.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            let placeholders = ["meaning available when you're back online", "meaning available when online", "（定義を準備中）"]
            guard !trimmed.isEmpty, !placeholders.contains(key), seen.insert(key).inserted else { return nil }
            return trimmed
        }
    }

    enum CodingKeys: String, CodingKey {
        case word, readings, romaji, pos, conjugationClass, jlpt, definitions, jaDefinitions, formalityNote, source
        case jaDefinitionsSnake = "ja_definitions"
    }

    init(word: String, readings: [String], romaji: String, pos: String, conjugationClass: String?,
         jlpt: String?, definitions: [String], jaDefinitions: [String] = [], formalityNote: String?, source: Source) {
        self.word = word
        self.readings = readings
        self.romaji = romaji
        self.pos = pos
        self.conjugationClass = conjugationClass
        self.jlpt = jlpt
        self.definitions = Self.meaningfulDefinitions(definitions)
        self.jaDefinitions = Self.meaningfulDefinitions(jaDefinitions)
        self.formalityNote = formalityNote
        self.source = source
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        word = try c.decode(String.self, forKey: .word)
        readings = try c.decodeIfPresent([String].self, forKey: .readings) ?? []
        romaji = try c.decodeIfPresent(String.self, forKey: .romaji) ?? ""
        pos = try c.decodeIfPresent(String.self, forKey: .pos) ?? "word"
        conjugationClass = try c.decodeIfPresent(String.self, forKey: .conjugationClass)
        jlpt = try c.decodeIfPresent(String.self, forKey: .jlpt)
        definitions = Self.meaningfulDefinitions(try c.decodeIfPresent([String].self, forKey: .definitions) ?? [])
        jaDefinitions = try c.decodeIfPresent([String].self, forKey: .jaDefinitions)
            ?? c.decodeIfPresent([String].self, forKey: .jaDefinitionsSnake) ?? []
        jaDefinitions = Self.meaningfulDefinitions(jaDefinitions)
        formalityNote = try c.decodeIfPresent(String.self, forKey: .formalityNote)
        source = try c.decodeIfPresent(Source.self, forKey: .source) ?? .fallback
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(word, forKey: .word)
        try c.encode(readings, forKey: .readings)
        try c.encode(romaji, forKey: .romaji)
        try c.encode(pos, forKey: .pos)
        try c.encodeIfPresent(conjugationClass, forKey: .conjugationClass)
        try c.encodeIfPresent(jlpt, forKey: .jlpt)
        try c.encode(definitions, forKey: .definitions)
        try c.encode(jaDefinitions, forKey: .jaDefinitions)
        try c.encodeIfPresent(formalityNote, forKey: .formalityNote)
        try c.encode(source, forKey: .source)
    }
}

/// Response of the Edge Function for `kind: "lookup"`.
nonisolated struct LookupResponse: Codable, Sendable {
    var word: String
    var readings: [String]?
    var romaji: String?
    var pos: String?
    var conjugationClass: String?
    var definitions: [String]?
    var jaDefinitions: [String]?
    var formalityNote: String?
    var audioHint: String?

    enum CodingKeys: String, CodingKey {
        case word, readings, romaji, pos, definitions
        case conjugationClass = "conjugation_class"
        case jaDefinitions = "ja_definitions"
        case formalityNote = "formality_note"
        case audioHint = "audio_hint"
    }
}

/// Response of the Edge Function for `kind: "context"`, also used for offline fallback.
nonisolated struct ContextExplanation: Codable, Hashable, Sendable {
    var contextualExplanation: String
    var examples: [String]
    var relatedWords: [String]
    var isFallback: Bool = false

    enum CodingKeys: String, CodingKey {
        case contextualExplanation = "contextual_explanation"
        case examples
        case relatedWords = "related_words"
        case isFallback = "is_fallback"
    }

    init(contextualExplanation: String, examples: [String], relatedWords: [String], isFallback: Bool = false) {
        self.contextualExplanation = contextualExplanation
        self.examples = examples
        self.relatedWords = relatedWords
        self.isFallback = isFallback
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        contextualExplanation = try c.decodeIfPresent(String.self, forKey: .contextualExplanation) ?? ""
        examples = try c.decodeIfPresent([String].self, forKey: .examples) ?? []
        relatedWords = try c.decodeIfPresent([String].self, forKey: .relatedWords) ?? []
        isFallback = try c.decodeIfPresent(Bool.self, forKey: .isFallback) ?? false
    }
}
