import SwiftUI
import SwiftData

struct ReviewSessionConfig: Identifiable {
    let id = UUID()
    let title: String
    let keys: [String]
    var deckID: String? = nil
}

/// Flashcard session with source context and the existing review scheduler.
struct ReviewSessionView: View {
    let config: ReviewSessionConfig

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var allWords: [SavedWord]
    @State private var queue: [String] = []
    @State private var total: Int = 0
    @State private var completed: Int = 0
    @State private var goodCount: Int = 0
    @State private var showAllDefs: Bool = false
    @State private var isFinished: Bool = false
    @State private var playing: Clip?
    @State private var revealed: Bool = false
    @State private var flipAngle: Double = 0
    @State private var showGoodPulse: Bool = false
    @State private var isRating = false
    @State private var flashcardStudySegmentStartedAt: Date?

    private var current: SavedWord? {
        guard let key = queue.first else { return nil }
        return allWords.first { $0.key == key }
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                topBar
                if isFinished {
                    ReviewCompleteView(reviewed: total, good: goodCount) { dismiss() }
                        .transition(.scale(scale: 0.9).combined(with: .opacity))
                } else if let word = current {
                    Group {
                        if revealed {
                            ScrollView {
                                flipCard(for: word)
                                    .padding(.horizontal, Spacing.l)
                                    .padding(.vertical, Spacing.s)
                            }
                        } else {
                            flipCard(for: word)
                                .padding(.horizontal, Spacing.l)
                                .padding(.vertical, Spacing.s)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .id(word.key)
                    .transition(.asymmetric(
                        insertion: .modifier(
                            active: ReviewCardDeal(degrees: 26, offsetY: 46, scale: 0.94, opacity: 0),
                            identity: ReviewCardDeal(degrees: 0, offsetY: 0, scale: 1, opacity: 1)
                        ),
                        removal: .modifier(
                            active: ReviewCardDeal(degrees: -20, offsetY: -40, scale: 0.92, opacity: 0),
                            identity: ReviewCardDeal(degrees: 0, offsetY: 0, scale: 1, opacity: 1)
                        )
                    ))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if revealed {
                        answerButtons(for: word)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                } else {
                    Spacer()
                    ProgressView()
                    Spacer()
                }
            }

            if showGoodPulse {
                GoodCheckPulse(known: allWords.filter { $0.state == .known }.count)
                    .transition(.opacity)
                    .zIndex(2)
                    .allowsHitTesting(false)
            }
        }
        .background { ReviewStageBackground() }
        .animation(reduceMotion ? nil : Motion.cardFlip, value: revealed)
        .onAppear {
            app.isReviewSessionActive = true
            resumeFlashcardStudyTimer()
            guard queue.isEmpty, !isFinished else { return }
            let available = Set(allWords.map(\.key))
            var seen = Set<String>()
            queue = config.keys.filter { available.contains($0) && seen.insert($0).inserted }
            total = queue.count
            isFinished = queue.isEmpty
            track("review_started", props: ["count": String(total)])
        }
        .onDisappear {
            pauseFlashcardStudyTimer()
            app.isReviewSessionActive = false
            app.lastReviewEndedAt = Date()
        }
        .onChange(of: playing?.id) { _, clipId in
            if clipId == nil { resumeFlashcardStudyTimer() }
            else { pauseFlashcardStudyTimer() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { resumeFlashcardStudyTimer() }
            else { pauseFlashcardStudyTimer() }
        }
        .onChange(of: allWords.map(\.key)) { _, keys in
            let available = Set(keys)
            queue.removeAll { !available.contains($0) }
            total = completed + queue.count
            if queue.isEmpty { isFinished = true }
        }
        .onChange(of: queue.first) { _, _ in
            revealed = false
            flipAngle = 0
            showAllDefs = false
        }
        .fullScreenCover(item: $playing) { clip in
            ClipPlayerScreen(clip: clip, startLine: current?.contextLineIndex, loopLine: true)
        }
    }

    private func resumeFlashcardStudyTimer() {
        guard scenePhase == .active, playing == nil, flashcardStudySegmentStartedAt == nil else { return }
        flashcardStudySegmentStartedAt = Date()
    }

    private func pauseFlashcardStudyTimer() {
        guard let startedAt = flashcardStudySegmentStartedAt else { return }
        flashcardStudySegmentStartedAt = nil
        app.addFlashcardStudy(seconds: Date().timeIntervalSince(startedAt))
    }

    private var topBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(FlashcardInk.ink)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Close review")
                Text(config.title)
                    .font(.headline)
                    .foregroundStyle(FlashcardInk.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            HStack(spacing: 10) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(FlashcardInk.ink.opacity(0.14))
                        Capsule().fill(Color.jojoOrange)
                            .frame(width: proxy.size.width * (total == 0 ? 0 : Double(completed) / Double(total)))
                            .animation(.spring(response: 0.5, dampingFraction: 0.8), value: completed)
                    }
                }
                .frame(height: 8)
                Text("\(min(completed + (isFinished ? 0 : 1), total))/\(total)")
                    .font(.subheadline.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(FlashcardInk.muted)
                    .contentTransition(.numericText())
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.top, Spacing.s)
        .padding(.bottom, 4)
    }

