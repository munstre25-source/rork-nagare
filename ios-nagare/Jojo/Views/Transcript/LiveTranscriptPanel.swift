import SwiftUI

/// Persistent transcript under the video. Auto-follows the current line; the green cursor tracks each spoken word.
struct LiveTranscriptPanel: View {
    let clip: Clip
    let currentLine: Int
    let spokenToken: Int?
    var isPlaying: Bool = false
    var currentTime: Double = 0
    var pulseTokenIndex: Int?
    var isPulsing: Bool = false
    var tooltip: String?
    var onlyCurrentLine: Bool = false
    /// Keep feed typography compact; legacy callers can also force every aid on.
    var forceDenseAids: Bool = false
    /// The immersive feed keeps compact typography while honoring Profile display choices.
    var respectsProfileDisplay: Bool = false
    var onReportLine: ((Int) -> Void)?
    /// Bounded feed viewport with a persistent, smoothly following transcript.
    var windowMode: Bool = false
    var showsLineTools: Bool = true
    /// Portrait shorts: clear plate so a bottom gradient can show through the words.
    var onPicture: Bool = false
    var sentenceMenuPlayer: (any ClipPlayer)? = nil
    var onStudySentence: ((Int) -> Void)?

    var seekRevision = 0
    var playbackRate = 1.0

