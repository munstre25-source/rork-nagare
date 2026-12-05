import SwiftUI

/// Single-clip Explore player with the shared playback and karaoke chrome.
struct ImmersivePlayerScreen: View {
    let clip: Clip
    var startLine: Int?
    var loopLine: Bool = false

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var coordinator = PlaybackCoordinator()
    @State private var lookup = WordLookupController()
    @State private var infoClip: Clip?
    @State private var videoExpanded: Bool = false
    @State private var showsTheaterControls = false
    @State private var theaterOptionsPresented = false

    var body: some View {
        ZStack(alignment: .top) {
            ClipStageView(
                clip: clip,
                videoAspect: 16 / 9,
                showsChannelRow: false,
                showsRail: false,
                immersiveFeed: true,
                videoExpanded: videoExpanded,
                onTheaterPresentationChange: { theaterOptionsPresented = $0 },
                onToggleVideoSize: {
                    Haptics.selection()
                    withAnimation(reduceMotion ? nil : Motion.immersionResize) { videoExpanded.toggle() }
                },
                onActivate: { coordinator.activate(clip, startLine: startLine, loopLine: loopLine) },
                onInfo: { infoClip = clip },
                topInset: videoExpanded || clip.isPortraitVideo ? 0 : 56
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !videoExpanded {
                ExplorePlayerNavigation(onPortrait: clip.isPortraitVideo) {
                    coordinator.stop()
                    dismiss()
                } onReport: {
                    infoClip = clip
                }
            }
        }
        .background((videoExpanded && clip.isPortraitVideo ? Color.watchBackground : Color.immersionSurface)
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
                app?.addWatch(seconds: seconds, clipId: clip.id)
                if let signal = coordinator?.takeForYouProgressSignal() {
                    app?.noteForYouWatch(signal, clip: clip)
                }
            }
            coordinator.onFinished = { [weak app, weak coordinator] in
                guard !loopLine, let coordinator else { return }
                app?.markClipFinished(clip.id, recordPreference: coordinator.hasMeaningfulWatch)
            }
            coordinator.activate(clip, startLine: startLine, loopLine: loopLine)
            track("clip_view", props: ["clip": clip.id, "tab": "Explore"])
        }
        .onDisappear { coordinator.stop() }
        .sheet(item: $infoClip) { clip in
            ClipInfoSheet(clip: clip)
        }
        .overlay(alignment: .top) {
            if videoExpanded && showsTheaterControls {
                HStack {
                    Button {
                        coordinator.stop()
                        dismiss()
                    } label: {
                        Label("Back", systemImage: "chevron.left")
                    }
                    Spacer(minLength: 0)
                    Button {
                        Haptics.selection()
                        withAnimation(reduceMotion ? nil : Motion.immersionResize) { videoExpanded = false }
                    } label: {
                        Label {
                            Text("Normal size")
                        } icon: {
                            VideoSizeGlyph(expanded: true, size: 18)
                        }
                    }
                }
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, Spacing.m)
                .padding(.top, Spacing.s)
                .buttonStyle(.bordered)
                .tint(.black.opacity(0.55))
            }
        }
    }

}

struct ExplorePlayerNavigation: View {
    let onPortrait: Bool
    let onBack: () -> Void
    let onReport: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: onBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(onPortrait ? Color.videoControlAccent : Color.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Back")

            Spacer(minLength: 0)

            Button(action: onReport) {
                Image(systemName: "flag")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(onPortrait ? Color.videoControlAccent : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Report clip")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, onPortrait ? 0 : Spacing.m)
        .padding(.top, 4)
    }
}
