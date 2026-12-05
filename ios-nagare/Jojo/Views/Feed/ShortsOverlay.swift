import SwiftUI

/// Shorts title row drawn on the picture (Kiku): avatar, title, channel. Always white on a scrim.
struct ShortsHeader: View {
    let clip: Clip

    var body: some View {
        HStack(spacing: 10) {
            ChannelAvatar(clip: clip)
            VStack(alignment: .leading, spacing: 1) {
                Text(clip.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(clip.channelName)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        .accessibilityElement(children: .combine)
    }
}

/// The default portrait rail and the original maximized immersion controls.
struct ShortsRail: View {
    let clip: Clip
    let player: (any ClipPlayer)?
    var expanded: Bool
    var compact = false
    var onInfo: (() -> Void)?
    var onToggleSize: (() -> Void)?
    var onPresentationChange: (Bool) -> Void = { _ in }

    @Environment(AppModel.self) private var app
    @Environment(PlaybackCoordinator.self) private var coordinator
    @AppStorage(PlayerPrefs.followsKaraokeKey) private var followsPlayback = true
    @AppStorage(PlayerPrefs.subtitlesHiddenKey) private var subtitlesHidden = false
    @State private var showsPlayerSettings = false

    private var controlSize: CGFloat { expanded ? 42 : 44 }
    private var iconSize: CGFloat { expanded ? 18 : 24 }

    private var rateLabel: String {
        switch coordinator.preferredRate {
        case 0.75: "0.75x"
        case 0.5: "0.5x"
        default: "1x"
        }
    }

    var body: some View {
        VStack(spacing: expanded ? 6 : 0) {
            if expanded || !compact {
                Button(action: changeSpeed) {
                    controlChrome(
                        Text(rateLabel)
                            .font(expanded ? .caption.weight(.heavy) : .subheadline.weight(.semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .foregroundStyle(.white)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Playback speed")
                .accessibilityValue(rateLabel)
                railButton(
                    app.isLiked(clip.id) ? "heart.fill" : "heart",
                    tint: app.isLiked(clip.id) ? .videoControlAccent : .white,
                    label: app.isLiked(clip.id) ? "Unlike video" : "Like video",
                    action: toggleLike
                )
                railButton(
                    app.isFavorite(clip.id) ? "bookmark.fill" : "bookmark",
                    tint: app.isFavorite(clip.id) ? .videoControlAccent : .white,
                    label: app.isFavorite(clip.id) ? "Remove bookmark" : "Bookmark clip",
                    action: toggleBookmark
                )
            }

            if expanded {
                if let onInfo {
                    railButton("info.circle", tint: .white, label: "Clip info", action: onInfo)
                }
                SubtitlesToggleButton(tint: .white, activeTint: Color.videoControlAccent,
                                      size: iconSize, width: controlSize, onPicture: true)
                    .frame(height: controlSize)
                PlayerSettingsButton(clip: clip, player: player, tint: .white, size: iconSize,
                                     width: controlSize, onPicture: true, showsMaximizedCaptionControls: true,
                                     onPresentationChange: onPresentationChange)
                    .frame(height: controlSize)
            } else {
                optionsMenu
            }

            if let onToggleSize {
                railButton("viewfinder",
                           tint: .white, label: expanded ? "Normal video size" : "Focus on the video",
                           sizeState: expanded) {
                    onToggleSize()
                }
            }
        }
        .shadow(color: .black.opacity(expanded ? 0.4 : 0.65), radius: expanded ? 6 : 4, y: 1)
        .onChange(of: showsPlayerSettings) { _, shown in
            onPresentationChange(shown)
            if shown { coordinator.pauseForPopup() } else { coordinator.resumeAfterPopupIfNeeded() }
        }
        .sheet(isPresented: $showsPlayerSettings) {
            PlayerSettingsSheet(clip: clip, currentLine: player?.currentLineIndex ?? 0, showsSubtitleSize: true)
        }
    }

    private var optionsMenu: some View {
        Menu {
            if compact {
                Button(app.isLiked(clip.id) ? "Unlike video" : "Like video", systemImage: "heart", action: toggleLike)
                Button(app.isFavorite(clip.id) ? "Remove bookmark" : "Bookmark clip",
                       systemImage: "bookmark", action: toggleBookmark)
                Button("Playback speed · \(rateLabel)", systemImage: "speedometer", action: changeSpeed)
            }
            Button(subtitlesHidden ? "Show subtitles" : "Hide subtitles", systemImage: "captions.bubble") {
                Haptics.selection()
                subtitlesHidden.toggle()
            }
            Menu("Reading aids", systemImage: "captions.bubble") {
                Picker("Furigana", selection: Binding(
                    get: { app.profile.furiganaMode }, set: { app.setFuriganaMode($0) }
                )) {
                    ForEach(FuriganaMode.allCases) { mode in Text(mode.title).tag(mode) }
                }
                Toggle("Romaji", isOn: Binding(
                    get: { app.profile.showRomaji }, set: { app.setShowRomaji($0) }
                ))
                Picker("English", selection: Binding(
                    get: { app.profile.subtitleDisplay.english }, set: { app.setEnglishVisibility($0) }
                )) {
                    ForEach(EnglishVisibility.allCases) { mode in Text(mode.title).tag(mode) }
                }
                Toggle("Follow playback", isOn: $followsPlayback)
            }
            if let onInfo {
                Button("Clip info", systemImage: "info.circle", action: onInfo)
            }
            Button("Player settings", systemImage: "slider.horizontal.3") { showsPlayerSettings = true }
        } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Playback options")
    }

    private func changeSpeed() {
        Haptics.selection()
        coordinator.cycleRate()
    }

    private func toggleLike() {
        Haptics.light()
        withAnimation(.snappy) { _ = app.toggleLike(clip.id) }
    }

    private func toggleBookmark() {
        Haptics.light()
        withAnimation(.snappy) { _ = app.toggleFavorite(clip.id) }
    }

    private func railButton(_ system: String, tint: Color, label: String,
                            sizeState: Bool? = nil, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            controlChrome(
                Group {
                    if let sizeState {
                        VideoSizeGlyph(expanded: sizeState, size: iconSize)
                    } else {
                        Image(systemName: system)
                            .font(.system(size: iconSize, weight: expanded ? .semibold : .medium))
                    }
                }
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private func controlChrome(_ label: some View) -> some View {
        let target = label.frame(width: controlSize, height: controlSize).contentShape(Rectangle())
        if expanded {
            target.modifier(VideoControlSurface())
        } else {
            target
        }
    }
}

/// Bottom-left of a Short: share and time, with a hairline progress along the picture's edge.
struct ShortsBottomBar: View {
    let clip: Clip
    let player: (any ClipPlayer)?

    private var progress: Double {
        let duration = max(player?.duration ?? clip.durationSec, 0.001)
        return min(1, max(0, (player?.currentTime ?? 0) / duration))
    }

    private var shareText: String {
        if let url = clip.youtubeURL {
            return "Learning Japanese with “\(clip.title)” on Jojo 流れ \(url.absoluteString)"
        }
        return "Learning Japanese with “\(clip.title)” on Jojo 流れ"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                ShareLink(item: shareText) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .modifier(VideoControlSurface())
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Share clip")
                Text("\(formatClock(player?.currentTime ?? 0)) / \(formatClock(player?.duration ?? clip.durationSec))")
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.videoControlBackground, in: Capsule())
                    .accessibilityLabel("Elapsed time")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.22))
                    Rectangle()
                        .fill(Color.videoControlAccent)
                        .frame(width: max(2, proxy.size.width * progress))
                }
            }
            .frame(height: 2.5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// One quiet entry point for subtitle help on both landscape clips and Shorts.
struct TranscriptDisplayMenu: View {
    var tint: Color = .secondary
    var compact: Bool = false
    var onPicture: Bool = false
    var onPresentationChange: (Bool) -> Void = { _ in }

    @Environment(AppModel.self) private var app
    @State private var showsSettings = false

    var body: some View {
        Button {
            Haptics.selection()
            showsSettings = true
        } label: {
            Image(systemName: "captions.bubble")
                .font(.system(size: compact ? 19 : 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: compact ? 44 : 34, height: 44)
                .contentShape(Rectangle())
                .modifier(VideoControlSurface(onPicture: onPicture))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Subtitle help")
        .accessibilityValue(app.profile.subtitleDisplay.learningMode?.title ?? "Custom")
        .accessibilityHint("Opens learning modes, English, furigana, romaji and word lookup")
        .onChange(of: showsSettings) { _, presented in onPresentationChange(presented) }
        .sheet(isPresented: $showsSettings, onDismiss: {
            app.completeSubtitleSetup()
        }) {
            SubtitleLearningSettingsSheet()
        }
    }
}

/// Bottom of a Short: thin progress, time, and the YouTube Shorts source mark.
struct ShortsFooter: View {
    let clip: Clip
    let player: (any ClipPlayer)?
    var onPicture: Bool = true
    var sourceMark: String = "Shorts"
    var showsSourceMark: Bool = true
    var inlineClock: Bool = false

    private var ink: Color { onPicture ? .white : .primary }
    private var activeInk: Color { onPicture ? .videoControlAccent : .designOrange }

    private var progress: Double {
        let duration = max(player?.duration ?? clip.durationSec, 0.001)
        return min(1, max(0, (player?.currentTime ?? 0) / duration))
    }

    var body: some View {
        Group {
            if inlineClock {
                HStack(spacing: 8) {
                    ShortsClock(clip: clip, player: player, onPicture: onPicture)
                        .fixedSize(horizontal: true, vertical: false)
                    progressBar
                }
            } else {
                VStack(spacing: 6) {
                    progressBar
                    HStack {
                        ShortsClock(clip: clip, player: player, onPicture: onPicture)
                        Spacer(minLength: 8)
                        if showsSourceMark {
                            HStack(spacing: 4) {
                                Image(systemName: "play.rectangle.fill")
                                    .font(.system(size: 12, weight: .bold))
                                Text(sourceMark)
                                    .font(.caption.weight(.heavy))
                            }
                            .foregroundStyle(ink.opacity(0.85))
                            .accessibilityLabel(sourceMark == "Shorts" ? "YouTube Shorts" : "YouTube")
                        }
                    }
                }
            }
        }
        .padding(.horizontal, onPicture ? 10 : 0)
        .padding(.vertical, onPicture ? 6 : 0)
        .background {
            if onPicture {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.videoControlBackground)
            }
        }
        .allowsHitTesting(false)
    }

    private var progressBar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(ink.opacity(0.22))
                Capsule()
                    .fill(activeInk)
                    .frame(width: min(proxy.size.width, max(3, proxy.size.width * progress)))
            }
        }
        .frame(height: 3)
    }
}

struct ShortsClock: View {
    let clip: Clip
    let player: (any ClipPlayer)?
    let onPicture: Bool

    var body: some View {
        let elapsed = formatClock(player?.currentTime ?? 0)
        let duration = formatClock(player?.duration ?? clip.durationSec)
        Text("\(elapsed) / \(duration)")
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle((onPicture ? Color.white : Color.primary).opacity(0.8))
            .accessibilityLabel("Playback time")
            .accessibilityValue("\(elapsed) of \(duration)")
    }
}

/// A predictable backing for glyphs over video, including bright frames and black letterboxing.
struct VideoControlSurface: ViewModifier {
    var onPicture: Bool = true

    func body(content: Content) -> some View {
        content.background {
            if onPicture {
                Circle()
                    .fill(Color.videoControlBackground)
                    .overlay {
                        Circle().strokeBorder(.white.opacity(0.18), lineWidth: 0.75)
                    }
            }
        }
    }
}
