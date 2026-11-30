import SwiftUI

nonisolated struct SavedStudySentence: Codable, Identifiable, Sendable {
    let clipID: String
    let lineIndex: Int
    let start: Double
    let text: String
    let translation: String
    let channel: String

    var id: String { "\(clipID)#\(start)#\(text)" }

    init(clip: Clip, lineIndex: Int, line: Line) {
        clipID = clip.id
        self.lineIndex = lineIndex
        start = line.start.isFinite ? line.start : 0
        text = line.text
        translation = line.translation
        channel = clip.channelName
    }

    func sourceIndex(in clip: Clip) -> Int? {
        if let line = clip.lines[safe: lineIndex], line.text == text, abs(line.start - start) < 0.1 { return lineIndex }
        return clip.lines.indices
            .filter { clip.lines[$0].text == text && clip.lines[$0].start.isFinite }
            .min { abs(clip.lines[$0].start - start) < abs(clip.lines[$1].start - start) }
    }
}

struct SentenceStudyRequest: Identifiable {
    let player: any ClipPlayer
    let lineIndex: Int
    var id: Int { lineIndex }
}

struct SentenceStudyView: View {
    let player: any ClipPlayer
    @State var lineIndex: Int

    @Environment(AppModel.self) private var app
    @Environment(PlaybackCoordinator.self) private var coordinator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var originalPlayback: PlaybackSnapshot?
    @State private var loops = false

    private struct PlaybackSnapshot {
        let wasPlaying: Bool
        let rate: Double
        let loop: ClosedRange<Double>?
        let completion: (() -> Void)?
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let line = player.clip.lines[safe: lineIndex] {
                    let sentence = SavedStudySentence(clip: player.clip, lineIndex: lineIndex, line: line)
                    let saved = app.savedSentences.contains { $0.id == sentence.id }
                    VStack(alignment: .leading, spacing: 20) {
                        sentenceHeader(line)
                        playbackControls
                        Button(saved ? "Remove saved sentence" : "Save sentence",
                               systemImage: saved ? "bookmark.fill" : "bookmark") {
                            Haptics.selection()
                            app.toggleSavedSentence(sentence)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                        languageNotes(line)
                    }
                    .padding(20)
                    .id(lineIndex)
                }
            }
            .background(Color.studyPage)
            .navigationTitle("Study sentence")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .onAppear(perform: beginStudy)
        .onDisappear(perform: endStudy)
        .onChange(of: player.currentTime) { _, time in
            guard !loops, player.playbackRequested,
                  let range = player.sentenceRange(at: lineIndex), time >= range.upperBound else { return }
            player.pause()
        }
    }

    private func sentenceHeader(_ line: Line) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("Sentence \(lineIndex + 1) of \(player.clip.lines.count)")
                .font(.caption.weight(.bold))
                .foregroundStyle(Color.studyAccent)
            VocabularySentenceText(tokens: line.tokens, size: 25, bold: true)
                .accessibilityAddTraits(.isHeader)
            if app.profile.showRomaji {
                let romaji = line.tokens.filter { !$0.isPunctuation }.map(\.romaji).filter { !$0.isEmpty }
                if !romaji.isEmpty {
                    Text(romaji.joined(separator: " ")).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if !line.translation.isEmpty {
                Text(line.translation).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 14))
    }

