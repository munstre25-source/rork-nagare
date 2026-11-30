import SwiftUI

/// Compact daily listening and vocabulary progress. Tapping opens the Today sheet.
struct ProgressStrip: View {
    var dueWords = 0
    var onReview: (() -> Void)?

    @Environment(AppModel.self) private var app
    @State private var showsToday = false
    @State private var trophyBounce = false

    var body: some View {
        Button {
            Haptics.selection()
            showsToday = true
        } label: {
            HStack(spacing: 8) {
                streakHanko
                Text("\(Int(app.todayWatchedSeconds / 60))/\(app.profile.dailyGoalMinutes) min")
                    .foregroundStyle(Color.sakuraPink)
                minutesBar
                Text(app.wordsCaughtToday == 1 ? "1 word" : "\(app.wordsCaughtToday) words")
                    .foregroundStyle(.primary)
                if app.wildCatchCountToday > 0 {
                    Text("\(app.wildCatchCountToday) wild")
                        .foregroundStyle(Color.sakuraPink)
                }
                Image(systemName: app.isGoalReached ? "trophy.fill" : "trophy")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(app.isGoalReached ? Color.sakuraPink : .secondary)
                    .scaleEffect(trophyBounce ? 1.25 : 1)
            }
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Today's progress")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Opens today's listening summary")
        .onChange(of: app.goalCelebrationCount) { _, _ in
            withAnimation(.spring(response: 0.35, dampingFraction: 0.4)) { trophyBounce = true }
            Task {
                try? await Task.sleep(for: .milliseconds(650))
                withAnimation { trophyBounce = false }
            }
        }
        .sheet(isPresented: $showsToday) {
            TodaySheet(dueWords: dueWords, onReview: onReview)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var streakHanko: some View {
        ZStack {
            Circle()
                .strokeBorder(Color.sakuraPink.opacity(0.85), lineWidth: 1.2)
                .frame(width: 20, height: 20)
            Text("\(app.currentStreak)")
                .font(.system(size: 9, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.65)
                .frame(maxWidth: 16)
                .monospacedDigit()
                .foregroundStyle(Color.sakuraPink)
        }
        .accessibilityLabel("\(app.currentStreak) day streak")
    }

    private var minutesBar: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(Color.sakuraBar)
                    .frame(width: min(proxy.size.width, max(3, proxy.size.width * app.goalProgress)))
            }
        }
        .frame(minWidth: 24)
        .frame(height: 3)
    }

    private var accessibilityValue: String {
        var parts = ["\(app.currentStreak) day streak"]
        parts.append(app.isGoalReached
                     ? "daily goal complete"
                     : "\(Int(app.todayWatchedSeconds / 60)) of \(app.profile.dailyGoalMinutes) minutes")
        parts.append("\(app.wordsCaughtToday) words saved today")
        if app.wildCatchCountToday > 0 {
            parts.append("\(app.wildCatchCountToday) caught in the wild")
        }
        return parts.joined(separator: ", ")
    }
}

/// Quiet daily summary — streak, goal, wild catches, immersion hours, comprehension.
struct TodaySheet: View {
    var dueWords = 0
    var onReview: (() -> Void)?

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("Streak", value: "\(app.currentStreak) day\(app.currentStreak == 1 ? "" : "s")")
                    LabeledContent("Listening today", value: "\(Int(app.todayWatchedSeconds / 60)) / \(app.profile.dailyGoalMinutes) min")
                    LabeledContent("Words saved today", value: "\(app.wordsCaughtToday)")
                    LabeledContent("Caught in the wild", value: "\(app.wildCatchCountToday)")
                    if let avg = app.weeklyComprehensionAverage {
                        LabeledContent("Understood this week", value: "\(avg)%")
                    }
                    if app.profile.lastClipComprehension > 0 {
                        LabeledContent("Last clip", value: "\(app.profile.lastClipComprehension)% understood")
                    }
                } header: {
                    Text("Today")
                }

                Section {
                    if let level = app.immersionLevel {
                        LabeledContent("Level", value: "\(level.title) · \(level.hours)h")
                    } else {
                        LabeledContent("Level", value: "Just starting")
                    }
                    LabeledContent("Lifetime listening", value: String(format: "%.1f h", app.immersionHours))
                    if let next = app.nextImmersionLevel {
                        let remain = max(0, Double(next.hours) - app.immersionHours)
                        LabeledContent("Next · \(next.title)", value: String(format: "%.1f h to go", remain))
                    }
                } header: {
                    Text("Immersion")
                } footer: {
                    Text("Levels mark real hours of Japanese in your ears — not points.")
                }

                if !app.wildCatchesToday.isEmpty {
                    Section("Caught in the wild") {
                        ForEach(app.wildCatchesToday, id: \.self) { surface in
                            Text(surface)
                                .font(JojoFont.jp(17, bold: true, relativeTo: .body))
                        }
                    }
                }

                if dueWords > 0, let onReview {
                    Section {
                        Button("Review \(dueWords) word\(dueWords == 1 ? "" : "s")") {
                            dismiss()
                            onReview()
                        }
                    }
                }
            }
            .navigationTitle("Today")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