    private func flipCard(for word: SavedWord) -> some View {
        ZStack {
            if flipAngle < 90 {
                frontFace(word)
                    .opacity(revealed ? 0 : 1)
            }
            if flipAngle > 90 {
                backFace(word)
                    .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
            }
        }
        .modifier(CardTurnModifier(angle: flipAngle))
        .onTapGesture {
            guard !revealed else { return }
            Haptics.light()
            withAnimation(reduceMotion ? nil : Motion.cardFlip) {
                flipAngle = 180
                revealed = true
            }
        }
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(revealed ? "Card revealed" : "Tap to reveal")
    }

    private func frontFace(_ word: SavedWord) -> some View {
        FlashcardHero(
            surface: word.surface,
            reading: app.profile.showFurigana ? word.primaryReading : "",
            romaji: app.profile.showRomaji ? word.romaji : "",
            pos: word.pos,
            jlpt: word.jlpt,
            hint: "Tap to reveal",
            sourceLabel: sourceLabel(for: word),
            encounter: app.vocabularyMark(for: word).encounter
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sourceLabel(for word: SavedWord) -> String? {
        guard let clip = app.clip(id: word.contextClipId) else { return nil }
        return "from \(clip.channelName)"
    }

    private func backFace(_ word: SavedWord) -> some View {
        KikuFlashcardBack(word: word, remembered: showGoodPulse, onPlayClip: { playing = $0 })
    }

    private func answerButtons(for word: SavedWord) -> some View {
        let next = SRS.goodInterval(fromStep: word.intervalStepIndex)
        return VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    answer(word, good: false)
                } label: {
                    ReviewGradeButton(title: "Again", interval: SRS.againLabel, good: false)
                }
                Button {
                    answer(word, good: true)
                } label: {
                    ReviewGradeButton(title: "Good", interval: SRS.label(next), good: true)
                }
            }
            .buttonStyle(PressableStyle())
            .disabled(isRating)
        }
        .padding(.horizontal, Spacing.l)
        .padding(.top, Spacing.s)
        .padding(.bottom, Spacing.m)
    }

    private func answer(_ word: SavedWord, good: Bool) {
        guard !isRating, queue.first == word.key else { return }
        isRating = true
        good ? Haptics.success() : Haptics.soft()
        guard app.answer(word, good: good, deckID: config.deckID) else {
            total = completed
            queue.removeAll()
            isRating = false
            isFinished = true
            return
        }

        if good {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.58)) { showGoodPulse = true }
            Task {
                try? await Task.sleep(for: .milliseconds(560))
                withAnimation(.easeOut(duration: 0.2)) { showGoodPulse = false }
                if queue.first == word.key { advance(good: true) }
                else { isRating = false }
            }
        } else {
            advance(good: false)
        }
    }

    private func advance(good: Bool) {
        var reset = Transaction()
        reset.disablesAnimations = true
        withTransaction(reset) {
            showAllDefs = false
            revealed = false
            flipAngle = 0
        }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.26)) {
            completed += 1
            if good { goodCount += 1 }
            queue.removeFirst()
            isRating = false
            if queue.isEmpty {
                isFinished = true
                DailyPlanProgress.mark(.review)
                Haptics.success()
                track("review_completed", props: ["count": String(total), "good": String(goodCount)])
            }
        }
    }
}

