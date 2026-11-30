import SwiftUI
import AVFoundation
import UIKit
import OSLog

/// Formats seconds as m:ss.
nonisolated func formatClock(_ seconds: Double) -> String {
    let total = max(0, Int(seconds.rounded(.down)))
    return String(format: "%d:%02d", total / 60, total % 60)
}

/// The video surface: real YouTube or animated gradient poster, with play overlay, scrubber and controls.
struct ClipVideoView: View {
    let clip: Clip
    let player: (any ClipPlayer)?
    var showsControls: Bool = true
    var showsRail: Bool = true
    /// Feed mode: scrubber + time + speed only; thin rail and tiny source mark.
    var compactChrome: Bool = false
    var onActivate: () -> Void = {}
    var onFullscreen: (() -> Void)?
    var onInfo: (() -> Void)?
    var onShadowing: (() -> Void)?
    /// Shows the entire picture inside the frame, the way the maximized feed does.
    var fitsFrame: Bool = false
    /// A portrait stage can leave space beside the embed for non-player controls.
    var portraitVideoWidth: CGFloat? = nil
    /// Advance the feed when a YouTube embed cannot be recovered.
    var onSkip: (() -> Void)? = nil

    @Environment(AppModel.self) private var app
    @Environment(PlaybackCoordinator.self) private var coordinator
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var saveBurst: Bool = false
    @State private var savedWordLabel: String?
    @State private var showFeatureRequest = false
    @State private var centerControlsVisible = false
    @State private var isScrubbing = false
    @State private var hideControlsTask: Task<Void, Never>?
    private static let playbackLog = Logger(subsystem: "com.socialreporthq.jojo", category: "PlaybackControls")

    private var usesProviderControls: Bool { player is YouTubeClipPlayer }
    private var playbackRequested: Bool { coordinator.playbackRequested(for: clip) }
    private var mediaPlaying: Bool { player?.isMediaPlaying == true }
    private var popupPresented: Bool { coordinator.popupPlaybackRequested != nil }