    @Environment(WordLookupController.self) private var lookup
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.amberImmersionKaraoke) private var amberImmersionKaraoke
    @Environment(\.karaokeReadingBottomInset) private var readingBottomInset
    @Environment(\.karaokeQuickToggleInGutter) private var quickToggleInGutter
    @Environment(\.portraitKaraokeSize) private var portraitKaraokeSize
    @Namespace private var spokenNamespace
    @AppStorage(PlayerPrefs.followsKaraokeKey) private var automaticFollow = true
    @AppStorage(PlayerPrefs.karaokeQuickControlsExpandedKey) private var quickControlsExpanded = false
    @State private var isBrowsing = false
    @State private var lastScrollTarget: KaraokeWordAnchor?
    @State private var needsReanchor = false
    @State private var hasContentAbove = false
    @State private var focusNearTop = true
    @State private var focusNearBottom = true
    private var followsPlayback: Bool { automaticFollow && !isBrowsing }

    var body: some View {
        Group {
            if windowMode {
                feedTranscript
            } else if onlyCurrentLine {
                lineStack
                    .padding(.horizontal, Spacing.l)
                    .padding(.top, tooltip == nil ? Spacing.m : 48)
                    .padding(.bottom, Spacing.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        lineStack
                            .padding(.horizontal, Spacing.l)
                            .padding(.top, tooltip == nil ? Spacing.l : 48)
                            .padding(.bottom, Spacing.l)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: currentLine) { _, newValue in
                        guard lookup.selection == nil else { return }
                        withAnimation(Motion.lineAdvance) {
                            proxy.scrollTo(newValue, anchor: .top)
                        }
                    }
                    .onAppear { proxy.scrollTo(currentLine, anchor: .top) }
                }
            }
        }
        .background(windowMode || onPicture ? Color.clear : Color.bgSurfaceDark)
        .environment(\.spokenTokenNamespace, windowMode ? nil : spokenNamespace)
        .environment(\.karaokeOnPicture, onPicture)
    }

    private var feedTranscript: some View {
        VStack(spacing: 0) {
            if (!onPicture || amberImmersionKaraoke) && (!quickToggleInGutter || quickControlsExpanded) {
                KaraokeQuickControls(automaticFollow: $automaticFollow, onPicture: onPicture,
                                     showsToggle: !quickToggleInGutter) {
                    isBrowsing = false
                }
                .disabled(sentenceMenuPlayer == nil)
            }
            GeometryReader { viewport in
                scrollingTranscript(in: viewport.size)
                    .preference(key: KaraokeViewportPreference.self, value: [
                        clip.id: viewport.frame(in: .named(KaraokeViewportPreference.pageSpace(for: clip.id)))
                    ])
            }
        }
        .padding(.bottom, readingBottomInset)
        .clipped()
    }

    private var clampedCurrentLine: Int {
        guard !clip.lines.isEmpty else { return 0 }
        return min(max(0, currentLine), clip.lines.count - 1)
    }

    private func scrollingTranscript(in size: CGSize) -> some View {
        let sidePadding: CGFloat = onPicture ? 8 : (size.width < 375 ? 14 : 16)
        let viewportSpace = KaraokeWordAnchor.spaceName(for: clip.id)
        return ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: !followsPlayback) {
                LazyVStack(alignment: .leading, spacing: onPicture ? 16 : 22) {
                    ForEach(clip.lines.indices, id: \.self) { index in
                        windowLine(index)
                            .padding(.vertical, onPicture ? 3 : 0)
                            .id(index)
                    }
                }
                .padding(.horizontal, sidePadding)
                .padding(.top, tooltip == nil ? 10 : 40)
                // The final sentence can settle clear of the bottom edge.
                .padding(.bottom, onPicture ? max(14, size.height * 0.32) : max(44, size.height * 0.48))
                .onGeometryChange(for: Bool.self) { geometry in
                    geometry.frame(in: .named(viewportSpace)).minY < -2
                } action: { scrolled in
                    hasContentAbove = scrolled
                }
                .modifier(KaraokeSizeZoom(size: portraitKaraokeSize))
            }
            .coordinateSpace(name: viewportSpace)
            .environment(\.karaokeSentenceWidth, max(0, size.width - 2 * sidePadding))
            .scrollBounceBehavior(.basedOnSize)
            .scrollDisabled(lookup.isPresented)
            .mask {
                VStack(spacing: 0) {
                    if !onPicture && hasContentAbove && (!followsPlayback || !focusNearTop) {
                        LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: .bottom)
                            .frame(height: min(16, size.height * 0.12))
                    }
                    Rectangle().fill(.white)
                    if followsPlayback ? !focusNearBottom : !onPicture {
                        LinearGradient(colors: [.white, .clear], startPoint: .top, endPoint: .bottom)
                            .frame(height: onPicture ? min(26, size.height) : min(44, size.height * 0.26))
                    }
                }
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 8).onChanged { value in
                    if abs(value.translation.height) > abs(value.translation.width) {
                        isBrowsing = true
                    }
                }
            )
            .overlay(alignment: .bottomTrailing) {
                if automaticFollow && isBrowsing && !lookup.isPresented {
                    Button("Follow playback", systemImage: "location") {
                        automaticFollow = true
                        isBrowsing = false
                        snapToSentence(proxy)
                    }
                    .font(.footnote.weight(.semibold))
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(8)
                }
            }
            .onPreferenceChange(KaraokeWordGeometryPreference.self) { geometry in
                guard followsPlayback, !lookup.isPresented, let geometry,
                      geometry.anchor.clipID == clip.id, geometry.anchor.lineIndex == clampedCurrentLine,
                      size.height > 16, !geometry.frame.isEmpty, geometry.frame.midY.isFinite else { return }
                let focusY = geometry.frame.midY
                let inBand = focusY >= size.height * 0.20 && focusY <= size.height * 0.65
                let alignSentenceTop = !onPicture && geometry.anchor.tokenIndex == nil
                    && geometry.frame.height > size.height
                let canReadOpening = clampedCurrentLine == 0 && geometry.frame.minY >= 0
                    && (focusY < size.height * 0.20 || alignSentenceTop)
                if inBand || canReadOpening {
                    needsReanchor = false
                    return
                }
                guard geometry.anchor != lastScrollTarget else { return }
                lastScrollTarget = geometry.anchor
                let duration = onPicture ? (playbackRate > 1.25 ? 0.20 : 0.32)
                    : min(0.35, max(0.14, 0.32 / max(1, playbackRate)))
                let animation = reduceMotion || needsReanchor || !isPlaying ? nil : Animation.easeInOut(duration: duration)
                needsReanchor = false
                withAnimation(animation) {
                    if geometry.anchor.tokenIndex == nil {
                        proxy.scrollTo(clampedCurrentLine, anchor: alignSentenceTop ? .top : sentenceFocusAnchor)
                    } else {
                        proxy.scrollTo(geometry.anchor, anchor: UnitPoint(x: 0, y: onPicture ? 0.52 : 0.48))
                    }
                }
            }
            .onPreferenceChange(ActiveKaraokeSentenceFrame.self) { frame in
                focusNearTop = frame.map { $0.minY < 20 && $0.maxY > 0 } ?? true
                focusNearBottom = frame.map { $0.maxY >= size.height - (onPicture ? 32 : 44) } ?? true
            }
            .onChange(of: currentLine) { old, new in
                // A contiguous transition is handled by the measured row. Large jumps
                // may land outside the lazy stack's currently laid out rows.
                if followsPlayback, !lookup.isPresented, abs(new - old) > 1 {
                    snapToSentence(proxy)
                }
            }
            .onChange(of: seekRevision) { _, _ in
                if followsPlayback, !lookup.isPresented { snapToSentence(proxy) }
            }
            .onChange(of: clip.id) { _, _ in
                isBrowsing = false
                if followsPlayback { snapToSentence(proxy) }
            }
            .onChange(of: automaticFollow) { _, enabled in
                if enabled {
                    isBrowsing = false
                    snapToSentence(proxy)
                }
            }
            .onChange(of: size) { _, _ in
                if onPicture && followsPlayback && !lookup.isPresented {
                    snapToSentence(proxy)
                } else {
                    lastScrollTarget = nil
                }
            }
            .onAppear { snapToSentence(proxy) }
        }
    }

    private var sentenceFocusAnchor: UnitPoint {
        onPicture ? .center : UnitPoint(x: 0, y: 0.48)
    }

    private func snapToSentence(_ proxy: ScrollViewProxy) {
        lastScrollTarget = nil
        needsReanchor = true
        proxy.scrollTo(clampedCurrentLine, anchor: clampedCurrentLine == 0 ? .top : sentenceFocusAnchor)
    }

    private func windowLine(_ index: Int) -> some View {
        let isCurrent = index == clampedCurrentLine
        return TranscriptLineView(
            clip: clip,
            lineIndex: index,
            spokenTokenIndex: isCurrent ? spokenToken : nil,
            pulseTokenIndex: isCurrent ? pulseTokenIndex : nil,
            isPulsing: isPulsing,
            tooltip: isCurrent ? tooltip : nil,
            showsTranslation: true,
            isActive: isCurrent || lookup.selection?.lineIndex == index,
            forceDenseAids: forceDenseAids,
            respectsProfileDisplay: respectsProfileDisplay,
            showsLineTools: showsLineTools,
            isSpokenLine: isPlayingLine(index),
            onReport: { onReportLine?(index) },
            sentenceMenuPlayer: sentenceMenuPlayer,
            onStudySentence: onStudySentence,
            lightPaper: !onPicture && JojoPalette.scheme == .light
        )
        .opacity(onPicture && !amberImmersionKaraoke && followsPlayback && !isCurrent
                 && lookup.selection?.lineIndex != index ? 0.38 : 1)
        .background {
            if isCurrent {
                GeometryReader { geometry in
                    let frame = geometry.frame(in: .named(KaraokeWordAnchor.spaceName(for: clip.id)))
                    Color.clear.preference(
                        key: KaraokeWordGeometryPreference.self,
                        value: KaraokeWordGeometry(
                            anchor: KaraokeWordAnchor(clipID: clip.id, lineIndex: index, tokenIndex: nil),
                            frame: frame
                        )
                    )
                    .preference(key: ActiveKaraokeSentenceFrame.self, value: frame)
                }
            }
        }
    }

    private var lineStack: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            ForEach(visibleLines, id: \.self) { index in
                TranscriptLineView(
                    clip: clip,
                    lineIndex: index,
                    spokenTokenIndex: index == currentLine ? spokenToken : nil,
                    pulseTokenIndex: index == currentLine ? pulseTokenIndex : nil,
                    isPulsing: isPulsing,
                    tooltip: index == currentLine ? tooltip : nil,
                    isActive: index == currentLine || lookup.selection?.lineIndex == index,
                    forceDenseAids: forceDenseAids,
                    respectsProfileDisplay: respectsProfileDisplay,
                    isSpokenLine: isPlayingLine(index),
                    onReport: { onReportLine?(index) }
                )
                .id(index)
            }
        }
    }

    private func isPlayingLine(_ index: Int) -> Bool {
        guard index == currentLine, let line = clip.lines[safe: index] else { return false }
        return currentTime >= line.start && currentTime < line.end
    }

    private var visibleLines: [Int] {
        onlyCurrentLine ? [currentLine] : Array(clip.lines.indices)
    }
}

