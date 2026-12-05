import SwiftUI

/// Full-screen player. A single clip stays put. A queue from Explore pages downward like For You.
struct ClipPlayerScreen: View {
    let clip: Clip
    var queue: [Clip] = []
    var startLine: Int?
    var loopLine: Bool = false

    @Environment(AppModel.self) private var app

    private var playlist: [Clip] {
        var list = queue
        if !list.contains(where: { $0.id == clip.id }) {
            list.insert(clip, at: 0)
        }
        return list
    }

    var body: some View {
        Group {
            if playlist.count > 1 {
                ClipQueueScreen(clips: playlist, startId: clip.id, startLine: startLine, loopLine: loopLine)
            } else {
                ImmersivePlayerScreen(clip: clip, startLine: startLine, loopLine: loopLine)
            }
        }
        .preferredColorScheme(app.profile.scheme.colorScheme)
    }
}

/// Vertical pager for a list of clips. Swipe down to the next one once playback has started.
struct ClipQueueScreen: View {
    let clips: [Clip]
    let startId: String
    var startLine: Int?
    var loopLine: Bool = false
    /// When this changes, the pager scrolls to that clip. Used by the marketing walkthrough.
    var forcedId: String? = nil
    /// Marketing playback loops every clip so both stay visibly playing.
    var loopPlayback: Bool = false
    /// Kept for walkthrough call sites; every player now starts at the standard frame.
    var preferMinimized: Bool = false

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var coordinator = PlaybackCoordinator()
    @State private var lookup = WordLookupController()
    @State private var currentId: String?
    @State private var videoExpanded: Bool
    @State private var showsTheaterControls = false
    @State private var theaterOptionsPresented = false
    @State private var infoClip: Clip?
    @State private var appliedStart: Bool = false
    private var currentClip: Clip? { clips.first { $0.id == (currentId ?? startId) } }

    init(
        clips: [Clip],
        startId: String,
        startLine: Int? = nil,
        loopLine: Bool = false,
        forcedId: String? = nil,
        loopPlayback: Bool = false,
        preferMinimized: Bool = false
    ) {
        self.clips = clips
        self.startId = startId
        self.startLine = startLine
        self.loopLine = loopLine
        self.forcedId = forcedId
        self.loopPlayback = loopPlayback
        self.preferMinimized = preferMinimized
        _currentId = State(initialValue: startId)
        _videoExpanded = State(initialValue: false)
    }

    var body: some View {
        ZStack(alignment: .top) {
            ClipPager(
                ids: clips.map(\.id),
                currentId: $currentId,
                isDisabled: lookup.isPresented
            ) { id in
                if let clip = clips.first(where: { $0.id == id }) {
                                ClipStageView(
                                    clip: clip,
                                    showsChannelRow: false,
                                    immersiveFeed: true,
                                    videoExpanded: videoExpanded,
                                    onTheaterPresentationChange: { theaterOptionsPresented = $0 },
                                    onToggleVideoSize: {
                                        Haptics.selection()
                                        withAnimation(reduceMotion ? nil : Motion.immersionResize) { videoExpanded.toggle() }
                                    },
                                    onActivate: { show(clip.id) },
                                    onInfo: { infoClip = clip },
                                    topInset: clipTopInset(clip)
                                )
                } else {
                    Color.immersionSurface
                }
            }
            .background(Color.immersionSurface)

            if !videoExpanded {
                ExplorePlayerNavigation(onPortrait: currentClip?.isPortraitVideo == true) {
                    dismiss()
                } onReport: {
                    infoClip = currentClip
                }
            } else if showsTheaterControls {
                maximizedNavigation
            }
        }
        .background((videoExpanded && currentClip?.isPortraitVideo == true ? Color.watchBackground : Color.immersionSurface)
            .ignoresSafeArea())
        .environment(coordinator)
        .environment(lookup)
        .modifier(TheaterChromeModifier(
            expanded: videoExpanded,
            visible: $showsTheaterControls,
            playing: coordinator.player?.isPlaying == true,
            blocked: lookup.isPresented || theaterOptionsPresented || infoClip != nil
        ))
        .onAppear {
            coordinator.onWatchTick = { [weak app, weak coordinator] seconds in
                guard let app, let coordinator, let clip = coordinator.player?.clip else { return }
                app.addWatch(seconds: seconds, clipId: clip.id)
                if let signal = coordinator.takeForYouProgressSignal() {
                    app.noteForYouWatch(signal, clip: clip)
                }
            }
            coordinator.onFinished = { [weak app, weak coordinator] in
                guard !loopPlayback, let coordinator, let id = coordinator.activeClipId else { return }
                app?.markClipFinished(id, recordPreference: coordinator.hasMeaningfulWatch)
            }
            if currentId == nil { currentId = startId }
            if let currentId { show(currentId) }
        }
        .onDisappear { coordinator.stop() }
        .onChange(of: currentId) { _, id in
            lookup.dismiss()
            guard let id else { return }
            show(id)
        }
        .onChange(of: forcedId) { _, id in
            guard let id, id != currentId else { return }
            withAnimation(ClipPager<EmptyView>.settle) { currentId = id }
        }
        .sheet(item: $infoClip) { clip in
            ClipInfoSheet(clip: clip)
        }
    }

    private func clipTopInset(_ clip: Clip) -> CGFloat {
        if videoExpanded { return clip.isPortraitVideo && showsTheaterControls ? 48 : 0 }
        return clip.isPortraitVideo ? 0 : 48
    }

    private var maximizedNavigation: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 40, height: 40)
                    .background(Color.fieldFill, in: Circle())
            }
            .accessibilityLabel("Back")
            Button {
                Haptics.selection()
                withAnimation(reduceMotion ? nil : Motion.immersionResize) { videoExpanded = false }
            } label: {
                Label {
                    Text("Normal size")
                } icon: {
                    VideoSizeGlyph(expanded: true, size: 18)
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 10)
                .frame(minHeight: 40)
                .background(Color.fieldFill, in: Capsule())
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.top, Spacing.s)
    }

    private func show(_ id: String) {
        guard let clip = clips.first(where: { $0.id == id }) else { return }
        guard coordinator.activeClipId != id || !appliedStart else { return }
        let useStart = !appliedStart && id == startId
        appliedStart = true
        coordinator.activate(
            clip,
            startLine: (loopPlayback && id == startId) ? startLine : (useStart ? startLine : nil),
            loopLine: loopPlayback || (useStart && loopLine)
        )
        if !loopPlayback { track("clip_view", props: ["clip": clip.id, "tab": "Explore"]) }
        if let index = clips.firstIndex(where: { $0.id == id }), let next = clips[safe: index + 1] {
            coordinator.preload(next)
        }
    }
}