    var body: some View {
        ZStack {
            surface
                .frame(width: portraitVideoWidth)
                .clipped()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !usesProviderControls && !embedFailed {
                VideoSurfaceGestures(
                    onTap: tapToTogglePlayback,
                    onDoubleTap: doubleTapSave,
                    onHold: handleHold
                )
                .accessibilityHidden(true)
            }
            if embedFailed {
                embedFailure
            }
            if !usesProviderControls && !popupPresented && !coordinator.isHoldSlowActive {
                if playbackRequested && !mediaPlaying {
                    ProgressView()
                        .tint(.white)
                        .allowsHitTesting(false)
                        .accessibilityLabel("Loading video")
                } else if !playbackRequested || centerControlsVisible || voiceOver {
                    centerControl
                }
            }
            if !usesProviderControls && coordinator.isHoldSlowActive && coordinator.activeClipId == clip.id {
                VStack(spacing: 6) {
                    Image(systemName: "tortoise.fill")
                        .font(.title2)
                    Text("0.75× · looping line")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.black.opacity(0.55), in: Capsule())
                .transition(.opacity)
                .allowsHitTesting(false)
            }
            if saveBurst {
                VStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 64))
                        .foregroundStyle(Color.jojoOrange)
                        .shadow(color: .black.opacity(0.4), radius: 12)
                    if let savedWordLabel {
                        Text(savedWordLabel)
                            .font(JojoFont.jp(18, bold: true, relativeTo: .headline))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.black.opacity(0.55), in: Capsule())
                    }
                }
                .transition(.scale(scale: 0.3).combined(with: .opacity))
                .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .onChange(of: mediaPlaying) { _, playing in
            #if DEBUG
            Self.playbackLog.debug("Media state clip=\(clip.id, privacy: .public) playing=\(playing) time=\(player?.currentTime ?? 0)")
            #endif
            scheduleControlsHide()
        }
        .onChange(of: playbackRequested) { _, _ in scheduleControlsHide() }
        .onChange(of: isScrubbing) { _, scrubbing in
            if scrubbing { revealControls() } else { scheduleControlsHide() }
        }
        .onChange(of: popupPresented) { _, _ in resetControls() }
        .onChange(of: voiceOver) { _, _ in scheduleControlsHide() }
        .onChange(of: usesProviderControls) { _, _ in resetControls() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { resetControls() }
        }
        .onChange(of: clip.id) { _, _ in resetControls() }
        .onChange(of: coordinator.activeClipId) { _, activeID in
            if activeID != clip.id { resetControls() }
        }
        .onDisappear {
            resetControls()
            if coordinator.activeClipId == clip.id {
                coordinator.endHoldSlow()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(clip.title) video")
        .accessibilityHint(usesProviderControls ? "" : "Tap to show playback controls. Hold to slow and loop.")
        .accessibilityAction(named: "Play or pause") { togglePlayback() }
        .accessibilityAction(named: "Save current line") { doubleTapSave() }
        .accessibilityAction(named: "Save to favorites") { _ = app.toggleFavorite(clip.id) }
        .overlay(alignment: .topLeading) {
            if !usesProviderControls { sourceBadge }
        }
        .overlay(alignment: .trailing) {
            if showsRail && !usesProviderControls { rail }
        }
        .overlay(alignment: .bottom) {
            if showsControls && !usesProviderControls { controls }
        }
        .task(id: embedFailed) {
            // Never leave a learner staring at a dead clip: move on after a short beat.
            // Except when YouTube is limiting the whole network: auto-skipping then just fires
            // embed after embed at YouTube (the 2026-10-30 storm) and every clip fails anyway.
            guard embedFailed, let onSkip, !YouTubeSession.shared.isLimited else { return }
            try? await Task.sleep(for: .milliseconds(1800))
            guard !Task.isCancelled, embedFailed, !YouTubeSession.shared.isLimited else { return }
            onSkip()
        }
        .sheet(isPresented: $showFeatureRequest, onDismiss: {
            coordinator.resumeAfterPopupIfNeeded()
        }) {
            ClipFeatureRequestSheet(contextNote: "While watching “\(clip.title)”.")
        }
        .clipped()
    }

    private var centerControl: some View {
        Button(action: tapToTogglePlayback) {
            Image(systemName: mediaPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 54, height: 54)
                .background(.black.opacity(0.38), in: Circle())
                .frame(width: 64, height: 64)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(centerActionLabel)
        .transition(.opacity)
    }

    private var centerActionLabel: String {
        if mediaPlaying { return "Pause video" }
        if let player, player.currentTime >= player.duration - 0.05 { return "Replay video" }
        return "Play video"
    }

    private func revealControls() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            centerControlsVisible = true
        }
        scheduleControlsHide()
    }

    private func tapToTogglePlayback() {
        revealControls()
        togglePlayback()
    }

    private func scheduleControlsHide() {
        cancelControlsHide()
        guard centerControlsVisible, mediaPlaying, !popupPresented,
              !isScrubbing, !voiceOver, scenePhase == .active else { return }
        #if DEBUG
        Self.playbackLog.debug("Hide scheduled clip=\(clip.id, privacy: .public) time=\(player?.currentTime ?? 0)")
        #endif
        hideControlsTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                centerControlsVisible = false
            }
            #if DEBUG
            Self.playbackLog.debug("Hide fired clip=\(clip.id, privacy: .public)")
            #endif
        }
    }

    private func resetControls() {
        cancelControlsHide()
        centerControlsVisible = false
        isScrubbing = false
    }

    private func cancelControlsHide() {
        guard let hideControlsTask else { return }
        hideControlsTask.cancel()
        self.hideControlsTask = nil
        #if DEBUG
        Self.playbackLog.debug("Hide cancelled clip=\(clip.id, privacy: .public)")
        #endif
    }

    private func handleHold(_ holding: Bool) {
        if holding {
            if coordinator.player(for: clip) == nil { onActivate() }
            guard coordinator.activeClipId == clip.id else { return }
            resetControls()
            coordinator.beginHoldSlow()
            Haptics.medium()
        } else if coordinator.activeClipId == clip.id {
            coordinator.endHoldSlow()
        }
    }

    private func openFeatureRequest() {
        Haptics.selection()
        coordinator.pauseForPopup()
        showFeatureRequest = true
    }

    private func togglePlayback() {
        if coordinator.player(for: clip) == nil {
            // Some surfaces intentionally activate at a chosen sentence or loop range.
            onActivate()
        } else {
            coordinator.togglePlayback(for: clip)
        }
    }

    private func doubleTapSave() {
        let lineIndex = player?.currentLineIndex ?? 0
        let count = app.saveLine(clip: clip, lineIndex: lineIndex)
        guard count > 0 else {
            Haptics.warning()
            return
        }
        Haptics.success()
        let surface = clip.lines[safe: lineIndex]?.tokens.first(where: \.tappable)?.surface
        savedWordLabel = surface.map { "Saved · \($0)" } ?? "Saved \(count) words"
        withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) { saveBurst = true }
        Task {
            try? await Task.sleep(for: .milliseconds(900))
            withAnimation(.easeOut(duration: 0.25)) {
                saveBurst = false
                savedWordLabel = nil
            }
        }
    }

    @ViewBuilder
    private var surface: some View {
        if let local = player as? LocalClipPlayer {
            ZStack {
                ClipPosterView(clip: clip, showsSymbol: false)
                LocalPlayerView(player: local, gravity: fitsFrame ? .resizeAspect : .resizeAspectFill)
                    // Keep a faint underlay until the first frame is ready so the surface never goes pure black.
                    .opacity(local.isReady ? 1 : 0.02)
            }
        } else if let youtube = player as? YouTubeClipPlayer {
            ZStack {
                ClipPosterView(clip: clip, showsSymbol: false)
                YouTubePlayerView(player: youtube)
                    .opacity((youtube.hasRenderedVideo || youtube.needsUserPlayback) && !youtube.embedFailed ? 1 : 0)
            }
        } else {
            ClipPosterView(clip: clip, isAnimating: player?.isPlaying == true)
        }
    }

    private var embedFailed: Bool {
        (player as? YouTubeClipPlayer)?.embedFailed == true
    }

    private var networkLimited: Bool {
        YouTubeSession.shared.isLimited && embedErrorIsRefusal
    }

    private var embedErrorIsRefusal: Bool {
        guard let code = (player as? YouTubeClipPlayer)?.embedErrorCode else { return false }
        return code == 101 || code == 150
    }

    private var embedFailureDetail: String {
        guard let code = (player as? YouTubeClipPlayer)?.embedErrorCode else {
            return "Check your connection"
        }
        switch code {
        case 100: return "The source video is no longer available"
        case 101, 150: return "The source isn’t playing in Jojo right now"
        case PlaybackHealth.neverReadyCode, PlaybackHealth.stalledCode: return "The video didn’t start"
        default: return "The source couldn’t start"
        }
    }

    private var embedFailure: some View {
        VStack(spacing: Spacing.m) {
            Text("Video unavailable")
                .font(.headline)
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
            Text(networkLimited
                 ? "Try again, open the source, or continue to another clip."
                 : onSkip == nil ? embedFailureDetail : "\(embedFailureDetail) · skipping…")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.75))
                .multilineTextAlignment(.center)
            HStack(spacing: Spacing.s) {
                if let url = clip.youtubeURL {
                    Button("Open in YouTube") {
                        openURL(url)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.jojoOrange)
                }
                if player is YouTubeClipPlayer {
                    Button("Try again") {
                        Haptics.selection()
                        (player as? YouTubeClipPlayer)?.retry()
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
                if let onSkip {
                    Button("Skip") {
                        Haptics.selection()
                        onSkip()
                    }
                    .buttonStyle(.bordered)
                    .tint(.white)
                }
            }
        }
        .padding(Spacing.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.55))
    }

    private var sourceBadge: some View {
        Group {
            if clip.hasLocalVideo || clip.hasRealVideo {
                Image(systemName: clip.hasLocalVideo ? "film.fill" : "play.rectangle.fill")
                    .font(.system(size: compactChrome ? 11 : 12, weight: .bold))
                    .foregroundStyle(clip.hasLocalVideo ? Color.jojoOrange : Color(hex: "#FF0033"))
                    .padding(compactChrome ? 6 : 8)
                    .background(.black.opacity(0.45), in: Circle())
                    .padding(Spacing.s)
                    .accessibilityLabel(clip.hasLocalVideo ? "Source: Local video" : "Source: YouTube")
            }
        }
    }

    private var rail: some View {
        VStack(spacing: Spacing.s) {
            RailButton(
                systemImage: app.isFavorite(clip.id) ? "bookmark.fill" : "bookmark",
                tint: app.isFavorite(clip.id) ? .videoControlAccent : .white,
                label: app.isFavorite(clip.id) ? "Remove bookmark" : "Bookmark clip"
            ) {
                Haptics.light()
                withAnimation(.snappy) { _ = app.toggleFavorite(clip.id) }
            }
            if let onShadowing {
                RailButton(systemImage: "mic.fill", label: "Shadowing practice", action: onShadowing)
            }
            if let onInfo {
                RailButton(systemImage: "info.circle", label: "Clip info", action: onInfo)
            }
            RailButton(systemImage: "lightbulb.fill", tint: .videoControlAccent, label: "Request a feature") {
                openFeatureRequest()
            }
            if !compactChrome, let onFullscreen {
                RailButton(systemImage: "viewfinder", label: "Fullscreen", action: onFullscreen)
            }
        }
        .padding(.trailing, Spacing.s)
        .padding(.bottom, compactChrome ? 28 : 40)
    }

    private var controls: some View {
        VStack(spacing: 0) {
            if compactChrome {
                HStack(spacing: Spacing.s) {
                    PlaybackClock(clip: clip, player: player)
                    Spacer(minLength: 0)
                    Button {
                        Haptics.selection()
                        coordinator.cycleRate()
                    } label: {
                        Text(rateLabel)
                            .font(.footnote.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(minWidth: 44, minHeight: 30)
                            .background(Color.videoControlBackground, in: Capsule())
                            .frame(minHeight: 44)
                    }
                    .accessibilityLabel("Playback speed \(rateLabel)")
                }
                .padding(.horizontal, Spacing.s)
            } else {
                HStack(spacing: 2) {
                    ShareLink(item: shareText) {
                        ControlIcon(systemImage: "square.and.arrow.up", tint: .white)
                    }
                    .accessibilityLabel("Share clip")
                    PlaybackClock(clip: clip, player: player)
                    Spacer(minLength: 0)
                    Button {
                        Haptics.selection()
                        coordinator.cycleRate()
                    } label: {
                        Text(rateLabel)
                            .font(.footnote.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(minWidth: 44, minHeight: 30)
                            .background(Color.videoControlBackground, in: Capsule())
                            .frame(minHeight: 44)
                    }
                    .accessibilityLabel("Playback speed \(rateLabel)")
                    Button {
                        Haptics.selection()
                        if player == nil { onActivate() }
                        player?.toggleLoopCurrentLine()
                    } label: {
                        ControlIcon(systemImage: "repeat", tint: player?.loopRange != nil ? .videoControlAccent : .white)
                    }
                    .accessibilityLabel(player?.loopRange != nil ? "Stop looping line" : "Loop current line")
                    if let onFullscreen {
                        Button(action: onFullscreen) {
                            ControlIcon(systemImage: "viewfinder", tint: .white)
                        }
                        .accessibilityLabel("Fullscreen")
                    }
                    Button {
                        Haptics.selection()
                        coordinator.toggleMute()
                    } label: {
                        ControlIcon(systemImage: coordinator.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", tint: .white)
                    }
                    .accessibilityLabel(coordinator.isMuted ? "Unmute" : "Mute")
                }
                .padding(.horizontal, Spacing.s)
            }
            Scrubber(clip: clip, player: player, isScrubbing: $isScrubbing)
        }
        .background(
            LinearGradient(colors: [.black.opacity(0.62), .black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
        )
    }

    private var rateLabel: String {
        switch coordinator.preferredRate {
        case 0.75: "0.75x"
        case 0.5: "0.5x"
        default: "1x"
        }
    }

    private var shareText: String {
        if let line = clip.lines.first {
            return UnderstoodLineShare.text(line: line, clip: clip, surface: nil)
        }
        if let url = clip.youtubeURL {
            return "Learning Japanese with “\(clip.title)” on Jojo 流れ \(url.absoluteString)"
        }
        return "Learning Japanese with “\(clip.title)” on Jojo 流れ"
    }
}

/// UIKit arbitrates single, double and sustained touches on the bare native picture.
private struct VideoSurfaceGestures: UIViewRepresentable {
    let onTap: () -> Void
    let onDoubleTap: () -> Void
    let onHold: (Bool) -> Void

    func makeCoordinator() -> GestureBridge { GestureBridge(self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let bridge = context.coordinator
        let tap = UITapGestureRecognizer(target: bridge, action: #selector(GestureBridge.tap))
        let doubleTap = UITapGestureRecognizer(target: bridge, action: #selector(GestureBridge.doubleTap))
        doubleTap.numberOfTapsRequired = 2
        let hold = UILongPressGestureRecognizer(target: bridge, action: #selector(GestureBridge.hold(_:)))
        hold.minimumPressDuration = 0.35
        hold.allowableMovement = 16
        tap.require(toFail: doubleTap)
        tap.require(toFail: hold)
        doubleTap.require(toFail: hold)
        view.addGestureRecognizer(tap)
        view.addGestureRecognizer(doubleTap)
        view.addGestureRecognizer(hold)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.callbacks = self
    }

    final class GestureBridge: NSObject {
        var callbacks: VideoSurfaceGestures

        init(_ callbacks: VideoSurfaceGestures) { self.callbacks = callbacks }

        @objc func tap() { callbacks.onTap() }
        @objc func doubleTap() { callbacks.onDoubleTap() }

        @objc func hold(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began: callbacks.onHold(true)
            case .ended, .cancelled: callbacks.onHold(false)
            default: break
            }
        }
    }
}

/// Elapsed / total label; isolated so only it re-renders on time changes.
private struct PlaybackClock: View {
    let clip: Clip
    let player: (any ClipPlayer)?

    var body: some View {
        Text("\(formatClock(player?.currentTime ?? 0)) / \(formatClock(clip.durationSec))")
            .font(.footnote.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.9))
            .fixedSize()
    }
}

/// Thin draggable progress line.
private struct Scrubber: View {
    let clip: Clip
    let player: (any ClipPlayer)?
    @Binding var isScrubbing: Bool
    @State private var dragProgress: Double?

    var body: some View {
        GeometryReader { proxy in
            let progress = dragProgress ?? ((player?.currentTime ?? 0) / max(clip.durationSec, 1))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22)).frame(height: 3)
                Capsule().fill(Color.jojoOrange).frame(width: proxy.size.width * progress, height: 3)
                Circle()
                    .fill(Color.jojoOrange)
                    .frame(width: dragProgress == nil ? 0 : 14, height: 14)
                    .offset(x: proxy.size.width * progress - 7)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        isScrubbing = true
                        dragProgress = min(max(value.location.x / max(proxy.size.width, 1), 0), 1)
                    }
                    .onEnded { _ in
                        if let dragProgress { player?.seek(to: dragProgress * clip.durationSec) }
                        dragProgress = nil
                        isScrubbing = false
                    }
            )
        }
        .frame(height: 18)
        .padding(.horizontal, Spacing.s)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue(formatClock(player?.currentTime ?? 0))
        .accessibilityAdjustableAction { direction in
            let t = player?.currentTime ?? 0
            switch direction {
            case .increment: player?.seek(to: t + 3)
            case .decrement: player?.seek(to: t - 3)
            @unknown default: break
            }
        }
    }
}

struct ControlIcon: View {
    let systemImage: String
    var tint: Color = .primary

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 17, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
    }
}

private struct RailButton: View {
    let systemImage: String
    var tint: Color = .white
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
                .modifier(VideoControlSurface())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
