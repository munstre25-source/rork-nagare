import Foundation

/// A single word-level unit of a transcript line.
nonisolated struct Token: Codable, Hashable, Sendable {
    var surface: String
    /// Kana reading, only present when the surface contains kanji.
    var reading: String?
    var altReadings: [String]
    var romaji: String
    var start: Double
    var end: Double
    var pos: String
    var conjugationClass: String?
    var jlpt: String?
    var definitions: [String]
    var jaDefinitions: [String]
    var formality: String?
    var tappable: Bool
    /// Dictionary form for conjugated stems (e.g. 食べ → 食べる).
    var baseForm: String?
    var baseReading: String?
    var baseRomaji: String?
    /// Optional NHK-style pitch accent drop index when the lexicon provides it.
    var pitchAccent: Int?

    enum CodingKeys: String, CodingKey {
        case surface, reading, altReadings, romaji, start, end, pos, conjugationClass, jlpt, definitions, jaDefinitions, formality, tappable, baseForm, baseReading, baseRomaji, pitchAccent
        case altReadingsSnake = "alt_readings"
        case conjugationSnake = "conjugation_class"
        case jaDefinitionsSnake = "ja_definitions"
        case pitchAccentSnake = "pitch_accent"
    }

    init(surface: String, reading: String? = nil, altReadings: [String] = [], romaji: String, start: Double, end: Double,
         pos: String, conjugationClass: String? = nil, jlpt: String? = nil, definitions: [String] = [],
         jaDefinitions: [String] = [], formality: String? = nil, tappable: Bool = true,
         baseForm: String? = nil, baseReading: String? = nil, baseRomaji: String? = nil, pitchAccent: Int? = nil) {
        self.surface = surface
        self.reading = reading
        self.altReadings = altReadings
        self.romaji = romaji
        self.start = start
        self.end = end
        self.pos = pos
        self.conjugationClass = conjugationClass
        self.jlpt = jlpt
        self.definitions = definitions
        self.jaDefinitions = jaDefinitions
        self.formality = formality
        self.tappable = tappable
        self.baseForm = baseForm
        self.baseReading = baseReading
        self.baseRomaji = baseRomaji
        self.pitchAccent = pitchAccent
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        surface = try c.decode(String.self, forKey: .surface)
        reading = try c.decodeIfPresent(String.self, forKey: .reading)
        altReadings = try c.decodeIfPresent([String].self, forKey: .altReadings)
            ?? c.decodeIfPresent([String].self, forKey: .altReadingsSnake) ?? []
        romaji = try c.decodeIfPresent(String.self, forKey: .romaji) ?? ""
        start = try c.decodeIfPresent(Double.self, forKey: .start) ?? 0
        end = try c.decodeIfPresent(Double.self, forKey: .end) ?? 0
        pos = try c.decodeIfPresent(String.self, forKey: .pos) ?? "word"
        conjugationClass = try c.decodeIfPresent(String.self, forKey: .conjugationClass)
            ?? c.decodeIfPresent(String.self, forKey: .conjugationSnake)
        jlpt = try c.decodeIfPresent(String.self, forKey: .jlpt)
        definitions = try c.decodeIfPresent([String].self, forKey: .definitions) ?? []
        jaDefinitions = try c.decodeIfPresent([String].self, forKey: .jaDefinitions)
            ?? c.decodeIfPresent([String].self, forKey: .jaDefinitionsSnake) ?? []
        formality = try c.decodeIfPresent(String.self, forKey: .formality)
        tappable = try c.decodeIfPresent(Bool.self, forKey: .tappable) ?? (pos != "punctuation")
        baseForm = try c.decodeIfPresent(String.self, forKey: .baseForm)
        baseReading = try c.decodeIfPresent(String.self, forKey: .baseReading)
        baseRomaji = try c.decodeIfPresent(String.self, forKey: .baseRomaji)
        pitchAccent = try c.decodeIfPresent(Int.self, forKey: .pitchAccent)
            ?? c.decodeIfPresent(Int.self, forKey: .pitchAccentSnake)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(surface, forKey: .surface)
        try c.encodeIfPresent(reading, forKey: .reading)
        try c.encode(altReadings, forKey: .altReadings)
        try c.encode(romaji, forKey: .romaji)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(pos, forKey: .pos)
        try c.encodeIfPresent(conjugationClass, forKey: .conjugationClass)
        try c.encodeIfPresent(jlpt, forKey: .jlpt)
        try c.encode(definitions, forKey: .definitions)
        try c.encode(jaDefinitions, forKey: .jaDefinitions)
        try c.encodeIfPresent(formality, forKey: .formality)
        try c.encode(tappable, forKey: .tappable)
        try c.encodeIfPresent(baseForm, forKey: .baseForm)
        try c.encodeIfPresent(baseReading, forKey: .baseReading)
        try c.encodeIfPresent(baseRomaji, forKey: .baseRomaji)
        try c.encodeIfPresent(pitchAccent, forKey: .pitchAccent)
    }

    var containsKanji: Bool {
        surface.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) || $0.value == 0x3005 }
    }

    /// Furigana to show above the word, only for kanji-containing surfaces.
    var furigana: String? {
        guard containsKanji, let reading, !reading.isEmpty else { return nil }
        return reading
    }

    /// Per-kanji ruby pieces for natural furigana (okurigana stripped from the reading).
    /// Falls back to a single whole-word segment when the split is ambiguous.
    var rubySegments: [RubySegment] {
        RubySegment.split(surface: surface, reading: reading)
    }

    var allReadings: [String] {
        ([reading].compactMap { $0 } + altReadings).filter { !$0.isEmpty }
    }

    var dictionaryForm: String { baseForm ?? surface }
    var dictionaryReading: String { baseForm != nil ? (baseReading ?? "") : (reading ?? "") }
    var dictionaryRomaji: String { baseRomaji ?? romaji }
    var isPunctuation: Bool {
        if ["punctuation", "punct", "symbol", "記号", "補助記号"].contains(pos.lowercased()) { return true }
        return !surface.isEmpty && surface.unicodeScalars.allSatisfy {
            CharacterSet.punctuationCharacters.contains($0)
                || CharacterSet.symbols.contains($0)
                || CharacterSet.whitespacesAndNewlines.contains($0)
                || "ー〜".unicodeScalars.contains($0)
        }
    }

    var isDictionaryWord: Bool {
        !isPunctuation && surface.unicodeScalars.contains {
            $0.value != 0x30FC && CharacterSet.alphanumerics.contains($0)
        }
    }
}