private struct KaraokeReadingBottomInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct KaraokeQuickToggleInGutterKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PortraitKaraokeSizeKey: EnvironmentKey {
    static let defaultValue: KaraokeSizePreset? = nil
}

private struct KaraokeSentenceWidthKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

private struct SmallKaraokePointSizeKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

extension EnvironmentValues {
    var karaokeReadingBottomInset: CGFloat {
        get { self[KaraokeReadingBottomInsetKey.self] }
        set { self[KaraokeReadingBottomInsetKey.self] = newValue }
    }

    var karaokeQuickToggleInGutter: Bool {
        get { self[KaraokeQuickToggleInGutterKey.self] }
        set { self[KaraokeQuickToggleInGutterKey.self] = newValue }
    }

    var portraitKaraokeSize: KaraokeSizePreset? {
        get { self[PortraitKaraokeSizeKey.self] }
        set { self[PortraitKaraokeSizeKey.self] = newValue }
    }

    var karaokeSentenceWidth: CGFloat {
        get { self[KaraokeSentenceWidthKey.self] }
        set { self[KaraokeSentenceWidthKey.self] = newValue }
    }

    var smallKaraokePointSize: CGFloat? {
        get { self[SmallKaraokePointSizeKey.self] }
        set { self[SmallKaraokePointSizeKey.self] = newValue }
    }
}

