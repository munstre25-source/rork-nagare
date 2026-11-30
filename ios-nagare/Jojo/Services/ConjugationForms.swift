import Foundation

/// Common conjugation rows for the dictionary card. Uses `baseForm` + `conjugationClass` when present.
enum ConjugationForms {
    struct Row: Identifiable, Hashable, Sendable {
        var id: String { label + surface }
        var label: String
        var surface: String
    }

    static func rows(for token: Token) -> [Row] {
        rows(
            surface: token.surface,
            base: token.baseForm ?? token.surface,
            conjugationClass: token.conjugationClass,
            pos: token.pos
        )
    }

    static func rows(surface: String, base: String, conjugationClass: String?, pos: String) -> [Row] {
        let klass = (conjugationClass ?? "").lowercased()
        let posLower = pos.lowercased()
        let verb = posLower.contains("verb") && !posLower.contains("adverb")
        let genericAdjective = posLower == "adjective"
        let naException = ["きれい", "きらい", "嫌い"].contains(base)
        guard verb || posLower.contains("adj") || posLower.contains("形容") || !klass.isEmpty else {
            if base != surface {
                return [Row(label: "Dictionary", surface: base), Row(label: "In clip", surface: surface)]
            }
            return []
        }

        if posLower.contains("i-adj") || posLower.contains("adj-i") || posLower.contains("い形容")
            || klass.contains("i-adj") || klass.contains("adj-i")
            || (genericAdjective && klass.isEmpty && base.hasSuffix("い") && !naException) {
            return iAdjective(base: base, surface: surface)
        }
        if posLower.contains("na-adj") || posLower.contains("adj-na") || posLower.contains("な形容")
            || klass.contains("na-adj") || klass.contains("adj-na") || (genericAdjective && klass.isEmpty) {
            return [
                Row(label: "Dictionary", surface: base),
                Row(label: "Adverb", surface: base + "に"),
                Row(label: "Past", surface: base + "だった"),
                Row(label: "Negative", surface: base + "ではない"),
                Row(label: "Polite", surface: base + "です"),
                Row(label: "In clip", surface: surface)
            ].uniqued()
        }

        if klass.contains("ichidan") || klass.contains("ru-verb") || klass.contains("一段") {
            return ichidan(base: base, surface: surface)
        }
        if klass.contains("suru") || base.hasSuffix("する") {
            return suru(base: base, surface: surface)
        }
        if klass.contains("kuru") || base == "来る" || base == "くる" {
            let stem = String(base.dropLast(2))
            let usesKanji = base.hasSuffix("来る")
            return [
                Row(label: "Dictionary", surface: base),
                Row(label: "Masu", surface: stem + (usesKanji ? "来ます" : "きます")),
                Row(label: "Te", surface: stem + (usesKanji ? "来て" : "きて")),
                Row(label: "Past", surface: stem + (usesKanji ? "来た" : "きた")),
                Row(label: "Nai", surface: stem + (usesKanji ? "来ない" : "こない")),
                Row(label: "In clip", surface: surface)
            ].uniqued()
        }
        if klass.contains("godan") || klass.contains("u-verb") || klass.contains("五段")
            || (verb && !base.hasSuffix("る")) || base == "ある" || base == "有る" {
            return godan(base: base, surface: surface)
        }
        if base != surface {
            return [Row(label: "Dictionary", surface: base), Row(label: "In clip", surface: surface)]
        }
        return []
    }

    private static func ichidan(base: String, surface: String) -> [Row] {
        let stem = base.hasSuffix("る") ? String(base.dropLast()) : base
        return [
            Row(label: "Dictionary", surface: base),
            Row(label: "Masu", surface: stem + "ます"),
            Row(label: "Te", surface: stem + "て"),
            Row(label: "Past", surface: stem + "た"),
            Row(label: "Nai", surface: stem + "ない"),
            Row(label: "Potential", surface: stem + "られる"),
            Row(label: "In clip", surface: surface)
        ].uniqued()
    }

    private static func suru(base: String, surface: String) -> [Row] {
        let stem = base.hasSuffix("する") ? String(base.dropLast(2)) : base
        return [
            Row(label: "Dictionary", surface: base),
            Row(label: "Masu", surface: stem + "します"),
            Row(label: "Te", surface: stem + "して"),
            Row(label: "Past", surface: stem + "した"),
            Row(label: "Nai", surface: stem + "しない"),
            Row(label: "In clip", surface: surface)
        ].uniqued()
    }

    private static func iAdjective(base: String, surface: String) -> [Row] {
        let stem = base.hasSuffix("いい") ? String(base.dropLast(2)) + "よ" : String(base.dropLast())
        return [
            Row(label: "Dictionary", surface: base),
            Row(label: "Adverb", surface: stem + "く"),
            Row(label: "Past", surface: stem + "かった"),
            Row(label: "Negative", surface: stem + "くない"),
            Row(label: "Te", surface: stem + "くて"),
            Row(label: "Polite", surface: base + "です"),
            Row(label: "In clip", surface: surface)
        ].uniqued()
    }

    private static func godan(base: String, surface: String) -> [Row] {
        guard let last = base.last else {
            return [Row(label: "Dictionary", surface: base), Row(label: "In clip", surface: surface)]
        }
        let stem = String(base.dropLast())
        let map: [Character: (masu: String, te: String, nai: String, pot: String)] = [
            "う": ("います", "って", "わない", "える"),
            "つ": ("ちます", "って", "たない", "てる"),
            "る": ("ります", "って", "らない", "れる"),
            "く": ("きます", "いて", "かない", "ける"),
            "ぐ": ("ぎます", "いで", "がない", "げる"),
            "す": ("します", "して", "さない", "せる"),
            "む": ("みます", "んで", "まない", "める"),
            "ぶ": ("びます", "んで", "ばない", "べる"),
            "ぬ": ("にます", "んで", "なない", "ねる")
        ]
        guard let forms = map[last] else {
            return [Row(label: "Dictionary", surface: base), Row(label: "In clip", surface: surface)]
        }
        let te = ["行く", "いく", "ゆく", "往く", "逝く"].contains(base) ? "って" : forms.te
        let past = String(te.dropLast()) + (te.hasSuffix("で") ? "だ" : "た")
        let negative = ["ある", "有る", "在る"].contains(base) ? "ない" : stem + forms.nai
        return [
            Row(label: "Dictionary", surface: base),
            Row(label: "Masu", surface: stem + forms.masu),
            Row(label: "Te", surface: stem + te),
            Row(label: "Past", surface: stem + past),
            Row(label: "Nai", surface: negative),
            Row(label: "Potential", surface: stem + forms.pot),
            Row(label: "In clip", surface: surface)
        ].uniqued()
    }
}

private extension Array where Element == ConjugationForms.Row {
    func uniqued() -> [ConjugationForms.Row] {
        var seen = Set<String>()
        return filter { seen.insert($0.surface + $0.label).inserted }
    }
}
