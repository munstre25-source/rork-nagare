import SwiftUI

struct KaraokeQuickSettingsToggle: View {
    let onPicture: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerPrefs.karaokeQuickControlsExpandedKey) private var expanded = false

    var body: some View {
        Button {
            Haptics.selection()
            withAnimation(reduceMotion ? nil : Motion.karaokeAids) { expanded.toggle() }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(onPicture ? Color.white : Color.secondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(expanded ? "Hide karaoke quick settings" : "Show karaoke quick settings")
    }
}

/// Collapses to one button, sharing the transcript's width without covering its text.
struct KaraokeQuickControls: View {
    @Binding var automaticFollow: Bool
    let onPicture: Bool
    var showsToggle = true
    let onResumeFollow: () -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(PlayerPrefs.karaokeQuickControlsExpandedKey) private var expanded = false

    var body: some View {
        HStack(spacing: 2) {
            if showsToggle {
                KaraokeQuickSettingsToggle(onPicture: onPicture)
            }
            if expanded {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        let furigana = app.profile.furiganaMode
                        chip(furigana == .unknownOnly ? "Furigana · Unknown" : "Furigana",
                             selected: furigana.showsAny, value: furigana.title) { app.cycleFuriganaMode() }
                        chip("Romaji", selected: app.profile.showRomaji) { app.setShowRomaji(!app.profile.showRomaji) }
                        let english = app.profile.subtitleDisplay.english
                        chip(english == .onTap ? "English · On tap" : "English", selected: english != .hidden) {
                            app.setEnglishVisibility(english == .hidden ? .shown : .hidden)
                        }
                        chip("Auto-sync", selected: automaticFollow) {
                            if !automaticFollow { onResumeFollow() }
                            automaticFollow.toggle()
                        }
                    }
                    .padding(.leading, showsToggle ? 0 : 12)
                    .padding(.trailing, 8)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(height: 44)
    }

    private func chip(_ title: String, selected: Bool, value: String? = nil, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            withAnimation(reduceMotion ? nil : Motion.karaokeAids) { action() }
        } label: {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(onPicture ? Color.white : (selected ? Color.studyAccent : Color.primary))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(selected ? Color.jojoOrange.opacity(0.20) : (onPicture ? Color.black.opacity(0.6) : Color.fieldFill), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue(value ?? (selected ? "On" : "Off"))
    }
}

/// A one-time invitation in the karaoke area, plus a one-tap furigana chip.
/// Regular controls live behind the captions button.
struct SubtitleLearningControls: View {
    let isActive: Bool

    @Environment(AppModel.self) private var app
    @State private var showsSettings = false

    private var showsSetup: Bool {
        isActive && app.profile.onboardingCompleted
            && GuidanceCenter.shared.state.isTourFinished
            && !app.profile.subtitleSetupCompleted
    }

    var body: some View {
        HStack(spacing: 8) {
            if showsSetup {
                Button {
                    Haptics.selection()
                    showsSettings = true
                } label: {
                    Label("Choose your subtitle help", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 44, alignment: .leading)
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens learning modes and reading assistance")

                Spacer(minLength: 0)

                Button {
                    Haptics.selection()
                    withAnimation(.easeInOut(duration: 0.2)) {
                        app.completeSubtitleSetup()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Keep my subtitle settings")
                .accessibilityHint("Dismiss setup. Subtitle help is always available in Profile.")
            } else if isActive {
                Spacer(minLength: 0)
                FuriganaModeChip()
            }
        }
        .sheet(isPresented: $showsSettings, onDismiss: {
            app.completeSubtitleSetup()
        }) {
            SubtitleLearningSettingsSheet()
        }
    }
}

/// Cycles furigana On → Unknown only → Off without leaving the karaoke panel.
struct FuriganaModeChip: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button {
            Haptics.selection()
            withAnimation(.easeInOut(duration: 0.15)) {
                app.cycleFuriganaMode()
            }
        } label: {
            Text(app.profile.furiganaMode.shortLabel)
                .font(JojoFont.jp(14, bold: true, relativeTo: .caption))
                .foregroundStyle(app.profile.furiganaMode == .off ? .secondary : Color.accentColor)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Furigana")
        .accessibilityValue(app.profile.furiganaMode.title)
        .accessibilityHint("Cycles furigana on, unknown words only, or off")
    }
}

/// Shared by the compact playback button and Profile. Changes reuse the saved display preferences.
struct SubtitleLearningSettingsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    private var display: SubtitleDisplaySettings { app.profile.subtitleDisplay }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(LearningMode.allCases) { mode in
                        modeRow(mode)
                    }
                } header: {
                    Text("Learning mode")
                } footer: {
                    Text("Start with a mode, then adjust the help below. You can change this anytime in Profile → Subtitles & reading.")
                }

                Section("Reading assistance") {
                    Picker("Furigana above Japanese", selection: Binding(
                        get: { app.profile.furiganaMode },
                        set: { app.setFuriganaMode($0) }
                    )) {
                        ForEach(FuriganaMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    Toggle("Romaji under words", isOn: Binding(
                        get: { app.profile.showRomaji },
                        set: { app.setShowRomaji($0) }
                    ))
                    Picker("English", selection: Binding(
                        get: { display.english },
                        set: { app.setEnglishVisibility($0) }
                    )) {
                        Text("Always visible").tag(EnglishVisibility.shown)
                        Text("Tap to reveal").tag(EnglishVisibility.onTap)
                        Text("Hidden").tag(EnglishVisibility.hidden)
                    }
                }

                Section {
                    Picker("Subtitle language", selection: Binding(
                        get: { app.profile.subtitles },
                        set: { app.setSubtitleMode($0) }
                    )) {
                        ForEach(SubtitleMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                } footer: {
                    Text("Your choices are saved automatically for every clip.")
                }
            }
            .navigationTitle("Subtitle help")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func modeRow(_ mode: LearningMode) -> some View {
        let selected = display.learningMode == mode
        return Button {
            Haptics.selection()
            app.setLearningMode(mode)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: mode.symbol)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(mode.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(summary(for: mode))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 4)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func summary(for mode: LearningMode) -> String {
        switch mode {
        case .beginner: "Furigana, romaji and English visible."
        case .guided: "Furigana, with English when you tap."
        case .advanced: "Japanese only. Tap words for help."
        }
    }
}
