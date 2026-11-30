//
//  JojoTests.swift
//  JojoTests
//

import Foundation
import Testing
import SwiftData
@testable import Jojo

private final class StudyFixtureBundle: NSObject {}

@MainActor
struct JojoTests {

    @Test func glowScopeDefaultsToFullTextAndCanUseClassicScope() {
        let profile = UserProfile()
        #expect(profile.fullTextGlow)
        profile.fullTextGlow = false
        #expect(!profile.fullTextGlow)
    }

    @Test func guidedTourCoversTheLearningLoopAndMainDestinations() {
        // Raw value 5 shipped as Return Tomorrow; keep it decodable while inserting new steps.
        #expect(TourStep(rawValue: 5) == .returnTomorrow)
        #expect(TourStep.allCases == [
            .discover, .watch, .understand, .learn, .practice,
            .explore, .library, .profile, .settings, .studyTools, .returnTomorrow,
        ])

        var state = GuidanceState()
        state.start()
        var visited = [state.step]
        while !state.isTourFinished {
            state.advance()
            if !state.isTourFinished { visited.append(state.step) }
        }
        #expect(visited == TourStep.allCases)
    }

    @Test func savedWordKeyJoinsSurfaceAndReading() {
        #expect(SavedWord.makeKey(surface: "食べる", reading: "たべる") == "食べる|たべる")
        #expect(SavedWord.makeKey(surface: "は", reading: "") == "は|")
    }

    @Test func vocabularyImportsPreserveQuotedCSVAndExistingReviewState() throws {
        let rows = try VocabularyImport.words(from: """
        Word,Reading,Definition
        食べる,たべる,"to eat, have a meal"
        食べる,たべる,duplicate
        見る,みる,to see
        """, csv: true)
        #expect(rows.count == 2)
        #expect(rows.first?.meaning == "to eat, have a meal")
        let app = try makeApp()
        let first = try app.importReviewDeck(rows, named: "From CSV")
        let second = try app.importReviewDeck(rows, named: "Another deck")
        #expect(first.added == 2)
        #expect(second.added == 0)
        #expect(second.existing == 2)
        let decks = try app.context.fetch(FetchDescriptor<CustomDeck>())
        #expect(decks.count == 2)
        #expect(decks.allSatisfy { $0.importedWordKeys?.count == 2 })
    }

    @Test func importsModernAndLegacyAnkiDecks() throws {
        let bundle = Bundle(for: StudyFixtureBundle.self)
        for name in ["VocabularyLegacy", "VocabularyModern"] {
            let url = try #require(bundle.url(forResource: name, withExtension: "apkg"))
            let rows = try VocabularyImport.load(url)
            #expect(rows.map(\.surface) == ["食べる", "見る"])
            #expect(rows.map(\.reading) == ["たべる", "みる"])
            #expect(rows.map(\.meaning) == ["to eat", "to see"])
        }
    }

    @Test func reviewLimitResetsEachDayAndCountsOnlyItsDeck() throws {
        let app = try makeApp()
        _ = try app.importReviewDeck([.init(surface: "見る", reading: "みる")], named: "Review")
        let words = try app.context.fetch(FetchDescriptor<SavedWord>())
        let word = try #require(words.first { $0.surface == "見る" })
        app.setDeckCardLimit(1, for: "first")
        #expect(app.answer(word, good: true, deckID: "first"))
        #expect(!app.answer(word, good: true, deckID: "first"))
        #expect(app.deckCardsRemaining("first") == 0)
        #expect(app.deckCardsRemaining("first", at: Date().addingTimeInterval(48 * 3600)) == 1)
        #expect(app.answer(word, good: true, deckID: "other"))
    }

    @Test func offlineStudyDataHasKanjiKanaAndReadingSpecificPitch() throws {
        let kanji = try #require(StudyReference.glyph("日"))
        #expect(kanji.strokes.count == 4)
        #expect(kanji.onReadings.contains("ニチ"))
        #expect(StudyReference.glyph("あ")?.strokes.count == 3)
        #expect(StudyReference.glyph("ア")?.strokes.count == 2)
        #expect(StudyReference.accents(word: "橋", readings: ["はし"]).contains { $0.drop == 2 })
        #expect(PitchAccent.morae("きょう") == ["きょ", "う"])
    }

    @Test func feedMirrorsTheClipsTheyStayWith() throws {
        let app = try makeApp()
        let drama = app.forYouClips.filter { $0.category == "drama" }
        let other = app.forYouClips.first { $0.category != "drama" }
        try #require(drama.count >= 2)
        try #require(other != nil)
        app.noteClipWatched(drama[0])
        app.noteClipSkipped(other!)
        let upcoming = app.forYouClips.filter { $0.id != drama[0].id && $0.id != other!.id }
        #expect(upcoming.first?.category == "drama")
        let skippedIndex = app.forYouClips.firstIndex { $0.id == other!.id }
        let mirroredIndex = app.forYouClips.firstIndex { $0.id == drama[1].id }
        if let skippedIndex, let mirroredIndex {
            #expect(mirroredIndex < skippedIndex)
        }
    }

    @Test func rankedFeedIsNonEmpty() throws {
        let clips = ContentLibrary.loadSeedClips()
        try #require(!clips.isEmpty)
        let app = try makeApp()
        #expect(!app.forYouClips.isEmpty)
        #expect(app.recommendedClip() != nil)
    }

    @Test func showcasePlaysVerifiedClips() throws {
        let app = try makeApp()
        let clips = app.showcaseClips(limit: 2)
        #expect(clips.count == 2)
        let allVerified = clips.allSatisfy { $0.hasVerifiedTranscript }
        #expect(allVerified)
        #expect(Set(clips.map(\.id)).count == clips.count)
    }

    @Test func onboardingWithoutDemoSeedLeavesProgressEmpty() throws {
        let app = try makeApp()
        app.completeOnboarding(seedDemo: false)
        let words = try app.context.fetch(FetchDescriptor<SavedWord>())
        #expect(words.isEmpty)
        #expect(app.totalWatchSeconds == 0)
        #expect(app.profile.onboardingCompleted)
        #expect(!app.profile.didSeedDemoData)
        #expect(!app.forYouClips.isEmpty)
    }

    @Test func offlineExplainFallsBackFromTheToken() {
        let lexicon = LocalLexicon(entries: [:])
        let token = Token(
            surface: "天気",
            reading: "てんき",
            romaji: "tenki",
            start: 0,
            end: 1,
            pos: "noun",
            jlpt: "N5",
            definitions: ["weather"]
        )
        let explanation = lexicon.instantExplanation(for: token)
        #expect(explanation?.definitions.first == "weather")
    }

    @Test func purchaseOutcomeFailedCarriesItsMessage() {
        let outcome = PurchaseOutcome.failed("You look offline. Check your connection and try again.")
        guard case .failed(let message) = outcome else {
            Issue.record("Expected a failed purchase outcome")
            return
        }
        #expect(!message.isEmpty)
    }

    @Test func learningModesChangePresentationWithoutChangingContentOrLevel() throws {
        let app = try makeApp()
        let clips = app.forYouClips
        let level = app.profile.readingLevel
        for mode in LearningMode.allCases {
            app.setLearningMode(mode)
            #expect(app.profile.subtitleDisplay == mode.display)
            #expect(app.profile.subtitleDisplay.learningMode == mode)
            #expect(app.forYouClips == clips)
            #expect(app.profile.readingLevel == level)
        }
        let profiles = try app.context.fetch(FetchDescriptor<UserProfile>())
        #expect(profiles.first?.subtitleDisplay == LearningMode.advanced.display)
    }

    @Test func individualAidsAndLegacySubtitleChoicesRemainUsable() throws {
        let app = try makeApp()
        app.setLearningMode(.guided)
        #expect(app.profile.subtitleDisplay.english == .onTap)
        app.setShowRomaji(true)
        #expect(app.profile.subtitleDisplay.learningMode == nil)
        app.setEnglishVisibility(.hidden)
        #expect(app.profile.subtitles == .japanese)
        app.setSubtitleMode(.english)
        #expect(!app.profile.subtitleDisplay.japanese)
        #expect(app.profile.subtitleDisplay.english == .shown)
        app.setLearningMode(.beginner)
        #expect(app.profile.subtitleDisplay == LearningMode.beginner.display)
    }

    @Test func newProfilesDefaultToAmber() {
        let profile = UserProfile()
        #expect(profile.theme == .amber)
        #expect(profile.accentTheme == AccentTheme.amber.rawValue)
    }

    @Test func additiveSubtitleDefaultsPreserveExistingProfiles() {
        let profile = UserProfile()
        profile.subtitles = .japanese
        profile.showFurigana = false
        profile.showRomaji = false
        #expect(profile.subtitleDisplay.english == .hidden)
        #expect(profile.subtitleDisplay.learningMode == .advanced)
        profile.subtitles = .both
        #expect(profile.subtitleDisplay.english == .shown)
        profile.englishVisibility = "unknown-future-value"
        #expect(profile.subtitleDisplay.english == .shown)
    }

    @Test func reviewQueueExcludesKnownAndUsesTheSameDueRulesEverywhere() throws {
        let app = try makeApp()
        let now = Date()
        let frequent = makeWord("frequent", state: .learning, due: now.addingTimeInterval(-60), seen: 5)
        let rare = makeWord("rare", state: .new, due: now.addingTimeInterval(-120), seen: 1)
        let known = makeWord("known", state: .known, due: now.addingTimeInterval(-120), seen: 99)
        let future = makeWord("future", state: .familiar, due: now.addingTimeInterval(3600), seen: 10)
        for word in [frequent, rare, known, future] { app.context.insert(word) }
        try app.context.save()
        #expect(ReviewQueue.due(in: [known, rare, future, frequent], at: now).map(\.key) == ["frequent", "rare"])
        #expect(ReviewQueue.session(in: [known, rare, future, frequent], at: now).map(\.key) == ["frequent", "rare"])
        #expect(app.relevantDueKeys() == ["frequent", "rare"])
        #expect(app.dueWordCount == 2)
        #expect(ReviewQueue.label(for: [frequent, rare], at: now) == "Review 2 cards")
        #expect(!known.isDueForReview(at: now))
    }

    @Test func earlyPracticeIsExplicitAndCanRespectAFilteredWordList() {
        let now = Date()
        let future = makeWord("future", state: .learning, due: now.addingTimeInterval(600), seen: 1)
        let known = makeWord("known", state: .known, due: now.addingTimeInterval(-60), seen: 9)
        #expect(ReviewQueue.due(in: [future, known], at: now).isEmpty)
        let practice = ReviewQueue.session(in: [future, known], at: now)
        #expect(practice.map(\.key) == ["future"])
        #expect(ReviewQueue.label(for: practice, at: now) == "Practice 1 card")
        #expect(ReviewQueue.session(in: [known], at: now).isEmpty)
        #expect(ReviewQueue.session(in: [future], limit: 0, at: now).isEmpty)
        future.dueAt = now
        #expect(future.isDueForReview(at: now))
    }

    @Test func searchEmptyStateUsesOnlyTheSelectedScope() {
        #expect(!SearchScope.words.hasLocalResults(wordCount: 0, clipCount: 3, grammarCount: 2))
        #expect(!SearchScope.grammar.hasLocalResults(wordCount: 4, clipCount: 3, grammarCount: 0))
        #expect(!SearchScope.sentences.hasLocalResults(wordCount: 4, clipCount: 0, grammarCount: 2))
        #expect(SearchScope.all.hasLocalResults(wordCount: 0, clipCount: 1, grammarCount: 0))
    }

    @Test func quickCheckCallbackReadsPreferenceChangesAndRelaunch() throws {
        let suite = "jojo.quickChecks.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Like the player's completion callback, this closure is created before Turn off.
        let onClipFinished = { PlaybackDefaults.quickChecksEnabled(defaults: defaults) }
        #expect(onClipFinished())
        defaults.set(false, forKey: PlaybackDefaults.quickChecksKey)
        #expect(!onClipFinished())
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(!PlaybackDefaults.quickChecksEnabled(defaults: reopened))
        // Re-enabling in Profile must affect the same callback too.
        reopened.set(true, forKey: PlaybackDefaults.quickChecksKey)
        #expect(onClipFinished())
    }

    @Test func dailyPlanSeparatesActivitiesAndCalendarDays() throws {
        let suite = "jojo.plan.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let today = Date()
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: today))
        #expect(!DailyPlanProgress.isDone(.review, on: today, defaults: defaults))
        DailyPlanProgress.mark(.review, on: today, defaults: defaults)
        #expect(DailyPlanProgress.isDone(.review, on: today, defaults: defaults))
        #expect(!DailyPlanProgress.isDone(.watch, on: today, defaults: defaults))
        #expect(!DailyPlanProgress.isDone(.review, on: tomorrow, defaults: defaults))
    }

    @Test func onboardingNormalizesAnswersAndPersonalizesAssistance() throws {
        let app = try makeApp()
        app.updateOnboardingPreferences(motivations: ["travel", "travel", "unknown"], liked: ["learning", "learning"], disliked: ["learning", "anime", "unknown"], level: .beginner)
        #expect(app.profile.motivations == ["travel"])
        #expect(app.profile.tastesLiked == ["learning"])
        #expect(app.profile.tastesDisliked == ["anime"])
        #expect(app.profile.subtitleDisplay == LearningMode.beginner.display)
        #expect(app.forYouClips.allSatisfy { $0.difficultyKind.rank <= 1 })
        let promised = app.profile.firstClipId
        app.completeOnboarding()
        #expect(app.forYouClips.first?.id == promised)
        #expect(!app.profile.didSeedDemoData)
        #expect(app.totalWatchSeconds == 0)
    }

    @Test func onboardingLevelGateIsNotBypassedByAChosenGenre() throws {
        let app = try makeApp()
        for taste in Taste.allCases {
            app.updateOnboardingPreferences(liked: [taste.rawValue], disliked: [], level: .beginner)
            #expect(app.forYouClips.allSatisfy { $0.difficultyKind.rank <= 1 })
        }
        app.updateOnboardingPreferences(level: .advanced)
        #expect(app.profile.subtitleDisplay == LearningMode.advanced.display)
        #expect(app.profile.gateContentByLevel)
    }

    @Test func podcastsAreAnIndependentInterestAndNeverAChildAudienceShortcut() {
        #expect(Taste.podcasts.categories == [.podcast])
        #expect(ClipCategory.podcast.sourceType == .liveAction)
        #expect(!Motivation.travel.categories.contains(.kids))
        #expect(Motivation.travel.categories.contains(.drama))
    }

    @Test func annualComparisonUsesActualTwelveMonthBaseline() throws {
        let comparison = try #require(SubscriptionPriceComparison(annualPrice: 60, monthlyPrice: 10, annualCurrency: "USD", monthlyCurrency: "USD", annualMonths: 12, monthlyMonths: 1))
        #expect(comparison.annualMonthlyEquivalent == 5)
        #expect(comparison.twelveMonthsAtMonthlyPrice == 120)
        #expect(comparison.annualSavings == 60)
        #expect(comparison.savingsPercent == 50)
        #expect(comparison.hasSavings)
    }

    @Test func annualSavingsNeverInventsADiscountOrMixesCurrencies() throws {
        #expect(SubscriptionPriceComparison(annualPrice: 60, monthlyPrice: 10, annualCurrency: "USD", monthlyCurrency: "EUR", annualMonths: 12, monthlyMonths: 1) == nil)
        #expect(SubscriptionPriceComparison(annualPrice: 60, monthlyPrice: 10, annualCurrency: nil, monthlyCurrency: "USD", annualMonths: 12, monthlyMonths: 1) == nil)
        #expect(SubscriptionPriceComparison(annualPrice: 60, monthlyPrice: 10, annualCurrency: "USD", monthlyCurrency: "USD", annualMonths: 6, monthlyMonths: 1) == nil)
        #expect(SubscriptionPriceComparison(annualPrice: 0, monthlyPrice: 10, annualCurrency: "USD", monthlyCurrency: "USD", annualMonths: 12, monthlyMonths: 1) == nil)
        let higher = try #require(SubscriptionPriceComparison(annualPrice: 130, monthlyPrice: 10, annualCurrency: "USD", monthlyCurrency: "USD", annualMonths: 12, monthlyMonths: 1))
        #expect(!higher.hasSavings)
        #expect(higher.annualSavings == 0)
        #expect(higher.savingsPercent == 0)
    }

    @Test func annualPercentageDoesNotRoundSavingsUp() throws {
        let comparison = try #require(SubscriptionPriceComparison(annualPrice: Decimal(string: "59.99")!, monthlyPrice: Decimal(string: "9.99")!, annualCurrency: "USD", monthlyCurrency: "USD", annualMonths: 12, monthlyMonths: 1))
        #expect(comparison.annualSavings == Decimal(string: "59.89")!)
        #expect(comparison.savingsPercent == 49)
        let yen = try #require(SubscriptionPriceComparison(annualPrice: 12000, monthlyPrice: 1500, annualCurrency: "JPY", monthlyCurrency: "JPY", annualMonths: 12, monthlyMonths: 1))
        #expect(yen.annualMonthlyEquivalent == 1000)
        #expect(yen.annualSavings == 6000)
    }

    @Test func vocabularyProgressCountsKnownAndDistinctPracticeOnTheLocalDay() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 3 * 3600))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 12)))
        let start = calendar.startOfDay(for: now)
        let known = makeWord("known", state: .known, due: now, seen: 1)
        known.lastReviewedAt = now.addingTimeInterval(-60)
        let duplicate = makeWord("known", state: .known, due: now, seen: 1)
        duplicate.lastReviewedAt = now.addingTimeInterval(-10)
        let practiced = makeWord("practice", state: .learning, due: now, seen: 1)
        practiced.lastReviewedAt = start
        let yesterday = makeWord("yesterday", state: .known, due: now, seen: 1)
        yesterday.lastReviewedAt = start.addingTimeInterval(-1)
        let untouched = makeWord("untouched", state: .new, due: now, seen: 1)
        let future = makeWord("future", state: .learning, due: now, seen: 1)
        future.lastReviewedAt = now.addingTimeInterval(60)
        let progress = VocabularyProgress(words: [known, duplicate, practiced, yesterday, untouched, future],
                                          dailyGoal: 5, now: now, calendar: calendar)
        #expect(progress.savedCount == 5)
        #expect(progress.learnedCount == 2)
        #expect(progress.practicedToday == 2)
        #expect(progress.remaining == 3)
        #expect(progress.fraction == 0.4)
        #expect(!progress.goalReached)

        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: start))
        #expect(VocabularyProgress(words: [known, practiced], dailyGoal: 5, now: tomorrow,
                                   calendar: calendar).practicedToday == 0)
    }

    @Test func vocabularyTargetPersistsAndRepeatedAnswersCountOnce() throws {
        let app = try makeApp()
        let word = makeWord("practice-once", state: .new, due: .now, seen: 1)
        app.context.insert(word)
        app.setDailyVocabularyGoal(5)
        app.answer(word, good: true)
        app.answer(word, good: true)
        let profiles = try app.context.fetch(FetchDescriptor<UserProfile>())
        #expect(profiles.first?.dailyVocabularyGoal == 5)
        let progress = VocabularyProgress(words: [word], dailyGoal: app.profile.dailyVocabularyGoal)
        #expect(progress.practicedToday == 1)
        #expect(progress.learnedCount == 0)
        app.paint(word, mark: .known)
        #expect(VocabularyProgress(words: [word], dailyGoal: 1).learnedCount == 1)
        #expect(VocabularyProgress(words: [word], dailyGoal: 1).fraction == 1)
    }

    @Test func maximizedWideVideoLeavesTopBreathingRoomAndKeepsKaraokeVisible() {
        let size = CGSize(width: 402, height: 800)
        let layout = LandscapeTheaterGeometry.make(in: size, preferredCaptionHeight: 220, controlsHeight: 0)
        #expect(layout.videoTop == 88)
        #expect(abs(layout.videoSize.width / layout.videoSize.height - 16.0 / 9) < 0.001)
        #expect(layout.videoSize.width == size.width)
        #expect(layout.captionHeight == 220)
        #expect(layout.videoTop + layout.videoSize.height + 6 + layout.captionHeight < size.height - 12)
    }

    @Test func shortsKeepReadingAreaAndVideoWithinTheFeedViewport() {
        for size in [CGSize(width: 320, height: 380), CGSize(width: 393, height: 580),
                     CGSize(width: 430, height: 780), CGSize(width: 844, height: 300)] {
            for captions: CGFloat in [0, 320, 440] {
                for controls: CGFloat in [88, 140] {
                    // Shorts keeps only a small clearance below the whole stack.
                    let viewport = CGSize(width: size.width, height: size.height - 6)
                    let layout = ShortsStageGeometry.make(in: viewport, preferredCaptionHeight: captions,
                                                         controlsHeight: controls)
                    let gaps: CGFloat = 6
                    #expect(layout.videoHeight >= 0)
                    #expect(layout.captionHeight >= 0)
                    // Karaoke is an overlay on the picture; only video + controls consume card height.
                    #expect(layout.videoHeight + controls + gaps <= layout.cardSize.height + 0.01)
                    #expect(layout.cardSize.height + 2 <= size.height - 6)
                    #expect(layout.captionHeight <= max(0, captions))
                    #expect(layout.videoHeight > 0)
                    if captions > 0 {
                        #expect(layout.captionHeight <= layout.videoHeight + 0.01)
                    }
                }
            }
        }
    }

    @Test func shortsOverlayBandFitsThreeSubtitleRowsWithoutShrinkingThePicture() {
        for size in [CGSize(width: 393, height: 650), CGSize(width: 430, height: 800)] {
            for controls: CGFloat in [0, 88] {
                let layout = ShortsStageGeometry.make(in: size, preferredCaptionHeight: 320, controlsHeight: controls)
                #expect(layout.captionHeight > 0)
                #expect(layout.captionHeight <= 320)
                #expect(layout.videoHeight > 0)
                #expect(layout.videoHeight + controls + 6 <= layout.cardSize.height + 0.01)
                #expect(layout.captionHeight >= 220)
                // The band sits on the picture; it must not exceed the video height.
                #expect(layout.captionHeight <= layout.videoHeight)
            }
        }
    }

    @Test func maximizedPortraitRetainsNativeAspectAndThreeRowKaraoke() {
        let size = CGSize(width: 402, height: 800)
        let portrait = LandscapeTheaterGeometry.make(in: size, preferredCaptionHeight: 320,
                                                     controlsHeight: 0, videoAspect: 9.0 / 16)
        #expect(abs(portrait.videoSize.width / portrait.videoSize.height - 9.0 / 16) < 0.001)
        #expect(portrait.captionHeight >= 320)
        #expect(portrait.videoSize.height > portrait.captionHeight)
        #expect(portrait.videoTop + portrait.videoSize.height + 6 + portrait.captionHeight <= size.height - 12 + 0.01)
    }

    @Test func largerTextGrowsTheOverlayBandWithoutShrinkingThePicture() {
        let size = CGSize(width: 430, height: 900)
        let standard = ShortsStageGeometry.make(in: size, preferredCaptionHeight: 320, controlsHeight: 88)
        let larger = ShortsStageGeometry.make(in: size, preferredCaptionHeight: 440, controlsHeight: 88)
        #expect(larger.captionHeight >= standard.captionHeight)
        // Overlay band grows toward the preferred height; the picture still owns the card.
        #expect(larger.videoHeight == standard.videoHeight)
        #expect(larger.videoHeight + 88 + 6 <= larger.cardSize.height + 0.01)
    }

    @Test func maximizedShortsReclaimsVideoSpaceWithoutReducingReadingRoom() {
        let size = CGSize(width: 393, height: 760)
        let shown = ShortsStageGeometry.make(in: size, preferredCaptionHeight: 320, controlsHeight: 88)
        let hidden = ShortsStageGeometry.make(in: size, preferredCaptionHeight: 320, controlsHeight: 0)
        #expect(hidden.captionHeight >= shown.captionHeight)
        #expect(hidden.captionHeight > 0)
        #expect(hidden.videoHeight > shown.videoHeight)
    }

    @Test func landscapeTheaterFitsVideoWordsAndRevealedControlsInsideTheSafeViewport() {
        for size in [CGSize(width: 320, height: 480), CGSize(width: 393, height: 650),
                     CGSize(width: 430, height: 820), CGSize(width: 768, height: 900)] {
            for captionHeight: CGFloat in [0, 220, 440] {
                for controlsHeight: CGFloat in [0, 88, 140] {
                    let layout = LandscapeTheaterGeometry.make(in: size, preferredCaptionHeight: captionHeight,
                                                              controlsHeight: controlsHeight)
                    let gaps = CGFloat((layout.captionHeight > 0 ? 1 : 0) + (layout.controlsHeight > 0 ? 1 : 0)) * 6
                    #expect(layout.videoTop >= 0)
                    #expect(layout.videoSize.height > 0)
                    #expect(layout.controlsHeight == controlsHeight)
                    let contentBottom = layout.videoTop + layout.videoSize.height + layout.captionHeight
                        + layout.controlsHeight + gaps
                    #expect(contentBottom <= size.height - 12 + 0.01)
                    #expect(layout.captionHeight <= captionHeight)
                    #expect(layout.captionHeight <= size.height * 0.36)
                }
            }
        }
    }

    @Test func defaultWideFeedKeepsVideoPrimaryAndPinsKaraokeWell() {
        for size in [CGSize(width: 393, height: 650), CGSize(width: 430, height: 800)] {
            for channel: CGFloat in [48, 72] {
                for controls: CGFloat in [56, 96] {
                    let layout = RestingFeedGeometry.make(in: size, preferredCaptionHeight: 320,
                                                          channelHeight: channel, controlsHeight: controls)
                    let available = size.height - channel - controls - 4
                    #expect(layout.captionHeight <= 200)
                    #expect(layout.captionHeight <= available * 0.32 + 0.01)
                    #expect(layout.videoSize.height > layout.captionHeight)
                    #expect(layout.videoSize.height > 0)
                    #expect(abs(layout.videoSize.width / layout.videoSize.height - 16.0 / 9) < 0.001)
                    #expect(layout.videoSize.height + layout.captionHeight <= available + 0.01)
                }
            }
        }
        let short = RestingFeedGeometry.make(in: CGSize(width: 320, height: 300), preferredCaptionHeight: 320,
                                             channelHeight: 72, controlsHeight: 96)
        #expect(short.videoSize.height > 0)
        #expect(short.captionHeight > 0)
    }

    @Test func shortsPageFillsViewportExactlyWithoutPeepingGap() {
        for size in [CGSize(width: 393, height: 700), CGSize(width: 430, height: 820)] {
            let layout = ShortsStageGeometry.make(in: size, preferredCaptionHeight: 320, controlsHeight: 88)
            #expect(layout.cardSize.height == size.height)
            #expect(layout.videoHeight + 88 + 6 <= layout.cardSize.height + 0.01)
            #expect(layout.videoHeight > layout.captionHeight)
        }
    }

    @Test func shortsFeedReservesReadableKaraokeBelowTheVideo() {
        for size in [CGSize(width: 393, height: 650), CGSize(width: 430, height: 800)] {
            let layout = ShortsFeedGeometry.make(
                in: size,
                preferredCaptionHeight: 174,
                captionsVisible: true,
                focused: false
            )
            #expect(layout.videoHeight > 0)
            #expect(layout.karaokeHeight >= 174)
            #expect(layout.videoHeight > layout.karaokeHeight)
            #expect(layout.karaokeHeight <= size.height * 0.45)
            #expect(layout.footerHeight > 0)
            #expect(abs(layout.videoHeight + layout.karaokeHeight + layout.footerHeight - size.height) < 0.01)

            let hidden = ShortsFeedGeometry.make(
                in: size,
                preferredCaptionHeight: 174,
                captionsVisible: false,
                focused: false
            )
            #expect(hidden.videoHeight == layout.videoHeight)
            #expect(hidden.karaokeHeight == layout.karaokeHeight)
            #expect(hidden.footerHeight == layout.footerHeight)

            let focused = ShortsFeedGeometry.make(
                in: size,
                preferredCaptionHeight: 174,
                captionsVisible: true,
                focused: true,
                footerHeight: 34
            )
            #expect(focused.karaokeHeight == 0)
            #expect(abs(focused.videoHeight + focused.footerHeight - size.height) < 0.01)
        }
    }

    @Test func allClipCategoriesStartAtNormalPlaybackSpeed() {
        for category in ClipCategory.allCases {
            let defaults = PlaybackDefaults.profile(for: category)
            #expect(defaults.rate == 1)
            #expect(defaults.preferLineLoop == (category == .anime || category == .kids))
        }
    }

    @Test func defaultPortraitMediaLeavesTheRailOutsideTheEmbed() {
        let resting = ShortsFeedGeometry.mediaWidth(in: CGSize(width: 393, height: 400),
                                                   aspect: 9 / 16, railInset: 48)
        #expect(resting == 225)
        #expect((393 - resting) / 2 >= 48)

        let narrow = ShortsFeedGeometry.mediaWidth(in: CGSize(width: 320, height: 280),
                                                  aspect: 9 / 16, railInset: 48)
        #expect(narrow >= 200)
        #expect((320 - narrow) / 2 >= 48)
    }

    @Test func collapsedPortraitHeaderHandsItsHeightToTheVideo() {
        let screen: CGFloat = 759
        let expanded = ShortsFeedGeometry.make(in: CGSize(width: 393, height: 625),
                                               preferredCaptionHeight: 174, captionsVisible: true,
                                               focused: false, screenHeight: screen)
        let collapsed = ShortsFeedGeometry.make(in: CGSize(width: 393, height: 651),
                                                preferredCaptionHeight: 174, captionsVisible: true,
                                                focused: false, screenHeight: screen)
        #expect(collapsed.videoHeight - expanded.videoHeight == 26)
        #expect(collapsed.karaokeHeight == expanded.karaokeHeight)
        #expect(collapsed.videoHeight / screen <= 0.67)
    }

    @Test func legacySubtitleSizesMapToTheThreePortraitPresets() {
        #expect(KaraokeSizePreset(storedValue: 0) == .small)
        #expect(KaraokeSizePreset(storedValue: 1) == .medium)
        for value in [2.0, 3.0, 4.0] {
            #expect(KaraokeSizePreset(storedValue: value) == .large)
        }
        #expect(KaraokeSizePreset(storedValue: .nan) == .medium)
    }

    @Test func allFeedPagersSnapToOneCompleteViewport() {
        #expect(SingleClipPerSwipeBehavior.settledOffset(original: 0, proposed: 850,
                                                        viewportHeight: 700, contentHeight: 2800) == 700)
        #expect(SingleClipPerSwipeBehavior.settledOffset(original: 700, proposed: 2500,
                                                        viewportHeight: 700, contentHeight: 2800) == 1400)
        #expect(SingleClipPerSwipeBehavior.settledOffset(original: 2100, proposed: 4000,
                                                        viewportHeight: 700, contentHeight: 2800) == 2100)
        #expect(SingleClipPerSwipeBehavior.settledOffset(original: 0, proposed: -400,
                                                        viewportHeight: 700, contentHeight: 2800) == 0)
        for height: CGFloat in [480, 620, 780] {
            let offset = SingleClipPerSwipeBehavior.settledOffset(original: height * 2, proposed: height * 2 + 30,
                                                                 viewportHeight: height, contentHeight: height * 5)
            #expect(offset == height * 2)
        }
    }

    @Test func playbackTapUsesRequestedStateWhileVideoIsBuffering() throws {
        let clip = try #require(ContentLibrary.loadSeedClips().first)
        let player = BufferingIntentPlayer(clip: clip)

        player.togglePlay()
        #expect(player.playbackRequested)
        #expect(!player.isPlaying)

        // A second tap means pause even though decoded frames have not started yet.
        player.togglePlay()
        #expect(!player.playbackRequested)
        #expect(player.pauseCount == 1)

        player.currentTime = player.duration
        player.togglePlay()
        #expect(player.currentTime == 0)
        #expect(player.playbackRequested)
    }

    @Test func popupAndOnscreenPlaybackControlsShareOneIntent() {
        let clip = Clip(
            id: "playback-intent-test",
            videoId: "",
            title: "Playback intent",
            channelName: "Tests",
            channelAvatarColor: "#000000",
            category: "learning",
            difficulty: "beginner",
            sourceStartSec: nil,
            durationSec: 10,
            lines: [],
            thumbnailGradient: ["#000000", "#111111"]
        )
        let coordinator = PlaybackCoordinator()
        coordinator.activate(clip)
        defer { coordinator.stop() }
        #expect(coordinator.playbackRequested(for: clip))

        // Dictionary/settings presentation temporarily pauses one shared intent.
        coordinator.pauseForPopup()
        #expect(!coordinator.playbackRequested(for: clip))

        // A play then pause choice inside settings must survive sheet dismissal.
        coordinator.togglePlayback(for: clip)
        #expect(coordinator.playbackRequested(for: clip))
        coordinator.togglePlayback(for: clip)
        #expect(!coordinator.playbackRequested(for: clip))
        coordinator.resumeAfterPopupIfNeeded()
        #expect(!coordinator.playbackRequested(for: clip))

        // With no explicit choice, closing a popup restores prior playback.
        coordinator.togglePlayback(for: clip)
        coordinator.pauseForPopup()
        coordinator.pauseForPopup()
        coordinator.resumeAfterPopupIfNeeded()
        #expect(coordinator.playbackRequested(for: clip))

        coordinator.pauseForPopup()
        coordinator.pause()
        coordinator.resumeAfterPopupIfNeeded()
        #expect(!coordinator.playbackRequested(for: clip))

        coordinator.togglePlayback(for: clip)
        coordinator.pauseForPopup()
        var nextClip = clip
        nextClip.id = "next-playback-intent-test"
        coordinator.activate(nextClip, autoplay: false)
        coordinator.resumeAfterPopupIfNeeded()
        #expect(!coordinator.playbackRequested(for: nextClip))
    }

    @Test func feedPageReanchorWaitsPastChromeAnimation() {
        #expect(FeedPageReanchor.settleDelayNanoseconds >= 350_000_000)
        #expect(FeedPageReanchor.settleDelayNanoseconds <= 500_000_000)
        #expect(FeedPageReanchor.passDelaysNanoseconds.count >= 3)
        #expect(FeedPageReanchor.passDelaysNanoseconds.last == FeedPageReanchor.settleDelayNanoseconds)
        #expect(FeedPageReanchor.passDelaysNanoseconds.first == 0)
    }

    @Test func feedPagerSettlesOntoExactPageBoundaries() {
        // A stale offset left from the previous page height must snap back to a whole page.
        let stale = SingleClipPerSwipeBehavior.settledOffset(
            original: 700 * 2 + 180,
            proposed: 700 * 2 + 180,
            viewportHeight: 780,
            contentHeight: 780 * 5
        )
        #expect(stale == 780 * 2 || stale == 780 || stale == 780 * 3)
        #expect(stale.truncatingRemainder(dividingBy: 780) == 0)
    }


    @Test func missingMeaningIsStatusAndNeverADictionaryDefinition() throws {
        let token = Token(surface: "未知の試験語", romaji: "test", start: 0, end: 1, pos: "noun",
                          definitions: ["Meaning available when you're back online"])
        let fallback = WordExplanation.fallback(for: token)
        #expect(!fallback.hasMeaning)
        for mode: DictionaryMode in [.english, .japanese, .both] {
            #expect(fallback.displayDefinitions(mode: mode).isEmpty)
        }
        let decoded = try JSONDecoder().decode(WordExplanation.self, from: JSONEncoder().encode(fallback))
        #expect(decoded.definitions.isEmpty)
    }

    @Test func savedMeaningIsAvailableBeforeAsyncCachePreload() throws {
        let app = try makeApp()
        let clip = try #require(app.clips.first)
        let token = Token(surface: "未登録試験語", romaji: "test", start: 0, end: 1, pos: "noun")
        let meaning = WordExplanation(word: token.surface, readings: [], romaji: token.romaji, pos: token.pos,
                                      conjugationClass: nil, jlpt: nil, definitions: ["saved test meaning"],
                                      formalityNote: nil, source: .live)
        _ = app.recordTap(token: token, explanation: meaning, clip: clip, lineIndex: 0, persist: false)
        #expect(app.localWordExplanation(for: token, sentence: "")?.definitions == ["saved test meaning"])
        let empty = WordExplanation(word: token.surface, readings: [], romaji: "", pos: token.pos,
                                    conjugationClass: nil, jlpt: nil, definitions: [],
                                    formalityNote: nil, source: .live)
        app.updateDefinitions(for: token, with: empty)
        #expect(app.localWordExplanation(for: token, sentence: "")?.definitions == ["saved test meaning"])
    }

    @Test func persistedMeaningResolvesSynchronouslyWithoutNetwork() throws {
        let app = try makeApp()
        let token = Token(surface: "永続試験語", romaji: "test", start: 0, end: 1, pos: "noun")
        let payload = Data(#"{"word":"永続試験語","definitions":["persisted meaning"]}"#.utf8)
        app.persistCache(CachePayload(key: WordExplainService.lookupKey(for: token, sentence: ""),
                                      kind: "lookup", data: payload))
        #expect(app.localWordExplanation(for: token, sentence: "")?.definitions == ["persisted meaning"])
    }

    @Test func askCacheKeyCanonicalizesCosmeticQuestionDifferences() {
        let token = Token(surface: "食べた", romaji: "tabeta", start: 0, end: 1, pos: "verb", baseForm: "食べる")
        let first = WordExplainService.askKey(for: token, sentence: "もう食べた。", question: " Why this form? ")
        let second = WordExplainService.askKey(for: token, sentence: "もう食べた。", question: "why   this form.")
        #expect(first == second)
    }

    @Test func desuNeHasABundledOfflineMeaning() throws {
        let app = try makeApp()
        let token = Token(surface: "ですね", romaji: "desu ne", start: 0, end: 1, pos: "expression")
        let meaning = try #require(app.localWordExplanation(for: token, sentence: "いい天気ですね"))
        #expect(meaning.source == .dictionary)
        #expect(meaning.definitions.joined().contains("agreement"))
        #expect(!meaning.jaDefinitions.isEmpty)
    }

    @Test func detekitaResolvesOfflineAndRepairsASavedWordWithoutMeaning() throws {
        let app = try makeApp()
        let clip = try #require(app.clips.first)
        let token = Token(surface: "出てきた", reading: "でてきた", romaji: "detekita",
                          start: 0, end: 1, pos: "verb", baseForm: "出てくる", baseReading: "でてくる")
        _ = app.recordTap(token: token, explanation: .fallback(for: token), clip: clip, lineIndex: 0, persist: false)
        let lookup = WordLookupController()
        lookup.offlineOnly = true
        lookup.select(token: token, tokenIndex: 0, lineIndex: 0, clip: clip, app: app)
        let meaning = try #require(lookup.explanation)
        #expect(meaning.source == .dictionary)
        #expect(meaning.definitions.first?.contains("to come out") == true)
        #expect(!lookup.isLoadingMeaning)
        let key = AppModel.wordKey(for: token)
        let saved = try #require(app.context.fetch(FetchDescriptor<SavedWord>()).first { $0.key == key })
        #expect(saved.definitions == meaning.definitions)
        #expect(saved.occurrenceCount == 2)
    }

    @Test func offlineDictionaryResolvesInflectionsWithoutTranscriptBaseForms() throws {
        let lexicon = LocalLexicon(entries: ContentLibrary.loadDictionary())
        for (surface, reading) in [("出てきた", "でてきた"), ("食べました", "たべました")] {
            let token = Token(surface: surface, reading: reading, romaji: "", start: 0, end: 1, pos: "verb")
            let meaning = try #require(lexicon.instantExplanation(for: token))
            #expect(meaning.hasMeaning)
            #expect(meaning.source == .dictionary)
            #expect(!lexicon.enriched(token).definitions.isEmpty)
        }
    }

    @Test func vocabularyEncounterPersistsAcrossClipsAndConjugationsWithoutMasteringTheWord() throws {
        let app = try makeApp()
        let first = try #require(app.clips.first)
        let second = try #require(app.clips.dropFirst().first)
        let inflected = Token(surface: "食べました", reading: "たべました", romaji: "tabemashita",
                              start: 0, end: 1, pos: "verb")
        let lemma = Token(surface: "食べる", reading: "タベル", romaji: "taberu", start: 0, end: 1, pos: "verb")
        let mark = app.vocabularyMark(for: lemma)
        #expect(mark.encounter == .unencountered)

        let lookup = WordLookupController()
        lookup.offlineOnly = true
        lookup.select(token: inflected, tokenIndex: 0, lineIndex: 0, clip: first, app: app)
        #expect(app.vocabularyMark(for: inflected) === mark)
        #expect(mark.encounter == .encountered)
        lookup.dismiss()
        #expect(mark.encounter == .encountered)

        let reopened = AppModel(container: app.container, purchases: PurchaseManager())
        #expect(reopened.vocabularyMark(for: lemma).encounter == .encountered)
        lookup.select(token: lemma, tokenIndex: 0, lineIndex: 0, clip: second, app: reopened)
        let words = try reopened.context.fetch(FetchDescriptor<SavedWord>())
        #expect(words.count == 1)
        #expect(words.first?.occurrenceCount == 2)
        #expect(words.first?.state == .new)
        reopened.paint(token: lemma, explanation: nil, clip: second, lineIndex: 0, mark: .learning)
        #expect(reopened.vocabularyMark(for: inflected).encounter == .learning)
        reopened.paint(token: lemma, explanation: nil, clip: second, lineIndex: 0, mark: .known)
        #expect(reopened.vocabularyMark(for: inflected).encounter == .mastered)
    }

    @Test func deferredVocabularyEncounterPersistsWithoutCreatingAReviewCard() throws {
        let app = try makeApp()
        let clip = try #require(app.clips.first)
        let token = Token(surface: "に", romaji: "ni", start: 0, end: 1, pos: "particle")
        let lookup = WordLookupController()
        lookup.offlineOnly = true
        lookup.select(token: token, tokenIndex: 0, lineIndex: 0, clip: clip, app: app)
        #expect(lookup.deferredSave)
        #expect(app.vocabularyMark(for: token).encounter == .encountered)
        lookup.dismiss()

        let reopened = AppModel(container: app.container, purchases: PurchaseManager())
        #expect(reopened.vocabularyMark(for: token).encounter == .encountered)
        #expect(reopened.wordState(for: token) == nil)
        #expect(try reopened.context.fetch(FetchDescriptor<SavedWord>()).isEmpty)
    }

    @Test func offlineDictionaryNormalizesWidthAndDoesNotGuessAmbiguousForms() throws {
        let noun = DictionaryEntry(surface: "テスト", readings: ["てすと"], romaji: "tesuto", pos: "noun", definitions: ["test"])
        let first = DictionaryEntry(surface: "試う", readings: [], romaji: "", pos: "verb", definitions: ["first test meaning"])
        let second = DictionaryEntry(surface: "試つ", readings: [], romaji: "", pos: "verb", definitions: ["second test meaning"])
        let lexicon = LocalLexicon(entries: ["テスト": noun, "試う": first, "試つ": second])
        #expect(lexicon.entry(for: "ﾃｽﾄ")?.definitions == ["test"])
        let ambiguous = Token(surface: "試った", romaji: "", start: 0, end: 1, pos: "verb")
        #expect(lexicon.instantExplanation(for: ambiguous) == nil)
    }

    @Test func missingOfflineMeaningUsesCachedAIAndUpdatesSavedVocab() async throws {
        let app = try makeApp()
        let clip = try #require(app.clips.first)
        let token = Token(surface: "未収録ＡＩ試験語", romaji: "test", start: 0, end: 1, pos: "noun")
        _ = app.recordTap(token: token, explanation: .fallback(for: token), clip: clip, lineIndex: 0, persist: false)
        let service = WordExplainService(api: SupabaseAPI(baseURL: nil, anonKey: ""), lexicon: .empty)
        let key = WordExplainService.lookupKey(for: token, sentence: "test sentence")
        await service.preload([key: Data(#"{"word":"未収録ＡＩ試験語","definitions":["AI test meaning"]}"#.utf8)])
        let outcome = await service.lookup(token: token, sentence: "test sentence", appUserId: "test")
        #expect(outcome.explanation.source == .cache)
        app.updateDefinitions(for: token, with: outcome.explanation)
        #expect(app.localWordExplanation(for: token, sentence: "")?.definitions == ["AI test meaning"])
    }

    @Test func emptyDictionaryEntryDoesNotSuppressAIFallback() async {
        let token = Token(surface: "未収録ＡＩ試験語", romaji: "test", start: 0, end: 1, pos: "noun")
        let entry = DictionaryEntry(surface: token.surface, readings: [], romaji: "test", pos: "noun", definitions: [])
        let service = WordExplainService(api: SupabaseAPI(baseURL: nil, anonKey: ""),
                                         lexicon: LocalLexicon(entries: [token.surface: entry]))
        let outcome = await service.lookup(token: token, sentence: "", appUserId: "test")
        #expect(!outcome.explanation.hasMeaning)
        #expect(outcome.explanation.source == .fallback)
        #expect(outcome.explanation.definitions.isEmpty)
    }

    @Test func japaneseOnlyTokensAlsoResolveTheirEnglishMeanings() async throws {
        let lexicon = LocalLexicon(entries: ContentLibrary.loadDictionary())
        let cases = [
            ("来て", "来る", "くる", "こちらへ向かって近づく", "to come"),
            ("みんな", "みんな", "みんな", "すべての人", "everyone"),
            ("今日", "今日", "きょう", "きょう。この日", "today")
        ]
        for (surface, lemma, reading, japanese, english) in cases {
            let token = Token(surface: surface, romaji: "", start: 0, end: 1, pos: "word",
                              jaDefinitions: [japanese], baseForm: lemma, baseReading: reading)
            let meaning = try #require(lexicon.instantExplanation(for: token))
            #expect(meaning.definitions.contains(where: { $0.contains(english) }))
            #expect(meaning.jaDefinitions == [japanese])
        }

        let token = Token(surface: "例の語", romaji: "", start: 0, end: 1, pos: "noun",
                          jaDefinitions: ["例として使う語"])
        let service = WordExplainService(api: SupabaseAPI(baseURL: nil, anonKey: ""), lexicon: .empty)
        let key = WordExplainService.lookupKey(for: token, sentence: "")
        await service.preload([key: Data(#"{"word":"例の語","definitions":["example term"]}"#.utf8)])
        let outcome = await service.lookup(token: token, sentence: "", appUserId: "test")
        #expect(outcome.explanation.definitions == ["example term"])
        #expect(outcome.explanation.jaDefinitions == ["例として使う語"])
    }

    @Test func everyBundledJapaneseWordHasAnOfflineEnglishDefinition() {
        let clips = ContentLibrary.loadSeedClips()
        let lexicon = LocalLexicon(entries: ContentLibrary.loadDictionary())
        let tokens = clips.flatMap(\.lines).flatMap(\.tokens).filter(\.isDictionaryWord)
        #expect(!tokens.isEmpty)
        let missing = Set(tokens.filter { lexicon.instantExplanation(for: $0)?.hasEnglishMeaning != true }.map(\.surface))
        #expect(missing.isEmpty)
    }

    @Test func offlineIndexesResolveLessCommonWordsAndNames() throws {
        let words = try #require(ContentLibrary.englishDictionaryURL)
        let names = try #require(ContentLibrary.englishNameDictionaryURL)
        let lexicon = LocalLexicon(entries: [:], englishIndexURL: words, englishNameIndexURL: names)
        let noun = Token(surface: "聴解", reading: "ちょうかい", romaji: "", start: 0, end: 1, pos: "noun")
        let properName = Token(surface: "徳川家康", reading: "とくがわいえやす", romaji: "",
                               start: 0, end: 1, pos: "proper noun")
        let nounMeaning = try #require(lexicon.instantExplanation(for: noun))
        let nameMeaning = try #require(lexicon.instantExplanation(for: properName))
        #expect(nounMeaning.englishDefinitions.contains(where: { $0.contains("listening") }))
        #expect(nameMeaning.englishDefinitions.contains(where: { $0.contains("Tokugawa Ieyasu") }))

        let hours = Token(surface: "８時半過ぎ", romaji: "", start: 0, end: 1, pos: "noun")
        let time = Token(surface: "７時半", romaji: "", start: 0, end: 1, pos: "noun")
        #expect(lexicon.instantExplanation(for: hours)?.englishDefinitions == ["after 8:30"])
        #expect(lexicon.instantExplanation(for: time)?.englishDefinitions == ["7:30"])
        let emphasis = Token(surface: "ぁ", romaji: "", start: 0, end: 1, pos: "punct")
        #expect(!emphasis.isDictionaryWord)
    }

    @Test func rubySplitStripsOkurigana() {
        let ugoite = RubySegment.split(surface: "動いて", reading: "うごいて")
        #expect(ugoite.map(\.text) == ["動", "いて"])
        #expect(ugoite.map(\.reading) == ["うご", nil])

        let jouge = RubySegment.split(surface: "上下左右", reading: "じょうげさゆう")
        #expect(jouge.count == 1)
        #expect(jouge[0].text == "上下左右")
        #expect(jouge[0].reading == "じょうげさゆう")

        let tabemono = RubySegment.split(surface: "食べ物", reading: "たべもの")
        #expect(tabemono.count == 1)
        #expect(tabemono[0].text == "食べ物")
        #expect(tabemono[0].reading == "たべもの")

        let ocha = RubySegment.split(surface: "お茶", reading: "おちゃ")
        #expect(ocha.map(\.text) == ["お", "茶"])
        #expect(ocha.map(\.reading) == [nil, "ちゃ"])

        let particle = RubySegment.split(surface: "は", reading: "わ")
        #expect(particle == [RubySegment(text: "は", reading: nil)])

        let noReading = RubySegment.split(surface: "東京", reading: nil)
        #expect(noReading == [RubySegment(text: "東京", reading: nil)])
    }

    @Test func unknownOfflineContextDoesNotInventAWordMeaning() throws {
        let app = try makeApp()
        let clip = try #require(app.clips.first)
        let token = Token(surface: "未収録試験語", romaji: "test", start: 0, end: 1, pos: "noun")
        let selection = WordLookupController.Selection(clip: clip, lineIndex: 0, tokenIndex: 0, token: token)
        let context = WordLookupController.offlineContext(for: selection, app: app)
        #expect(context.contextualExplanation.contains("appears in this clip"))
        #expect(!context.contextualExplanation.contains("this word"))
        if !selection.translation.isEmpty {
            #expect(context.contextualExplanation.contains(selection.translation))
        }
    }


    @Test func publishedPageCacheIsStableAndPreservesSubtitleData() throws {
        let clip = try #require(ContentLibrary.loadSeedClips().first)
        let lines = try JSONSerialization.jsonObject(with: JSONEncoder().encode(clip.lines))
        let row: [String: Any] = ["id": clip.id, "title": clip.title, "video_id": clip.videoId,
                                  "duration_sec": clip.durationSec, "lines": lines]
        let first = try SupabaseAPI.decodePublishedPage(JSONSerialization.data(withJSONObject: [row]))
        let second = try SupabaseAPI.decodePublishedPage(JSONSerialization.data(withJSONObject: [row], options: [.sortedKeys]))
        #expect(first.rowCount == 1)
        #expect(first.clips.first?.json == second.clips.first?.json)
        #expect(first.clips.first?.clip.lines == clip.lines)
        let persisted = try #require(first.clips.first?.json)
        #expect(try JSONDecoder().decode(Clip.self, from: persisted).lines == clip.lines)
    }

    @Test func immersiveLookupOpensForWordsEvenWhenTheCatalogDisablesTheirTapFlag() throws {
        let app = try makeApp()
        let clip = try #require(ContentLibrary.loadSeedClips().first)
        let lookup = WordLookupController()
        lookup.offlineOnly = true
        app.profile.tapWordsEnabled = false
        let word = Token(surface: "天気", reading: "てんき", romaji: "tenki", start: 0, end: 1,
                         pos: "noun", tappable: false)

        lookup.select(token: word, tokenIndex: 0, lineIndex: 0, clip: clip, app: app)
        #expect(lookup.selection?.token == word)
        #expect(lookup.explanation?.word == "天気")
        #expect(lookup.deferredSave)

        lookup.dismiss()
        let punctuation = Token(surface: "。", romaji: "", start: 1, end: 1, pos: "punctuation")
        lookup.select(token: punctuation, tokenIndex: 1, lineIndex: 0, clip: clip, app: app)
        #expect(!lookup.isPresented)
    }

    @Test func publishedCatalogDropsTranscriptOnlyRows() throws {
        let clip = try #require(ContentLibrary.loadSeedClips().first)
        let lines = try JSONSerialization.jsonObject(with: JSONEncoder().encode(clip.lines))
        let playable: [String: Any] = [
            "id": clip.id,
            "title": clip.title,
            "video_id": clip.videoId,
            "duration_sec": clip.durationSec,
            "lines": lines,
        ]
        var transcriptOnly = playable
        transcriptOnly["id"] = "transcript-without-video"
        transcriptOnly.removeValue(forKey: "video_id")

        let page = try SupabaseAPI.decodePublishedPage(
            JSONSerialization.data(withJSONObject: [playable, transcriptOnly])
        )
        #expect(page.rowCount == 2)
        #expect(page.clips.map(\.clip.id) == [clip.id])
        #expect(throws: SupabaseError.self) {
            try SupabaseAPI.decodePublishedPage(JSONSerialization.data(withJSONObject: [transcriptOnly]))
        }
    }

    @Test func invalidPublishedPagesCannotRetireTheCachedCatalog() throws {
        let empty = try SupabaseAPI.decodePublishedPage(Data("[]".utf8))
        #expect(empty.rowCount == 0)
        #expect(empty.clips.isEmpty)
        #expect(throws: SupabaseError.self) {
            try SupabaseAPI.decodePublishedPage(Data(#"[{"id":"broken","title":12}]"#.utf8))
        }
    }

    @Test func askJojoFailuresProduceActionableFeedback() {
        #expect(
            WordExplainService.askFailureMessage(
                SupabaseError.function(403, "Active subscription required")
            ).contains("Jojo Pro")
        )
        #expect(
            WordExplainService.askFailureMessage(
                SupabaseError.function(429, "Jojo AI limit reached")
            ).contains("limit")
        )
    }

    @Test func completedReviewAndFeedbackActionsAreRemembered() throws {
        let app = try makeApp()
        #expect(app.shouldOfferAppReview)
        #expect(!app.profile.hasSubmittedFeedback)

        app.markAppReviewRequested()
        app.markFeedbackSubmitted()

        #expect(!app.shouldOfferAppReview)
        #expect(app.profile.hasRequestedAppReview)
        #expect(app.profile.hasSubmittedFeedback)
        #expect(app.profile.feedbackPromptState == "completed")
        #expect(!app.shouldPresentFeedbackPrompt)
    }

    private func makeWord(_ key: String, state: SRSState, due: Date, seen: Int) -> SavedWord {
        let word = SavedWord(key: key, surface: key, readings: [], romaji: key, pos: "noun",
                             conjugationClass: nil, jlpt: nil, definitions: [key])
        word.state = state
        word.dueAt = due
        word.occurrenceCount = seen
        return word
    }

    private final class BufferingIntentPlayer: ClipPlayer {
        let clip: Clip
        var currentTime: Double = 0
        var isPlaying = false
        var playbackRequested = false
        var rate: Double = 1
        var isMuted = false
        var loopRange: ClosedRange<Double>?
        var onFinished: (() -> Void)?
        var onWatchTick: ((Double) -> Void)?
        var spokenLine = 0
        var spokenToken: Int?
        var pauseCount = 0
        var duration: Double { clip.durationSec }

        init(clip: Clip) { self.clip = clip }

        func play() { playbackRequested = true }
        func pause() {
            playbackRequested = false
            isPlaying = false
            pauseCount += 1
        }
        func seek(to time: Double) { currentTime = time }
        func setRate(_ rate: Double) { self.rate = rate }
        func setMuted(_ muted: Bool) { isMuted = muted }
        func setLoop(_ range: ClosedRange<Double>?) { loopRange = range }
        func teardown() {}
    }

    private func makeApp() throws -> AppModel {
        let schema = Schema([
            SavedWord.self,
            CachedExplanation.self,
            UserProfile.self,
            RemoteClip.self,
            CustomDeck.self
        ])
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: schema, configurations: [configuration])
        // Offline ranking tests do not inherit a previous simulator's live catalog
        // retirement snapshot. Restore it immediately after constructing the fixture.
        let keys = ["jojo.catalog.publishedVideoIds", "jojo.catalog.publishedClipIds"]
        let stored = Dictionary(uniqueKeysWithValues: keys.compactMap { key in
            UserDefaults.standard.object(forKey: key).map { (key, $0) }
        })
        for key in keys { UserDefaults.standard.removeObject(forKey: key) }
        defer {
            for key in keys {
                if let value = stored[key] { UserDefaults.standard.set(value, forKey: key) }
                else { UserDefaults.standard.removeObject(forKey: key) }
            }
        }
        return AppModel(container: container, purchases: PurchaseManager())
    }
}