/// Shared namespace so the spoken green outline can slide between tokens.
private struct SpokenTokenNamespaceKey: EnvironmentKey {
    static let defaultValue: Namespace.ID? = nil
}

private struct KaraokeOnPictureKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var spokenTokenNamespace: Namespace.ID? {
        get { self[SpokenTokenNamespaceKey.self] }
        set { self[SpokenTokenNamespaceKey.self] = newValue }
    }

    /// Portrait karaoke band: force white ink regardless of light/dark paper theme.
    var karaokeOnPicture: Bool {
        get { self[KaraokeOnPictureKey.self] }
        set { self[KaraokeOnPictureKey.self] = newValue }
    }
}

/// Stable identities let the scroll view reveal wrapped words without replacing the sentence.
nonisolated struct KaraokeWordAnchor: Hashable, Sendable {
    let clipID: String
    let lineIndex: Int
    let tokenIndex: Int?

    static func spaceName(for clipID: String) -> String { "karaoke-viewport-" + clipID }
}

nonisolated struct KaraokeWordGeometry: Equatable, Sendable {
    let anchor: KaraokeWordAnchor
    let frame: CGRect
}

nonisolated struct KaraokeWordGeometryPreference: PreferenceKey {
    static let defaultValue: KaraokeWordGeometry? = nil
    static func reduce(value: inout KaraokeWordGeometry?, nextValue: () -> KaraokeWordGeometry?) {
        guard let next = nextValue() else { return }
        if value?.anchor.tokenIndex == nil || next.anchor.tokenIndex != nil { value = next }
    }
}

nonisolated struct KaraokeViewportPreference: PreferenceKey {
    static func pageSpace(for clipID: String) -> String { "karaoke-page-\(clipID)" }

    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private nonisolated struct ActiveKaraokeSentenceFrame: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let next = nextValue() { value = next }
    }
}