/// A transcript line with its translation and timing.
nonisolated struct Line: Codable, Hashable, Sendable {
    var tokens: [Token]
    var translation: String
    var start: Double
    var end: Double
    /// "word" when each token carries validated timings, "line" when only the sentence
    /// window is trustworthy. Missing legacy metadata is validated against the token timings.
    var timing: String? = nil

    var text: String { tokens.map(\.surface).joined() }

    /// False for sentence timing or unusable legacy token times. Those lines use a
    /// sentence cue instead of a synthetic word cursor.
    var hasWordTiming: Bool {
        guard timing != "line", start.isFinite, end.isFinite, end > start else { return false }
        let spoken = tokens.filter { !$0.isPunctuation && !$0.surface.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !spoken.isEmpty else { return false }
        var previousStart = start - 0.05
        for token in spoken {
            guard token.start.isFinite, token.end.isFinite,
                  token.end > token.start,
                  token.start >= start - 0.05, token.end <= end + 0.05,
                  token.start >= previousStart else { return false }
            previousStart = token.start
        }
        // Some legacy rows repeat the whole sentence window for every token.
        if spoken.count > 1, let first = spoken.first,
           spoken.allSatisfy({ abs($0.start - first.start) < 0.001 && abs($0.end - first.end) < 0.001 }) {
            return false
        }
        return true
    }
}

/// An estimate from distinct transcript vocabulary marked Known or Easy in Vocab.
nonisolated struct ClipVocabularyCoverage: Sendable {
    let known: Int
    let total: Int

    var notKnown: Int { total - known }
    var percent: Int { Int((100 * Double(known) / Double(total)).rounded()) }
    var distanceFromComfortable: Int { abs(93 - percent) }
}

/// A short video clip with its full transcript.
nonisolated struct Clip: Codable, Hashable, Identifiable, Sendable {
    var id: String
    /// YouTube video ID. Missing or invalid IDs never enter a learning surface.
    var videoId: String
    var title: String
    var channelName: String
    var channelAvatarColor: String
    var category: String
    var difficulty: String
    /// Start of this curated excerpt within its original YouTube video. Transcript times are excerpt-relative.
    var sourceStartSec: Double?
    var durationSec: Double
    var lines: [Line]
    var thumbnailGradient: [String]
    /// Aspect of the actual YouTube video frame (not the subject inside a landscape upload).
    var videoOrientation: String? = nil
    /// Server-approved publication provenance, including local audio processing.
    var reviewTier: String? = nil

    var isPortraitVideo: Bool { videoOrientation == "portrait" }

    var startsWithDialogue: Bool {
        guard let first = lines.first else { return false }
        return first.start <= 4
    }

    /// Correct older catalog rows until the published transcripts are refreshed.
    var reviewedLesson: Clip? {
        // This edit of the Komeda source uses editorial captions over different speech.
        if id == "immersion-komeda-order", videoId == "YtvaKiCj84M",
           lines.first?.text.contains("お得なモーニングの注文方法") == true {
            return nil
        }
        // The author repeats this question over a second shot. The sentence window is
        // verified, while individual word timings for the repeat are unavailable.
        guard id == "immersion-konbini-sayaka", videoId == "goM53XUkblA",
              (sourceStartSec ?? 0) == 0, durationSec >= 11.5,
              let index = lines.firstIndex(where: { $0.text == "こちらあたためますか？" && $0.end == 6 }),
              lines[safe: index + 1]?.start == 11.5 else { return self }
        var clip = self
        var repeated = lines[index]
        repeated.start = 7.2
        repeated.end = 10.6
        repeated.timing = "line"
        repeated.tokens = repeated.tokens.map { token in
            var token = token
            token.start = repeated.start
            token.end = repeated.end
            return token
        }
        clip.lines.insert(repeated, at: index + 1)
        return clip
    }

    /// Clips produced by the catalog pipeline. Their lines were taken from the video itself.
    var hasVerifiedTranscript: Bool {
        id.hasPrefix("immersion-") || ["ai_v3", "caption", "local"].contains(reviewTier ?? "")
    }

    var hasSupportedDuration: Bool { durationSec.isFinite && (3...300.5).contains(durationSec) }

    var categoryKind: ClipCategory { ClipCategory(rawValue: category) ?? .drama }
    var difficultyKind: Difficulty { Difficulty(rawValue: difficulty) ?? .beginner }

    /// Most common JLPT tag across tappable tokens — for feed chrome chips.
    var dominantJLPT: String? {
        var counts: [String: Int] = [:]
        for token in lines.flatMap(\.tokens) where token.tappable {
            guard let level = token.jlpt?.uppercased(), ["N1", "N2", "N3", "N4", "N5"].contains(level) else { continue }
            counts[level, default: 0] += 1
        }
        return counts.max(by: { a, b in
            a.value == b.value ? a.key > b.key : a.value < b.value
        })?.key
    }

    /// True when `videoId` looks like a real 11-character YouTube ID.
    var hasRealVideo: Bool {
        guard videoId.count == 11, !videoId.uppercased().hasPrefix("PLACEHOLDER") else { return false }
        return videoId.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }

    /// Bundled `Clips/{id}.mp4` (preferred in Simulator / Rork for reliable playback).
    var hasLocalVideo: Bool { Self.bundledVideoURL(for: id) != nil }

    /// Bundled `Clips/{id}.jpg` poster still (flashcards / feed underlay).
    var hasLocalPoster: Bool { Self.bundledPosterURL(for: id) != nil }

    /// Local file or YouTube — anything that isn't the simulated poster.
    var hasPlayableVideo: Bool { hasLocalVideo || hasRealVideo }

    /// A clip can enter a learning surface only when both halves of the lesson exist.
    /// Keeping this invariant on the model prevents Feed, Explore, Search, and Library
    /// from drifting into different ideas of what is usable.
    var isStudyReady: Bool { hasPlayableVideo && !lines.isEmpty }

    static func bundledVideoURL(for clipId: String) -> URL? {
        bundledResourceURL(for: clipId, extension: "mp4")
    }

    static func bundledPosterURL(for clipId: String) -> URL? {
        bundledResourceURL(for: clipId, extension: "jpg")
    }

    private static func bundledResourceURL(for clipId: String, extension ext: String) -> URL? {
        let candidates: [(String?, String)] = [
            ("Clips", clipId),
            ("Resources/Clips", clipId),
            (nil, clipId),
        ]
        for (subdir, name) in candidates {
            if let subdir,
               let url = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: subdir) {
                return url
            }
            if subdir == nil,
               let url = Bundle.main.url(forResource: name, withExtension: ext) {
                return url
            }
        }
        return nil
    }

    var youtubeURL: URL? {
        hasRealVideo ? URL(string: "https://www.youtube.com/watch?v=\(videoId)") : nil
    }

    func lineIndex(at time: Double) -> Int {
        lines.lastIndex { $0.start <= time } ?? 0
    }
}

