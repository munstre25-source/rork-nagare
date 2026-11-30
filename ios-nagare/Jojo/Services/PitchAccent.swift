import Foundation

/// Optional pitch-accent hint for the dictionary card.
/// Uses the clip's explicit accent or a matching dictionary reading.
@MainActor
enum PitchAccent {
    /// NHK-style drop index: 0 = heiban, 1 = atamadaka, n = nakadaka / odaka.
    static func resolve(explicit: Int?, reading: String?, surface: String) -> Int? {
        if let explicit, explicit >= 0 { return explicit }
        guard let reading, !reading.isEmpty else { return nil }
        let variants = StudyReference.accents(word: surface, readings: [reading])
        return variants.count == 1 ? variants.first?.drop : nil
    }

    static func morae(_ reading: String) -> [String] {
        var result: [String] = []
        for character in JapaneseText.hiragana(reading) {
            if "ゃゅょぁぃぅぇぉゎ".contains(character), !result.isEmpty {
                result[result.count - 1].append(character)
            } else {
                result.append(String(character))
            }
        }
        return result
    }

    static func label(_ accent: Int, moraCount: Int) -> String {
        switch accent {
        case 0: return "Heiban (0)"
        case 1: return "Atamadaka (1)"
        case moraCount: return "Odaka (\(accent))"
        default: return "Nakadaka (\(accent))"
        }
    }

    /// Compact chip text, e.g. "Pitch 0".
    static func chip(_ accent: Int) -> String {
        "Pitch \(accent)"
    }
}