    private var playbackControls: some View {
        let range = player.sentenceRange(at: lineIndex)
        return VStack(alignment: .leading, spacing: 8) {
            if let range {
                let fraction = (player.currentTime - range.lowerBound) / (range.upperBound - range.lowerBound)
                ProgressView(value: max(0, min(1, fraction)))
                    .tint(Color.studyAccent)
                    .accessibilityLabel("Sentence playback position")
            }
            HStack(spacing: 4) {
                transport("Previous sentence", symbol: "backward.end.fill") { selectLine(lineIndex - 1) }
                    .disabled(lineIndex == 0)
                transport(loops ? "Stop looping" : "Loop sentence", symbol: "repeat") { toggleLoop() }
                    .foregroundStyle(loops ? Color.studyAccent : Color.primary)
                    .accessibilityAddTraits(loops ? .isSelected : [])
                    .disabled(range == nil)
                transport(player.playbackRequested ? "Pause sentence" : "Play sentence",
                          symbol: player.playbackRequested ? "pause.fill" : "play.fill") {
                    if player.playbackRequested { player.pause() } else { replay() }
                }
                .disabled(range == nil)
                transport("Replay sentence", symbol: "arrow.counterclockwise") { replay() }
                    .disabled(range == nil)
                transport("Next sentence", symbol: "forward.end.fill") { selectLine(lineIndex + 1) }
                    .disabled(lineIndex + 1 >= player.clip.lines.count)
            }
            Menu {
                ForEach([0.5, 0.75, 1.0, 1.25, 1.5], id: \.self) { rate in
                    Button {
                        player.setRate(rate)
                    } label: {
                        if player.rate == rate {
                            Label(rateLabel(rate), systemImage: "checkmark")
                        } else {
                            Text(rateLabel(rate))
                        }
                    }
                }
            } label: {
                Label("\(rateLabel(player.rate)) speed", systemImage: "speedometer")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
        }
    }

    private func transport(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            Image(systemName: symbol)
                .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(title)
    }

    private func rateLabel(_ rate: Double) -> String {
        "\(rate.formatted(.number.precision(.fractionLength(0...2))))×"
    }

    @ViewBuilder
    private func languageNotes(_ line: Line) -> some View {
        let notes = line.tokens.compactMap { GrammarFormNotes.note(for: $0) }
        let grammar = notes.enumerated().filter { index, note in !notes.prefix(index).contains(note) }
        let vocabulary = line.tokens.filter { $0.tappable && !$0.isPunctuation && !GrammarFormNotes.isGrammarOnly($0) }
        if !grammar.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Grammar").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(grammar, id: \.offset) { _, note in
                    LabeledContent(note.form, value: note.meaning)
                        .font(.subheadline)
                }
            }
        }
        if !vocabulary.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Vocabulary").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(Array(vocabulary.enumerated()), id: \.offset) { _, token in
                    let explanation = app.lexicon.instantExplanation(for: token)
                    let meaning = explanation?.displayDefinitions(mode: app.profile.dictionary).first
                    VStack(alignment: .leading, spacing: 4) {
                        Text(token.dictionaryForm)
                            .vocabularyUnderline(app.vocabularyMark(for: token).encounter, light: colorScheme == .light)
                            .font(JojoFont.jp(17, bold: true, relativeTo: .body))
                        if !token.dictionaryReading.isEmpty && token.dictionaryReading != token.dictionaryForm {
                            Text(token.dictionaryReading).font(.caption).foregroundStyle(.secondary)
                        }
                        if let meaning { Text(meaning).font(.subheadline) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.card, in: RoundedRectangle(cornerRadius: 10))
                }
            }
        }
    }

    private func beginStudy() {
        guard originalPlayback == nil else { return }
        originalPlayback = PlaybackSnapshot(wasPlaying: player.playbackRequested, rate: player.rate,
                                            loop: player.loopRange, completion: player.onFinished)
        player.pause()
        player.onFinished = {}
        player.setLoop(nil)
        if let range = player.sentenceRange(at: lineIndex) { player.seek(to: range.lowerBound) }
    }

    private func endStudy() {
        guard let originalPlayback else { return }
        self.originalPlayback = nil
        guard coordinator.activeClipId == player.clip.id else { return }
        player.pause()
        player.onFinished = originalPlayback.completion
        player.setLoop(originalPlayback.loop)
        if player.rate != originalPlayback.rate { player.setRate(originalPlayback.rate) }
        if originalPlayback.wasPlaying { player.play() }
    }

    private func selectLine(_ index: Int) {
        guard player.clip.lines.indices.contains(index) else { return }
        let wasPlaying = player.playbackRequested
        lineIndex = index
        player.setLoop(nil)
        guard let range = player.sentenceRange(at: index) else { player.pause(); return }
        if loops { player.setLoop(range) }
        player.seek(to: range.lowerBound)
        if wasPlaying { player.play() }
    }

    private func toggleLoop() {
        guard let range = player.sentenceRange(at: lineIndex) else { return }
        loops.toggle()
        player.setLoop(loops ? range : nil)
        if loops { replay() }
    }

    private func replay() {
        guard let range = player.sentenceRange(at: lineIndex) else { return }
        player.seek(to: range.lowerBound)
        player.play()
    }
}

struct SavedSentencesView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var playback: SavedSentencePlayback?

    private struct SavedSentencePlayback: Identifiable {
        let clip: Clip
        let lineIndex: Int
        var id: String { "\(clip.id)#\(lineIndex)" }
    }

    var body: some View {
        NavigationStack {
            List {
                ForEach(app.savedSentences) { sentence in
                    VStack(alignment: .leading, spacing: 8) {
                        if let clip = app.clip(id: sentence.clipID), let index = sentence.sourceIndex(in: clip),
                           let line = clip.lines[safe: index] {
                            VocabularySentenceText(tokens: line.tokens, size: 19, bold: true)
                        } else {
                            Text(sentence.text).font(JojoFont.jp(19, bold: true, relativeTo: .headline))
                        }
                        if !sentence.translation.isEmpty {
                            Text(sentence.translation).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if !sentence.channel.isEmpty {
                            Text(sentence.channel).font(.caption).foregroundStyle(.secondary)
                        }
                        if let clip = app.clip(id: sentence.clipID), clip.hasPlayableVideo,
                           let index = sentence.sourceIndex(in: clip) {
                            Button("Replay source sentence", systemImage: "play.rectangle") {
                                playback = SavedSentencePlayback(clip: clip, lineIndex: index)
                            }
                            .buttonStyle(.borderless)
                            .frame(minHeight: 44)
                        }
                    }
                    .swipeActions {
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            app.toggleSavedSentence(sentence)
                        }
                    }
                }
            }
            .overlay {
                if app.savedSentences.isEmpty {
                    ContentUnavailableView("No saved sentences", systemImage: "bookmark",
                                           description: Text("Save a sentence from its karaoke options."))
                }
            }
            .navigationTitle("Saved sentences")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .fullScreenCover(item: $playback) { target in
                ClipPlayerScreen(clip: target.clip, startLine: target.lineIndex, loopLine: true)
            }
        }
    }
}
