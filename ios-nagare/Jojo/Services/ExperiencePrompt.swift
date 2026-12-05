import Foundation

nonisolated enum FeedbackPromptConfig {
    static let minDwellSeconds: TimeInterval = 2
    static let calmDelaySeconds: Double = 1.2

    /// Require substantive study on separate days before asking for feedback.
    static func hasEnoughStudy(_ activity: some Sequence<StreakDayActivity>) -> Bool {
        var studyDays = 0
        var videoSeconds: Double = 0
        var reviewedCards = 0
        for day in activity {
            if day.videoSeconds >= 120 || day.cardsReviewed >= 3 { studyDays += 1 }
            videoSeconds += day.videoSeconds
            reviewedCards += day.cardsReviewed
        }
        return studyDays >= 2 && (videoSeconds >= 15 * 60 || reviewedCards >= 12)
    }
}

nonisolated struct ExperiencePromptStore {
    private let defaults: UserDefaults
    private static let shownKey = "jojo.experiencePrompt.shown"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var hasShown: Bool { defaults.bool(forKey: Self.shownKey) }

    func markShown() {
        defaults.set(true, forKey: Self.shownKey)
    }

    func reset() {
        defaults.removeObject(forKey: Self.shownKey)
    }
}