/// Shrinks a flashcard so the word, context, and clip all stay above the rating buttons.
struct FittedFlashcard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let scale = contentHeight > 1 ? min(1, geo.size.height / contentHeight) : 1
            content()
                .frame(width: geo.size.width, alignment: .top)
                .fixedSize(horizontal: false, vertical: true)
                .background {
                    GeometryReader { inner in
                        Color.clear
                            .preference(key: FlashcardHeightKey.self, value: inner.size.height)
                    }
                }
                .scaleEffect(scale, anchor: .top)
                .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                .onPreferenceChange(FlashcardHeightKey.self) { height in
                    guard height > 1, abs(height - contentHeight) > 0.5 else { return }
                    contentHeight = height
                }
        }
    }
}

private struct FlashcardHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

/// One review card: the word plate, definitions, and the sentence it came from.
struct KikuFlashcardBack: View {
    let word: SavedWord
    /// Onboarding practice speaks the line. Review opens the clip.
    var playsClip: Bool = true
    /// Green check on the scene after Good.
    var remembered: Bool = false
    var onPlayClip: (Clip) -> Void

    @Environment(AppModel.self) private var app

    var body: some View {
        let defs = Array(word.displayDefinitions(mode: app.profile.dictionary).prefix(2))
        let clip = app.clip(id: word.contextClipId)
        let line = clip?.lines[safe: word.contextLineIndex]
        VStack(alignment: .leading, spacing: 16) {
            FlashcardHero(
                surface: word.surface,
                reading: app.profile.showFurigana ? word.primaryReading : "",
                romaji: app.profile.showRomaji ? word.romaji : "",
                pos: word.pos,
                jlpt: word.jlpt,
                sourceLabel: clip.map { "from \($0.channelName)" },
                encounter: playsClip ? app.vocabularyMark(for: word).encounter : nil
            )
            if playsClip {
                contextSection(clip: clip, translation: word.contextTranslation ?? line?.translation)
                definitionsSection(defs)
            } else {
                definitionsSection(defs)
                contextSection(clip: clip, translation: line?.translation)
            }
            // The scene itself, bottom of the card like the Kiku reference: a real frame
            // from the video with a play ring, above the rating buttons.
            if let clip, clip.hasPlayableVideo {
                clipScene(clip: clip)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    @ViewBuilder
    private func contextSection(clip: Clip?, translation: String?) -> some View {
        if !word.contextSentence.isEmpty {
            FlashcardSectionTitle(title: playsClip ? "Sentence context" : "Context", systemImage: "text.bubble.fill")
            contextCard(clip: clip, translation: translation)
        }
    }

    @ViewBuilder
    private func definitionsSection(_ definitions: [String]) -> some View {
        if !definitions.isEmpty {
            FlashcardSectionTitle(title: "Definition", systemImage: "book.closed.fill")
            ForEach(Array(definitions.enumerated()), id: \.offset) { index, definition in
                FlashcardDefinitionRow(number: index + 1, tag: word.pos, text: definition)
            }
        }
    }

    private var sentenceNote: String {
        let stored = word.contextNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !stored.isEmpty { return stored }
        guard !word.gloss.isEmpty else { return "" }
        let named = word.primaryReading.isEmpty ? word.surface : "\(word.surface) (\(word.primaryReading))"
        return "In this sentence, \(named) means “\(word.gloss)”."
    }

    private func contextCard(clip: Clip?, translation: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if !sentenceNote.isEmpty {
                Text(sentenceNote)
                    .font(.subheadline)
                    .foregroundStyle(FlashcardInk.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(4)
            }
            HStack(alignment: .top, spacing: 10) {
                if clip == nil {
                    // No clip behind this word: the line stays speakable.
                    Button {
                        SpeechService.shared.speak(word.contextSentence)
                    } label: {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.sakuraPink)
                            .frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("Play this line")
                }
                VStack(alignment: .leading, spacing: 6) {
                    if playsClip, let line = clip?.lines[safe: word.contextLineIndex], line.text == word.contextSentence {
                        VocabularySentenceText(tokens: line.tokens, size: 20, baseColor: FlashcardInk.ink)
                    } else {
                        HighlightedSentence(
                            sentence: word.contextSentence,
                            target: word.contextSurface.isEmpty ? word.surface : word.contextSurface,
                            size: 20,
                            baseColor: FlashcardInk.ink
                        )
                    }
                    if let translation, !translation.isEmpty {
                        Text(translation)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(FlashcardInk.muted)
                            .fixedSize(horizontal: false, vertical: true)
                            .lineLimit(3)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(FlashcardInk.row, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(playsClip ? Color.cardStroke : Color.sakuraPink.opacity(0.45), lineWidth: 1)
        )
        .overlay(alignment: .bottomTrailing) {
            if !playsClip {
                HStack(spacing: -4) {
                    Blossom(size: 22, color: Color.sakuraPinkLight)
                    Blossom(size: 14, color: Color.sakuraPink)
                }
                .padding(8)
                .allowsHitTesting(false)
            }
        }
    }

    /// Full-width scene from the clip: real video frame, play ring, green check on Good.
    private func clipScene(clip: Clip) -> some View {
        Button {
            if playsClip {
                onPlayClip(clip)
            } else {
                SpeechService.shared.speak(word.contextSentence)
            }
        } label: {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay { ClipVideoStill(clip: clip) }
                .overlay(alignment: .topTrailing) {
                    if remembered {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(Color.spokenGreen)
                            .background(Circle().fill(.white).padding(2))
                            .padding(8)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playsClip ? "Watch this line" : "Play this line")
    }
}

/// Night or cream stage behind a review session. Sakura uses the temple scene; purple and orange use their own glow.
struct ReviewStageBackground: View {
    var body: some View {
        ZStack {
            FlashcardInk.page
            if JojoPalette.scheme == .dark, JojoPalette.theme == .sakura {
                JojoBrandBackground(scene: .templeDusk, showsHills: false, showsPetals: true)
                    .opacity(0.72)
            } else {
                RadialGradient(
                    colors: [Color.sakuraPink.opacity(JojoPalette.scheme == .dark ? 0.38 : 0.22), .clear],
                    center: .init(x: 0.9, y: 0.08),
                    startRadius: 8,
                    endRadius: 380
                )
                RadialGradient(
                    colors: [Color.sakuraPinkLight.opacity(0.55), .clear],
                    center: .init(x: 0.05, y: 0.85),
                    startRadius: 8,
                    endRadius: 280
                )
                BrandPetalField(
                    tint: Color.sakuraPinkLight,
                    density: JojoPalette.scheme == .dark ? .lush : .sparse
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Compact mascot branding shared with the feed and Explore.
struct ReviewWordmark: View {
    var body: some View {
        JojoBrandIcon(size: 40)
    }
}

/// The glowing word plate: reading, kanji, romaji, part of speech, level, and Jojo.
struct FlashcardHero: View {
    let surface: String
    let reading: String
    let romaji: String
    let pos: String
    let jlpt: String?
    var hint: String? = nil
    /// e.g. "from a food vlog" — always show the clip the word came from.
    var sourceLabel: String? = nil
    var encounter: VocabularyEncounter?

    @Environment(AppModel.self) private var app

    var body: some View {
        let glow = app.profile.glow
        return ZStack(alignment: .bottomTrailing) {
            VStack(spacing: 8) {
                HStack {
                    readingPill
                    Spacer(minLength: 0)
                    Blossom(size: 18, color: Color.sakuraPink)
                        .opacity(0.9)
                }
                Text(surface)
                    .vocabularyUnderline(encounter, light: JojoPalette.scheme == .light)
                    .font(JojoFont.jp(56, bold: true, relativeTo: .largeTitle))
                    .foregroundStyle(FlashcardInk.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.4)
                    .frame(maxWidth: .infinity)
                    .textGlow(Color.sakuraPink, level: glow)
                if !romaji.isEmpty {
                    Text(romaji.uppercased())
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .tracking(2)
                        .foregroundStyle(FlashcardInk.ink.opacity(0.92))
                }
                if let sourceLabel, !sourceLabel.isEmpty {
                    Label(sourceLabel, systemImage: "play.rectangle.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.sakuraPink)
                        .labelStyle(.titleAndIcon)
                }
                if let hint {
                    Text(hint)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(FlashcardInk.muted)
                        .padding(.top, 4)
                } else {
                    HStack(spacing: 8) {
                        if !pos.isEmpty {
                            Text(pos)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(FlashcardInk.posInk)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(FlashcardInk.posFill, in: Capsule())
                        }
                        if let jlpt, !jlpt.isEmpty {
                            Text(jlpt)
                                .font(.caption.weight(.bold))
                                .foregroundStyle(Color.jlptPillText)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 5)
                                .background(Color.jlptPill, in: Capsule())
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 16)
            .padding(.trailing, 64)

            JojoMascot(height: 112, floats: false, pose: .peek)
                .offset(x: 6, y: 18)
                .allowsHitTesting(false)
        }
        .background(FlashcardInk.plate, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.sakuraPink.opacity(glow == .off ? 0.35 : 0.9), lineWidth: 1.5)
        )
        .shadow(color: Color.sakuraPink.opacity(0.45 * glow.intensity), radius: glow == .off ? 0 : 16, y: glow == .off ? 0 : 4)
        .chromeGlow(Color.sakuraPink, level: glow, radius: 14)
    }

    private var readingPill: some View {
        Button {
            SpeechService.shared.speak(surface)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 13, weight: .bold))
                if !reading.isEmpty {
                    Text(reading)
                        .font(JojoFont.jp(16, relativeTo: .body))
                }
                Image(systemName: "waveform")
                    .font(.system(size: 12, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minHeight: 34)
            .background(Color.sakuraButton, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Play pronunciation")
    }
}

private struct FlashcardSectionTitle: View {
    let title: String
    let systemImage: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
                .font(.subheadline.weight(.bold))
            Text(title)
                .font(.subheadline.weight(.bold))
            Rectangle()
                .fill(Color.sakuraPink.opacity(0.35))
                .frame(height: 1)
        }
        .foregroundStyle(Color.sakuraPink)
    }
}

private struct FlashcardDefinitionRow: View {
    let number: Int
    let tag: String
    let text: String

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text("\(number)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Color.sakuraButton, in: Circle())
            if !tag.isEmpty {
                Text(tag)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(FlashcardInk.posInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(FlashcardInk.posFill, in: Capsule())
            }
            Text(text)
                .font(.body.weight(.semibold))
                .foregroundStyle(FlashcardInk.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .background(FlashcardInk.row, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.sakuraPink.opacity(0.28), lineWidth: 1)
        )
    }
}

/// Again is the pale accent. Good is the solid accent ramp. Both follow sakura, lavender, or orange.
struct ReviewGradeButton: View {
    let title: String
    let interval: String
    var good: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: good ? "face.smiling" : "face.frowning")
                .font(.system(size: 26, weight: .medium))
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                    .font(.title3.weight(.bold))
                Text(interval)
                    .font(.subheadline.weight(.semibold))
                    .opacity(0.85)
            }
        }
        .foregroundStyle(good ? Color.white : FlashcardInk.againInk)
        .frame(maxWidth: .infinity, minHeight: 72)
        .background {
            if good {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(FlashcardInk.goodA)
            } else {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(FlashcardInk.againFill)
            }
        }
        .shadow(color: good ? FlashcardInk.goodA.opacity(0.35) : .clear, radius: 10, y: 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), next review in \(interval)")
    }
}

/// Colors for the review card. Sakura and Amber each have a white-page set and a night set.
enum FlashcardInk {
    static var page: Color { JojoPalette.color(
        sakuraLight: "#FFFFFF", sakuraDark: "#07060E",
        amberLight: "#FFFFFF", amberDark: "#100C08"
    ) }
    static var plate: Color { JojoPalette.color(
        sakuraLight: "#FFFFFF", sakuraDark: "#1A1022",
        amberLight: "#FFFFFF", amberDark: "#1C140E"
    ) }
    static var row: Color { JojoPalette.color(
        sakuraLight: "#FFF0F6", sakuraDark: "#2A1A32",
        amberLight: "#FFF4E8", amberDark: "#2A1C12"
    ) }
    /// Word and definition type. Near-black on the white page for every accent.
    static var ink: Color { JojoPalette.color(
        sakuraLight: "#1C1C1E", sakuraDark: "#FFFFFF",
        amberLight: "#1C1C1E", amberDark: "#FFFFFF"
    ) }
    static var muted: Color { JojoPalette.color(
        sakuraLight: "#6B5E66", sakuraDark: "#C7C7CC",
        amberLight: "#6B5E52", amberDark: "#C7C7CC"
    ) }
    static var againFill: Color { JojoPalette.color(
        sakuraLight: "#F8D0E4", sakuraDark: "#F7C6DE",
        amberLight: "#F8E0C4", amberDark: "#F6D4AE"
    ) }
    static var againInk: Color { JojoPalette.color(
        sakuraLight: "#C2186A", sakuraDark: "#A01458",
        amberLight: "#C45C00", amberDark: "#8A3E00"
    ) }
    static var goodA: Color { JojoPalette.color(
        sakuraLight: "#FF4D8D", sakuraDark: "#FF4D8D",
        amberLight: "#FF7A00", amberDark: "#FF7A00"
    ) }
    static var goodB: Color { JojoPalette.color(
        sakuraLight: "#FF7EB8", sakuraDark: "#FF7EB8",
        amberLight: "#FF9A3C", amberDark: "#FFB020"
    ) }
    static var posFill: Color { JojoPalette.color(
        sakuraLight: "#F3D0E6", sakuraDark: "#5C2A6A",
        amberLight: "#F8E0C4", amberDark: "#6B3A12"
    ) }
    static var posInk: Color { JojoPalette.color(
        sakuraLight: "#7A2460", sakuraDark: "#F6D6EA",
        amberLight: "#8A3E00", amberDark: "#FFE0B8"
    ) }
}

/// A card turn that lifts at the midpoint, so the reveal reads as a flip rather than a flat spin.
struct CardTurnModifier: ViewModifier, Animatable {
    var angle: Double

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        let turn = sin(angle * .pi / 180)
        content
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.52)
            .rotation3DEffect(.degrees(-7 * turn), axis: (x: 1, y: 0, z: 0), perspective: 0.8)
            .scaleEffect(1 - 0.045 * turn)
            .shadow(color: Color.sakuraPink.opacity(0.18 + 0.32 * turn), radius: 10 + 18 * turn, y: 6 + 8 * turn)
    }
}

/// The next card is dealt in; the answered card lifts away. Neither one un-flips.
struct ReviewCardDeal: ViewModifier, Animatable {
    var degrees: Double
    var offsetY: CGFloat
    var scale: CGFloat
    var opacity: Double

    var animatableData: AnimatablePair<AnimatablePair<Double, CGFloat>, AnimatablePair<CGFloat, Double>> {
        get { AnimatablePair(AnimatablePair(degrees, offsetY), AnimatablePair(scale, opacity)) }
        set {
            degrees = newValue.first.first
            offsetY = newValue.first.second
            scale = newValue.second.first
            opacity = newValue.second.second
        }
    }

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(degrees), axis: (x: 0, y: 1, z: 0), perspective: 0.7)
            .scaleEffect(scale)
            .offset(y: offsetY)
            .opacity(opacity)
    }
}

private struct GoodCheckPulse: View {
    var known: Int
    @State private var scale: CGFloat = 1.65
    @State private var glow: CGFloat = 1

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 84, weight: .bold))
                .foregroundStyle(Color.goodBackground)
                .scaleEffect(scale)
                .shadow(color: Color.goodBackground.opacity(0.55 * glow), radius: 28)
            Text("\(known)")
                .font(.system(size: 34, weight: .bold, design: .rounded))
                .foregroundStyle(Color.goodBackground)
                .contentTransition(.numericText(value: Double(known)))
            Text(known == 1 ? "word you know" : "words you know")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
        }
        .onAppear {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) {
                scale = 1
                glow = 0.35
            }
        }
    }
}

private struct ReviewCompleteView: View {
    let reviewed: Int
    let good: Int
    let onDone: () -> Void
    @State private var appeared: Bool = false

    var body: some View {
        VStack(spacing: Spacing.l) {
            Spacer()
            ZStack {
                Circle().fill(Color.jojoOrangeSoft).frame(width: 170, height: 170)
                    .scaleEffect(appeared ? 1 : 0.4)
                JojoMascot(height: 180, pose: .cheer)
                    .scaleEffect(appeared ? 1 : 0.2)
                if appeared { ConfettiBurst(count: 22, radius: 110) }
            }
            Text("Session complete")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
            Text("\(reviewed) cards reviewed · \(good) remembered")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("流れに乗ってる! You're in the flow.")
                .font(JojoFont.jp(16, relativeTo: .body))
                .foregroundStyle(.secondary)
            Spacer()
            Button("Back to Vocab", action: onDone)
                .buttonStyle(PrimaryButtonStyle())
                .padding(.horizontal, Spacing.l)
                .padding(.bottom, Spacing.l)
        }
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.55)) { appeared = true }
        }
    }
}
