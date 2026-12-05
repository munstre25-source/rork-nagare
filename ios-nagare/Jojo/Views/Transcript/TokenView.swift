import SwiftUI

private struct AmberImmersionKaraokeKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var amberImmersionKaraoke: Bool {
        get { self[AmberImmersionKaraokeKey.self] }
        set { self[AmberImmersionKaraokeKey.self] = newValue }
    }
}

/// Visual state of a transcript word.
nonisolated enum TokenVisualState: Sendable {
    case normal, spoken, selected
}

extension VerticalAlignment {
    private enum KaraokeBaseline: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[.firstTextBaseline]
        }
    }

    static let karaokeBaseline = VerticalAlignment(KaraokeBaseline.self)
}

/// A three-tier word: furigana (only above kanji), surface, romaji.
/// Vocabulary, selection and playback are painted independently around the Japanese surface.
struct TokenView: View {
    let token: Token
    let isSelected: Bool
    let isSpoken: Bool
    let encounter: VocabularyEncounter
    var highlight: Bool = false
    var pulse: Bool = false
    var tooltip: String?
    var showFurigana: Bool = true
    var showRomaji: Bool = true
    /// Full immersion keeps the Japanese quiet while retaining the spoken cursor and lookup.
    var minimalStyling: Bool = false
    var stablePlaybackHighlight: Bool = false
    var reservesFuriganaSpace = false
    var lightPaper: Bool = false
    let onTap: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.spokenTokenNamespace) private var spokenNamespace
    @Environment(\.karaokeOnPicture) private var onPicture
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.amberImmersionKaraoke) private var amberImmersionKaraoke
    @Environment(\.portraitKaraokeSize) private var portraitKaraokeSize
    @Environment(\.smallKaraokePointSize) private var smallKaraokePointSize
    @AppStorage(PlayerPrefs.immersionTextPaletteKey) private var immersionTextPalette = ""
    // JojoFont.jp applies Dynamic Type; its input must be the unscaled base size.
    // Regular weight (not Bold) keeps karaoke neat like immersion reference screens.
    private static let furiganaSize: CGFloat = 9
    private static let wordSize: CGFloat = 22
    @ScaledMetric(relativeTo: .caption2) private var romajiSize: CGFloat = 11
    @ScaledMetric(relativeTo: .caption2) private var overlayRomajiSize: CGFloat = 10
    @ScaledMetric(relativeTo: .caption2) private var smallRomajiSize = KaraokeSizePreset.smallRomajiSize
    @State private var studySurfaceHeight: CGFloat = 0

    private var isTappable: Bool { token.isDictionaryWord }
    private var classicOnPicture: Bool { onPicture && !amberImmersionKaraoke }
    private var usesStudyStyling: Bool { stablePlaybackHighlight && !classicOnPicture }
    private var surfaceFontSize: CGFloat {
        if !usesStudyStyling { return Self.wordSize }
        return smallKaraokePointSize ?? portraitKaraokeSize?.surfaceSize ?? (onPicture ? 23 : 27)
    }
    private var usesVocabularyCapsule: Bool { onPicture && amberImmersionKaraoke && isTappable }
    private var onLightPaper: Bool { !onPicture && (lightPaper || colorScheme == .light) }
    private var encountered: Bool { encounter.hasEncountered }
    private var underlineColor: Color { VocabularyInk.underline(encountered: encountered, onLightPaper: onLightPaper) }
    private var readingColor: Color {
        usesStudyStyling && !onPicture ? .immersionReading : VocabularyInk.reading(onLightPaper: onLightPaper)
    }
    private var readingShadow: Color { onPicture ? .black.opacity(0.85) : .clear }
    private var overlayGlow: Color {
        let palette = ImmersionTextPalette(storedValue: immersionTextPalette, theme: app.profile.theme)
        return Color(hex: palette.hex)
    }
    var body: some View {
        if isTappable {
            Button(action: onTap) { content }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityText)
                .accessibilityValue(isSpoken ? "Current word" : "")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityHint("Opens the dictionary card")
        } else {
            content
                .accessibilityLabel(accessibilityText)
                .accessibilityHidden(token.isPunctuation)
        }
    }

    private var content: some View {
        VStack(spacing: usesStudyStyling && !onPicture ? 3 : 1) {
            if usesStudyStyling {
                studyRubyRow
            } else {
                rubyRow
                    .padding(.horizontal, isTappable ? 5 : 0)
                    .padding(.vertical, 1)
                    .background { wordBackground }
                    .overlay { spokenOutline }
                    .overlay(alignment: .bottom) { underline }
                    .textGlow(activeGlowColor, level: activeGlowLevel, boosted: isSpoken || pulse)
            }
            if showRomaji && (onPicture || !usesStudyStyling || !token.isPunctuation) {
                Text(token.romaji.isEmpty ? " " : token.romaji)
                    .font(romajiFont)
                    .foregroundStyle(readingColor)
                    .shadow(color: readingShadow, radius: 2, y: 1)
                    .textGlow(activeGlowColor, level: activeGlowLevel, boosted: isSpoken || pulse)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
        }
        .frame(minWidth: usesStudyStyling && !onPicture ? (isTappable ? 28 : 4) : (isTappable ? 40 : 8),
               minHeight: usesStudyStyling && !onPicture ? (portraitKaraokeSize?.minimumRowHeight ?? 44) : 40,
               alignment: usesStudyStyling && !onPicture ? .top : .center)
        .contentShape(Rectangle())
        .overlay(alignment: .top) {
            if let tooltip {
                Text(tooltip)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .frame(maxWidth: 220)
                    .background(.white, in: Capsule())
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                    .offset(y: -42)
                    .allowsHitTesting(false)
            }
        }
    }

    private var studyRubyRow: some View {
        rubyRow
            .padding(.horizontal, isTappable ? (onPicture ? 4 : 2) : 0)
            .padding(.bottom, 4)
            .background(alignment: .bottom) {
                wordBackground.frame(height: studySurfaceHeight > 0 ? studySurfaceHeight + 5 : 0)
            }
            .overlay(alignment: .bottom) {
                spokenOutline.frame(height: studySurfaceHeight > 0 ? studySurfaceHeight + 5 : 0)
            }
            .overlay(alignment: .bottom) {
                if !onPicture { underline.offset(y: -3) }
            }
            .onPreferenceChange(KaraokeSurfaceHeight.self) { studySurfaceHeight = $0 }
    }
    /// Kanji carry their own furigana; okurigana sit beside without a reading overhead.
    private var rubyRow: some View {
        HStack(alignment: .karaokeBaseline, spacing: 0) {
            ForEach(Array(token.rubySegments.enumerated()), id: \.offset) { _, segment in
                VStack(spacing: usesStudyStyling && !onPicture ? 2 : 1) {
                    if showFurigana || (usesStudyStyling && reservesFuriganaSpace) {
                        Text(showFurigana ? (segment.reading ?? " ") : " ")
                            .font(JojoFont.jp(usesStudyStyling ? (portraitKaraokeSize == .small ? KaraokeSizePreset.smallFuriganaSize : 11) : Self.furiganaSize,
                                              relativeTo: .caption2))
                            .foregroundStyle(readingColor)
                            .shadow(color: readingShadow, radius: 2, y: 1)
                            .multilineTextAlignment(.center)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .opacity(showFurigana && segment.reading != nil ? 1 : 0)
                    }
                    Text(segment.text)
                        .font(usesStudyStyling && !onPicture
                            ? .custom(JojoFont.karaokeSemibold, size: surfaceFontSize, relativeTo: .title3)
                            : JojoFont.jp(surfaceFontSize, bold: usesStudyStyling, relativeTo: .title3))
                        .foregroundStyle(VocabularyInk.japanese(onLightPaper: onLightPaper))
                        .shadow(color: onPicture ? .black.opacity(0.45) : .clear, radius: 2, y: 1)
                        // FlowLayout wraps between words. Keep each surface intact
                        // even when a long token needs to fit by itself.
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                        .alignmentGuide(.karaokeBaseline) { $0[.firstTextBaseline] }
                        .background {
                            if usesStudyStyling {
                                GeometryReader { proxy in
                                    Color.clear.preference(key: KaraokeSurfaceHeight.self, value: proxy.size.height)
                                }
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if usesStudyStyling && onPicture { underline.offset(y: 1) }
                        }
                }
            }
        }
    }

    private var romajiFont: Font {
        if onPicture { return usesStudyStyling ? .caption : .system(size: overlayRomajiSize) }
        return .system(size: portraitKaraokeSize == .small ? smallRomajiSize : romajiSize)
    }

    private var wordBackground: some View {
        let shape = RoundedRectangle(cornerRadius: usesStudyStyling ? 5 : 7)
        return ZStack {
            if usesVocabularyCapsule {
                KaraokeContrastPlate(accent: overlayGlow, glow: app.profile.glow)
            }
            shape.inset(by: usesVocabularyCapsule ? 2 : 0)
                .fill(isSelected ? VocabularyInk.selection(onLightPaper: onLightPaper)
                       : highlight ? VocabularyInk.selection(onLightPaper: onLightPaper).opacity(0.22) : .clear)
                .animation(reduceMotion ? nil : .easeInOut(duration: isSelected ? 0.12 : 0.15),
                           value: isSelected)
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var spokenOutline: some View {
        if isSpoken {
            let outline = RoundedRectangle(cornerRadius: usesStudyStyling ? 5 : 7)
                .strokeBorder(VocabularyInk.spoken(onLightPaper: onLightPaper), lineWidth: 2)
            if !stablePlaybackHighlight, let spokenNamespace {
                outline.matchedGeometryEffect(id: "spokenOutline", in: spokenNamespace)
                    .allowsHitTesting(false)
            } else {
                outline.allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var underline: some View {
        if isTappable {
            Capsule()
                .fill(underlineColor)
                .frame(height: 2)
                .padding(.horizontal, 3)
                .offset(y: 2)
                .animation(reduceMotion ? nil : VocabularyInk.encounterAnimation, value: encountered)
                .allowsHitTesting(false)
        }
    }

    private var activeGlowLevel: GlowLevel {
        if usesStudyStyling && !onPicture { return .off }
        return isSpoken || isSelected || app.profile.fullTextGlow ? app.profile.glow : .off
    }

    private var activeGlowColor: Color {
        if isSpoken || pulse { return VocabularyInk.spoken(onLightPaper: onLightPaper) }
        if isSelected { return underlineColor }
        return usesVocabularyCapsule ? overlayGlow : LearningInk.glow
    }
    private var accessibilityText: String {
        var parts = [token.surface]
        if showFurigana, let reading = token.reading { parts.append(reading) }
        if !minimalStyling, isTappable, let meaning = token.definitions.first { parts.append(meaning) }
        if isTappable { parts.append(encounter.title) }
        return parts.joined(separator: ", ")
    }

}

/// Shared by the settings swatches and the maximized portrait subtitle overlay.
struct KaraokeContrastPlate: View {
    let accent: Color
    let glow: GlowLevel

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5)
        shape
            .fill(Color(hex: "#111318").opacity(0.94))
            .overlay { shape.fill(accent.opacity(0.22)) }
            .overlay { shape.strokeBorder(accent.opacity(0.78), lineWidth: 1) }
            .shadow(color: accent.opacity(glow.intensity * 0.36), radius: glow.radius * 0.55)
            .allowsHitTesting(false)
    }
}

private nonisolated struct KaraokeSurfaceHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// A soft playback pulse, separate from layout and disabled by Reduce Motion.
struct KaraokeCursorPulse: ViewModifier {
    var glowEnabled: Bool = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content
        } else {
            content.phaseAnimator([false, true]) { cursor, bright in
                cursor
                    .opacity(bright ? 1 : 0.68)
                    .shadow(color: LearningInk.spoken.opacity(glowEnabled ? (bright ? 0.4 : 0.15) : 0),
                            radius: bright ? 6 : 3)
            } animation: { _ in .easeInOut(duration: 0.75) }
        }
    }
}
