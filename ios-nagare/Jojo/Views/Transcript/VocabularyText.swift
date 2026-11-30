import SwiftUI

/// Keeps the original sentence wrapping while marking each dictionary word independently.
struct VocabularySentenceText: View {
    let tokens: [Token]
    var size: CGFloat = 18
    var baseColor: Color = .primary
    var bold = false
    var emphasizedIndex: Int?

    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        tokens.enumerated().reduce(Text("")) { sentence, item in
            let (index, token) = item
            let text = Text(token.surface)
                .font(JojoFont.jp(size, bold: bold || emphasizedIndex == index, relativeTo: bold ? .title2 : .body))
                .foregroundColor(baseColor)
            guard token.isDictionaryWord else { return sentence + text }
            let encounter = app.vocabularyMark(for: token).encounter
            return sentence + text.underline(true, color: VocabularyInk.underline(
                encountered: encounter.hasEncountered, onLightPaper: colorScheme == .light
            ))
        }
        .lineSpacing(4)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension Text {
    func vocabularyUnderline(_ encounter: VocabularyEncounter?, light: Bool) -> Text {
        guard let encounter else { return self }
        return underline(true, color: VocabularyInk.underline(encountered: encounter.hasEncountered, onLightPaper: light))
    }
}
