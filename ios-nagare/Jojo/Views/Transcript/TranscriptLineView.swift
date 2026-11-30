import SwiftUI
import UIKit

/// One Japanese line in a wrapping flow of three-tier words, with its English translation beneath.
struct TranscriptLineView: View {
    let clip: Clip
    let lineIndex: Int
    let spokenTokenIndex: Int?
    var highlightSurface: String?
    var pulseTokenIndex: Int?
    var isPulsing: Bool = false
    var tooltip: String?
    var showsTranslation: Bool = true
    var isActive: Bool = true
    /// Compact styling; legacy callers can force JP/EN, furigana, and romaji on.
    var forceDenseAids: Bool = false
    /// Keep the feed's compact styling but use the learner's subtitle and reading settings.
    var respectsProfileDisplay: Bool = false
    /// Time range and a speaker, the way the feed lines are labeled.
    var showsLineTools: Bool = false
    /// The playhead is inside this line (live transcript only).
    var isSpokenLine: Bool = false
    var onReport: (() -> Void)?
    var sentenceMenuPlayer: (any ClipPlayer)? = nil
    var onStudySentence: ((Int) -> Void)?
    var lightPaper: Bool = false

    @Environment(AppModel.self) private var app
    @Environment(WordLookupController.self) private var lookup
    @Environment(\.karaokeOnPicture) private var onPicture
    @Environment(\.portraitKaraokeSize) private var portraitKaraokeSize
    @Environment(\.karaokeSentenceWidth) private var karaokeSentenceWidth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var translationRevealed = false
    @ScaledMetric(relativeTo: .subheadline) private var studyTranslationSize = 15.0
    @ScaledMetric(relativeTo: .footnote) private var smallTranslationSize = 11.0
    private static let smallSizeCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 240
        return cache
    }()

    private var display: SubtitleDisplaySettings {
        if forceDenseAids && !respectsProfileDisplay { return LearningMode.beginner.display }
        return app.profile.subtitleDisplay
    }

    private func sentenceMenu(line: Line, player: any ClipPlayer) -> some View {
        let range = player.sentenceRange(at: lineIndex)
        let isLooping = range != nil && player.loopRange == range

        return Menu {
            if let onStudySentence {
                Button("Study sentence", systemImage: "text.book.closed") { onStudySentence(lineIndex) }
            }
            if line.tokens.contains(where: \.tappable) {
                Button("Save words from this sentence", systemImage: "rectangle.stack.badge.plus") {
                    if app.saveLine(clip: clip, lineIndex: lineIndex) > 0 { Haptics.success() }
                }
            }
            Section("Karaoke display") {
                Toggle("Furigana", isOn: readingAid(app.profile.furiganaMode != .off) {
                    app.setFuriganaMode($0 ? .on : .off)
                })
                Toggle("Romaji", isOn: readingAid(app.profile.showRomaji) {
                    app.setShowRomaji($0)
                })
                Toggle("English translation", isOn: readingAid(app.profile.subtitleDisplay.english != .hidden) {
                    app.setEnglishVisibility($0 ? .shown : .hidden)
                })
            }
            if let range {
                Button("Replay sentence", systemImage: "backward.end") {
                    Haptics.selection()
                    if !isLooping { player.setLoop(nil) }
                    player.seek(to: range.lowerBound)
                    player.play()
                }
                Button(isLooping ? "Stop looping sentence" : "Loop sentence", systemImage: "repeat") {
                    Haptics.selection()
                    if player.loopRange == range {
                        player.setLoop(nil)
                    } else {
                        player.setLoop(range)
                        player.seek(to: range.lowerBound)
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .rotationEffect(.degrees(90))
                .font(.system(size: onPicture ? 16 : 19, weight: .semibold))
                .foregroundStyle(onPicture ? Color.white : Color.immersionSentenceMenu)
                .frame(width: sentenceMenuWidth, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sentence options")
        .accessibilityHint(line.text)
    }

    private var sentenceMenuWidth: CGFloat { respectsProfileDisplay && !onPicture ? 34 : 44 }

    private func readingAid(_ enabled: @autoclosure @escaping () -> Bool,
                            set: @escaping (Bool) -> Void) -> Binding<Bool> {
        Binding(get: enabled, set: { value in
            withAnimation(reduceMotion ? nil : Motion.karaokeAids) { set(value) }
        })
    }

    var body: some View {
        if let line = clip.lines[safe: lineIndex] {
            let groups = wrappedTokenGroups(for: line)
            HStack(alignment: .top, spacing: 2) {
            VStack(alignment: .leading, spacing: respectsProfileDisplay && !onPicture ? 9 : (forceDenseAids ? Spacing.s : Spacing.m)) {
                if display.japanese {
                    // Words wrap naturally. A long sentence may occupy several visual rows;
                    // its translation stays after the completed Japanese sentence.
                    FlowLayout(spacing: wordSpacing,
                               lineSpacing: wrappedRowSpacing) {
                        ForEach(Array(groups.enumerated()), id: \.offset) { _, indices in
                            HStack(alignment: .karaokeBaseline, spacing: 0) {
                                ForEach(indices, id: \.self) { index in
                                    karaokeTokenCell(line.tokens[index], index: index)
                                }
                            }
                        }
                    }
                    .environment(\.smallKaraokePointSize, smallPointSize(for: line, groups: groups))
                }
                if showsTranslation && !line.translation.isEmpty && display.english != .hidden {
                    if display.english == .shown || translationRevealed {
                        translationText(line.translation)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if display.english == .onTap {
                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) { translationRevealed.toggle() }
                        } label: {
                            Label(translationRevealed ? "Hide English" : "Show English",
                                  systemImage: translationRevealed ? "eye.slash" : "eye")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .frame(minHeight: 44)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Reveals the stored translation for this sentence")
                    }
                }
                if showsLineTools {
                    HStack(spacing: 8) {
                        Text("\(formatClock(line.start)) – \(formatClock(line.end))")
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        if !line.hasWordTiming {
                            Text("Sentence sync")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Highlighting follows the sentence, not each word")
                        }
                        Spacer(minLength: 8)
                        Button {
                            Haptics.selection()
                            SpeechService.shared.speak(line.text)
                        } label: {
                            Image(systemName: "speaker.wave.2")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(LearningInk.spoken)
                                .frame(width: 36, height: 36)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Hear this line")
                        if let onReport {
                            Button {
                                Haptics.selection()
                                onReport()
                            } label: {
                                Image(systemName: "flag")
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 36, height: 36)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Report an issue with this transcript line")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if line.tokens.contains(where: \.isDictionaryWord) {
                if let player = sentenceMenuPlayer {
                    sentenceMenu(line: line, player: player)
                        .opacity(!respectsProfileDisplay || isActive ? 1 : 0)
                        .allowsHitTesting(!respectsProfileDisplay || isActive)
                        .accessibilityHidden(respectsProfileDisplay && !isActive)
                } else if respectsProfileDisplay {
                    Color.clear.frame(width: sentenceMenuWidth, height: 44)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            }
            .padding(.leading, leadingInset(for: line))
            .overlay(alignment: .leading) {
                // Sentence-timed lines: the whole line is the karaoke cursor.
                if sentenceSynced(line) {
                    if respectsProfileDisplay && !onPicture {
                        Capsule()
                            .fill(VocabularyInk.spoken(onLightPaper: lightPaper))
                            .frame(width: 2, height: 13)
                            .frame(maxHeight: .infinity, alignment: .topLeading)
                            .offset(x: -7, y: 6)
                            .accessibilityHidden(true)
                    } else {
                        Capsule()
                            .fill(LearningInk.spoken)
                            .frame(width: 3)
                            .padding(.vertical, 2)
                            .transition(.opacity)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                if (!respectsProfileDisplay || onPicture) && sentenceSynced(line) {
                    sentenceCursor
                        .allowsHitTesting(false)
                }
            }
            .opacity(respectsProfileDisplay || isActive ? 1 : (onPicture ? 0.42 : 0.72))
            .animation(respectsProfileDisplay ? nil : .easeOut(duration: 0.2), value: isActive)
            .onChange(of: display.english) { _, _ in translationRevealed = false }
            .onChange(of: line) { _, _ in translationRevealed = false }
            .onChange(of: "\(clip.id):\(lineIndex)") { _, _ in translationRevealed = false }
        }
    }

    @ViewBuilder
    private var sentenceCursor: some View {
        let outline = RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(LearningInk.spoken, lineWidth: 1.8)
        if respectsProfileDisplay { outline }
        else { outline.modifier(KaraokeCursorPulse(glowEnabled: app.profile.glow != .off)) }
    }

    private func sentenceSynced(_ line: Line) -> Bool {
        isSpokenLine && !line.hasWordTiming
    }

    private func translationText(_ translation: String) -> some View {
        Text(translation)
            .font(forceDenseAids ? .footnote : .subheadline)
            .font(respectsProfileDisplay ? .system(size: portraitKaraokeSize == .small ? smallTranslationSize : studyTranslationSize) : nil)
            .fontWeight(.regular)
            .foregroundStyle(respectsProfileDisplay
                ? (onPicture ? .white : Color.immersionTranslation)
                : (lightPaper ? Color(hex: "#454545") : LearningInk.english(onPicture: onPicture)))
            .multilineTextAlignment(.leading)
            .lineSpacing(respectsProfileDisplay && portraitKaraokeSize != .small ? 3 : 0)
            .shadow(color: onPicture ? .black.opacity(0.5) : .clear, radius: 2, y: 1)
            .textGlow(
                onPicture ? Color.white : LearningInk.glow,
                level: (!respectsProfileDisplay || onPicture) && app.profile.fullTextGlow ? app.profile.glow : .off
            )
    }

    private var wordSpacing: CGFloat {
        if portraitKaraokeSize == .small { return 5 }
        return respectsProfileDisplay ? (onPicture ? 5 : 8) : 4
    }

    private var wrappedRowSpacing: CGFloat {
        portraitKaraokeSize == .small ? 6 : (respectsProfileDisplay ? 10 : 12)
    }

    private func leadingInset(for line: Line) -> CGFloat {
        showsLineTools || ((!respectsProfileDisplay || onPicture) && !line.hasWordTiming) ? 10 : 0
    }

    private func smallPointSize(for line: Line, groups: [[Int]]) -> CGFloat? {
        guard portraitKaraokeSize == .small, !dynamicTypeSize.isAccessibilitySize,
              karaokeSentenceWidth > 0 else { return nil }
        let menuWidth = line.tokens.contains(where: \.isDictionaryWord) ? sentenceMenuWidth + 2 : 0
        let width = karaokeSentenceWidth - menuWidth - leadingInset(for: line)
        guard width > 0 else { return nil }
        let display = display
        let key = "\(line.hashValue):\(Int(width)):\(display.furiganaMode):\(display.romaji):\(dynamicTypeSize)" as NSString
        if let cached = Self.smallSizeCache.object(forKey: key) { return CGFloat(cached.doubleValue) }
        let size = measureSmallPointSize(for: line, groups: groups, width: width, display: display)
        Self.smallSizeCache.setObject(NSNumber(value: Double(size)), forKey: key)
        return size
    }

    private func measureSmallPointSize(for line: Line, groups: [[Int]], width: CGFloat,
                                       display: SubtitleDisplaySettings) -> CGFloat {
        let semibold = JojoFont.karaokeSemibold
        let regular = FontRegistry.fontName(bold: false)
        let readingSize = KaraokeSizePreset.smallFuriganaSize
        let reading = UIFont(name: regular, size: readingSize) ?? .systemFont(ofSize: readingSize)
        let roman = UIFont.systemFont(ofSize: KaraokeSizePreset.smallRomajiSize)
        let ruby = line.tokens.map(\.rubySegments)
        for size in [KaraokeSizePreset.small.surfaceSize, 15, 14, 13] {
            let font = UIFont(name: semibold, size: size) ?? .systemFont(ofSize: size, weight: .semibold)
            var rows = 1
            var occupied: CGFloat = 0
            for indices in groups {
                let groupWidth = indices.reduce(CGFloat(0)) { partial, index in
                    let token = line.tokens[index]
                    let surface = ruby[index].reduce(CGFloat(0)) { sum, segment in
                        let glyphs = segment.text.size(withAttributes: [.font: font]).width
                        let guide = display.furiganaMode == .off ? 0
                            : (segment.reading ?? "").size(withAttributes: [.font: reading]).width
                        return sum + max(glyphs, guide)
                    }
                    let romaji = display.romaji ? token.romaji.size(withAttributes: [.font: roman]).width : 0
                    let cellWidth = token.isDictionaryWord ? max(28, max(surface + 4, romaji))
                        : max(4, max(surface, romaji))
                    return partial + ceil(cellWidth)
                }
                if occupied > 0 && occupied + wordSpacing + groupWidth > width {
                    rows += 1
                    occupied = groupWidth
                } else {
                    occupied += (occupied > 0 ? wordSpacing : 0) + groupWidth
                }
                if rows > 3 { break }
            }
            if rows <= 3 { return size }
        }
        return 13
    }

    /// Keep Japanese closing punctuation attached to the word before it when the sentence wraps.
    private func wrappedTokenGroups(for line: Line) -> [[Int]] {
        var groups: [[Int]] = []
        for index in line.tokens.indices {
            if line.tokens[index].isPunctuation, !groups.isEmpty {
                groups[groups.count - 1].append(index)
            } else {
                groups.append([index])
            }
        }
        return groups
    }

    private func karaokeTokenCell(_ token: Token, index: Int) -> some View {
        KaraokeTokenCell(
            token: token,
            isSelected: lookup.isSelected(clipId: clip.id, lineIndex: lineIndex, tokenIndex: index),
            isSpoken: spokenTokenIndex == index,
            highlight: highlightSurface.map { matches(token, $0) } ?? false,
            pulse: isPulsing && pulseTokenIndex == index,
            tooltip: pulseTokenIndex == index ? tooltip : nil,
            furiganaMode: display.furiganaMode,
            showRomaji: display.romaji,
            minimalStyling: display.minimalJapanese,
            stablePlaybackHighlight: respectsProfileDisplay,
            lightPaper: lightPaper,
            reservesFuriganaSpace: display.furiganaMode != .off,
            gloss: showsInlineGloss ? inlineGloss(for: token, index: index) : nil,
            anchor: KaraokeWordAnchor(clipID: clip.id, lineIndex: lineIndex, tokenIndex: index),
            tracksWordFrame: respectsProfileDisplay && spokenTokenIndex == index,
            anchorClipID: clip.id,
            onTap: {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) {
                    lookup.select(token: token, tokenIndex: index, lineIndex: lineIndex, clip: clip, app: app)
                }
            }
        )
    }

    private func matches(_ token: Token, _ query: String) -> Bool {
        SearchMatcher.tokenMatches(token, query: query)
    }

    /// Inline glosses only in Beginner (or when every reading aid is on).
    private var showsInlineGloss: Bool {
        // The feed already shows the sentence translation. Inserting a different
        // gloss under each spoken word changes wrapping and makes the card jump.
        !respectsProfileDisplay && (display.learningMode == .beginner
            || (display.furigana && display.romaji && display.english == .shown))
    }

    private func inlineGloss(for token: Token, index: Int) -> String? {
        guard token.tappable else { return nil }
        let active = spokenTokenIndex == index
        guard active else { return nil }
        if let grammar = GrammarFormNotes.note(for: token) {
            return grammar.meaning
        }
        return token.definitions.first
    }
}

/// One karaoke token plus its optional inline gloss and frame reporting.
/// A dedicated view type with explicit properties keeps the transcript line's
/// body inside the compiler's type-checking budget.
private struct KaraokeTokenCell: View {
    let token: Token
    let isSelected: Bool
    let isSpoken: Bool
    let highlight: Bool
    let pulse: Bool
    let tooltip: String?
    let furiganaMode: FuriganaMode
    let showRomaji: Bool
    let minimalStyling: Bool
    let stablePlaybackHighlight: Bool
    let lightPaper: Bool
    let reservesFuriganaSpace: Bool
    /// Beginner-only gloss under the spoken word; nil reserves no space.
    let gloss: String?
    let anchor: KaraokeWordAnchor
    let tracksWordFrame: Bool
    let anchorClipID: String
    let onTap: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.karaokeOnPicture) private var onPicture

    var body: some View {
        let mark = app.vocabularyMark(for: token)
        VStack(spacing: 1) {
            TokenView(
                token: token,
                isSelected: isSelected,
                isSpoken: isSpoken,
                encounter: mark.encounter,
                highlight: highlight,
                pulse: pulse,
                tooltip: tooltip,
                showFurigana: furiganaMode.shows(for: mark.reviewState),
                showRomaji: showRomaji,
                minimalStyling: minimalStyling,
                stablePlaybackHighlight: stablePlaybackHighlight,
                reservesFuriganaSpace: reservesFuriganaSpace,
                lightPaper: lightPaper,
                onTap: onTap
            )
            if let gloss {
                Text(gloss)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(LearningInk.english)
                    .textGlow(
                        onPicture ? Color.white : LearningInk.glow,
                        level: app.profile.fullTextGlow ? app.profile.glow : .off
                    )
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: 120)
            }
        }
        .id(anchor)
        .background {
            if tracksWordFrame {
                GeometryReader { geometry in
                    Color.clear.preference(
                        key: KaraokeWordGeometryPreference.self,
                        value: KaraokeWordGeometry(
                            anchor: anchor,
                            frame: geometry.frame(in: .named(KaraokeWordAnchor.spaceName(for: anchorClipID)))
                        )
                    )
                }
            }
        }
    }
}