nonisolated enum ClipCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case anime, drama, variety, vtuber, interview, kids, gaming, learning, podcast

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .anime: "Anime"
        case .drama: "Slice-of-Life"
        case .variety: "Variety"
        case .vtuber: "VTuber"
        case .interview: "Street Interview"
        case .kids: "Kids"
        case .gaming: "Gaming"
        case .learning: "Learn Japanese"
        case .podcast: "Podcasts"
        }
    }

    var symbol: String {
        switch self {
        case .anime: "sparkles"
        case .drama: "cup.and.saucer.fill"
        case .variety: "star.bubble.fill"
        case .vtuber: "person.wave.2.fill"
        case .interview: "mic.fill"
        case .kids: "balloon.2.fill"
        case .gaming: "gamecontroller.fill"
        case .learning: "book.closed.fill"
        case .podcast: "waveform"
        }
    }

    var sourceType: SourceType {
        switch self {
        case .anime, .kids: .animated
        case .drama, .variety, .interview, .learning, .podcast: .liveAction
        case .vtuber, .gaming: .streamer
        }
    }
}

nonisolated enum SourceType: String, CaseIterable, Sendable, Identifiable {
    case animated, liveAction, streamer
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .animated: "Animated"
        case .liveAction: "Live action"
        case .streamer: "Streams"
        }
    }
}

nonisolated enum Difficulty: String, CaseIterable, Codable, Sendable, Identifiable {
    case beginner = "Beginner"
    case intermediate = "Intermediate"
    case advanced = "Advanced"

    var id: String { rawValue }
    var rank: Int {
        switch self {
        case .beginner: 0
        case .intermediate: 1
        case .advanced: 2
        }
    }
}
