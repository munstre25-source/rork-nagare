import Foundation
import Observation
import SwiftData

/// Minutes watched on a given day.
nonisolated struct DayMinutes: Identifiable, Sendable {
    let date: Date
    let minutes: Double
    var id: Date { date }
}

nonisolated struct StreakDayActivity: Codable, Sendable {
    var videoSeconds: Double = 0
    var flashcardSeconds: Double = 0
    var streakFreezeSeconds: Double = 0
    var clipsFinished: Int = 0
    var cardsReviewed: Int = 0
    var wordsSaved: Int = 0
    var watchedClipIds: [String] = []

    private enum CodingKeys: String, CodingKey {
        case videoSeconds, flashcardSeconds, streakFreezeSeconds, clipsFinished
        case cardsReviewed, wordsSaved, watchedClipIds
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        videoSeconds = try values.decodeIfPresent(Double.self, forKey: .videoSeconds) ?? 0
        flashcardSeconds = try values.decodeIfPresent(Double.self, forKey: .flashcardSeconds) ?? 0
        streakFreezeSeconds = try values.decodeIfPresent(Double.self, forKey: .streakFreezeSeconds) ?? 0
        clipsFinished = try values.decodeIfPresent(Int.self, forKey: .clipsFinished) ?? 0
        cardsReviewed = try values.decodeIfPresent(Int.self, forKey: .cardsReviewed) ?? 0
        wordsSaved = try values.decodeIfPresent(Int.self, forKey: .wordsSaved) ?? 0
        watchedClipIds = try values.decodeIfPresent([String].self, forKey: .watchedClipIds) ?? []
    }
}

/// Destinations opened from the home-screen widget or `jojo://` URLs.
nonisolated enum DeepLink: String, Equatable, Sendable {
    case feed
    case vocab
    case review
}

/// App-wide state: content library, local profile, watch-time tracking, and word saving.
@Observable
@MainActor
final class AppModel {
    static let firstReviewDelay: TimeInterval = 10 * 60
    let container: ModelContainer
    let purchases: PurchaseManager
    let lexicon: LocalLexicon
    let explainService: WordExplainService
    /// "Bring your own video" requests and the lessons they produced.
    let immersion: ImmersionStore
    @ObservationIgnored let vocabSync: VocabSync
    /// Lessons made from the learner's own YouTube links. Searchable and openable, kept out of For You.
    private(set) var personalClips: [Clip] = []

    private(set) var profile: UserProfile
    private(set) var clips: [Clip] = []
    private(set) var lookedUpKeys: Set<String> = []
    /// Latest mark for each saved word, so the transcript can show known and familiar words without a fetch per token.
    private(set) var wordStates: [String: SRSState] = [:]
    @ObservationIgnored private var vocabularyMarks: [String: VocabularyMark] = [:]
    @ObservationIgnored private var vocabularyCardKeys: [String: String] = [:]
    @ObservationIgnored private var encounterOnlyKeys: Set<String> = []
    @ObservationIgnored private var vocabularyIdentities: [VocabularyForm: String] = [:]

    private struct VocabularyForm: Hashable {
        let surface: String
        let reading: String?
        let base: String?
        let baseReading: String?
        let pos: String
    }
    private(set) var watchLog: [String: Double] = [:]
    private(set) var streakActivity: [String: StreakDayActivity] = [:]
    /// Increments when the daily goal is reached; the Feed observes it to play the trophy animation.
    private(set) var goalCelebrationCount: Int = 0
    /// Increments when a watch, skip, save, or favorite should reshape the upcoming feed.
    private(set) var tasteRevision: Int = 0
    /// Clip to open in the feed on next appearance (e.g. from Review / Search).
    var pendingFeedClipId: String?
    /// Saved word to open after switching to Vocab from the dictionary card.
    var pendingVocabWordKey: String?
    /// Deep link destination from widgets / URLs (`jojo://review`, `jojo://vocab`, `jojo://feed`).
    var pendingDeepLink: DeepLink?
    /// True while a flashcard review is on screen (and for a short grace period after it
    /// ends), so the one-time experience prompt never interrupts review; it re-fires at a
    /// later calm moment instead.
    @ObservationIgnored var isReviewSessionActive = false
    @ObservationIgnored var lastReviewEndedAt: Date?
    /// True within the quiet window right after a review finishes.
    var recentlyEndedReview: Bool {
        guard let ended = lastReviewEndedAt else { return false }
        return Date().timeIntervalSince(ended) < 90
    }
    /// Pushed screens such as a word's detail hide the floating tab bar.
    var hidesMainTabBar: Bool = false
    /// Feed focus: the capsule is faded while a clip plays. FeedView owns the timer.
    var feedChromeHidden: Bool = false
    /// Bumps at calm moments (a review just ended) so the main tabs can consider the feedback prompt.
    private(set) var calmMomentTick: Int = 0
    /// Counters for the one-time experience prompt.
    @ObservationIgnored let experiencePrompt = ExperiencePromptStore()
    var isManagingSubscription = false
    /// Bumps when a future first review becomes due, so the dock and Feed prompt refresh on time.
    private(set) var reviewAvailabilityRevision: Int = 0
    /// Bumps when follow list changes so the Following feed can refresh.
    private(set) var followRevision: Int = 0
    /// Toast payload when a saved word reappears in the spoken line.
    var cameBackToast: CameBackPayload?
    /// First-session coach step mirrored for the Feed overlay (`nil` when finished/skipped).
    var firstSessionCoach: FirstSessionStep? {
        // Existing installs that already open the main app skip the coach.
        if profile.mainAppOpenCount > 2, profile.firstSessionStep == 0 {
            return nil
        }
        let step = profile.firstSessionStep
        guard profile.onboardingCompleted, step >= 0, step < FirstSessionStep.done.rawValue else { return nil }
        return FirstSessionStep(rawValue: step)
    }

    @ObservationIgnored private let seedClips: [Clip]
    @ObservationIgnored private var cameBackShownKeys: Set<String> = []
    @ObservationIgnored private var lastCameBackProbeKey: String = ""
    @ObservationIgnored private var unsavedWatchSeconds: Double = 0
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var lastRemoteClipRefreshAt = Date.distantPast
    @ObservationIgnored private var isRefreshingRemoteClips = false
    @ObservationIgnored private var reviewAvailabilityTask: Task<Void, Never>?
    @ObservationIgnored private var clipsById: [String: Clip] = [:]
    /// Dictionary form or surface form → clip ids that contain it.
    @ObservationIgnored private var clipIdsByWord: [String: [String]] = [:]
    /// `pos|jlpt` → a short list of dictionary forms, for offline related-word suggestions.
    @ObservationIgnored private var formsByPosJLPT: [String: [String]] = [:]
    @ObservationIgnored private var rankedCacheKey = ""
    @ObservationIgnored private var rankedCache: [Clip]?
    /// Clip id → For You position, rebuilt with `rankedCache`.
    @ObservationIgnored private var personalRankIndex: [String: Int]?

    var context: ModelContext { container.mainContext }

    init(container: ModelContainer, purchases: PurchaseManager) {
        self.container = container
        self.purchases = purchases
        let lexicon = LocalLexicon(
            entries: ContentLibrary.loadDictionary(),
            englishIndexURL: ContentLibrary.englishDictionaryURL,
            englishNameIndexURL: ContentLibrary.englishNameDictionaryURL
        )
        self.lexicon = lexicon
        self.explainService = WordExplainService(api: .shared, lexicon: lexicon)
        self.seedClips = ContentLibrary.loadSeedClips()
        self.immersion = ImmersionStore()
        self.vocabSync = VocabSync()

        let context = container.mainContext
        let existing = (try? context.fetch(FetchDescriptor<UserProfile>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        if let first = existing.first {
            profile = first
            existing.dropFirst().forEach { context.delete($0) }
        } else {
            let created = UserProfile()
            context.insert(created)
            profile = created
        }
        if let data = profile.watchLogData, let log = try? JSONDecoder().decode([String: Double].self, from: data) {
            watchLog = log
        }
        if let data = profile.streakActivityData,
           let activity = try? JSONDecoder().decode([String: StreakDayActivity].self, from: data) {
            streakActivity = activity
        } else {
            // Preserve historical watch totals on their original calendar dates. We cannot
            // infer which side of a custom rollover those old, aggregated seconds belong to.
            streakActivity = watchLog.mapValues { seconds in
                var activity = StreakDayActivity()
                activity.videoSeconds = seconds
                return activity
            }
        }
        for (key, seconds) in watchLog where seconds > 0 {
            var activity = streakActivity[key] ?? StreakDayActivity()
            if activity.videoSeconds == 0 { activity.videoSeconds = seconds }
            streakActivity[key] = activity
        }
        if profile.streakDetailsTrackingStartedAt == nil {
            profile.streakDetailsTrackingStartedAt = Date()
        }
        profile.streakActivityData = try? JSONEncoder().encode(streakActivity)
        if UserDefaults.standard.object(forKey: "jojo.streakDayStartMinutes") == nil {
            UserDefaults.standard.set(profile.streakDayStartMinutes, forKey: "jojo.streakDayStartMinutes")
        } else {
            profile.streakDayStartMinutes = UserDefaults.standard.integer(forKey: "jojo.streakDayStartMinutes")
        }
        migrateAppearanceIfNeeded()
        personalClips = immersion.readyClips.map { lexiconEnriched($0) }
        if profile.onboardingCompleted {
            JojoPalette.activate(theme: profile.theme, scheme: profile.scheme)
        } else {
            JojoPalette.activateOnboarding()
        }
        rebuildClips()
        reloadLookedUpKeys()
        preloadCaches()
        refreshStreakFreezeIfNeeded()
        ensureWeeklyStatsBucket()
        save()
        scheduleReviewAvailabilityRefresh()
        immersion.onClipsChanged = { [weak self] clips in self?.setPersonalClips(clips) }
    }

    // MARK: Persistence

    func save() {
        do {
            try persistChanges()
        } catch {
            print("[AppModel] save failed: \(error.localizedDescription)")
        }
    }

    private func persistChanges() throws {
        let touchedWords = context.hasChanges
            ? (context.insertedModelsArray + context.changedModelsArray).compactMap { $0 as? SavedWord }
            : []
        let deletedWordKeys = context.hasChanges
            ? context.deletedModelsArray.compactMap { ($0 as? SavedWord)?.key }
            : []
        try context.save()
        mirrorVocabChanges(touched: touchedWords, deletedKeys: deletedWordKeys)
        WidgetSnapshotPublisher.publish(from: self)
    }

    /// Sends saved-word edits to the learner's synced vocab. Duplicate merges keep their key,
    /// so only keys that are truly gone from the device are deleted server-side.
    private func mirrorVocabChanges(touched: [SavedWord], deletedKeys: [String]) {
        guard vocabSync.isAvailable, !vocabSync.isSuspended, profile.onboardingCompleted else { return }
        let live = touched.filter { !$0.isDeleted }
        if !live.isEmpty { vocabSync.noteChanged(live) }
        guard !deletedKeys.isEmpty else { return }
        let remaining = Set(((try? context.fetch(FetchDescriptor<SavedWord>())) ?? []).map(\.key))
        let gone = Array(Set(deletedKeys).subtracting(remaining))
        if !gone.isEmpty { vocabSync.noteDeleted(keys: gone) }
    }

    /// Handles `jojo://feed`, `jojo://vocab`, and `jojo://review` from widgets / local notifications.
    func handleDeepLink(_ url: URL) {
        guard url.scheme == "jojo" else { return }
        let clipFromQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first(where: { $0.name == "clipId" })?
            .value
        if let clipFromQuery, !clipFromQuery.isEmpty {
            pendingFeedClipId = clipFromQuery
        }
        switch url.host?.lowercased() {
        case "review":
            pendingDeepLink = .review
            track("deep_link", props: ["dest": "review"])
        case "vocab":
            pendingDeepLink = .vocab
            track("deep_link", props: ["dest": "vocab"])
        case "feed", nil:
            pendingDeepLink = .feed
            track("deep_link", props: ["dest": "feed"])
        default:
            pendingDeepLink = .feed
        }
    }

    func clearDeepLink() {
        pendingDeepLink = nil
    }

    // MARK: Clips

    func clip(id: String) -> Clip? {
        clipsById[id]
    }

    /// Clips for screen recordings and the onboarding feed. Only lines taken from the video,
    /// with the convenience-store order and the Genki dialogue first.
    func showcaseClips(limit: Int = 3) -> [Clip] {
        let verified = studyLibrary.filter { $0.hasVerifiedTranscript && $0.hasPlayableVideo && !$0.lines.isEmpty }
        let preferred = [
            "immersion-konbini-sayaka",
            "immersion-_8b_ERSJ6_Q-5-45",
            "immersion-komeda-order",
            "immersion-kids-aisatsu",
        ]
        var ordered: [Clip] = []
        for id in preferred {
            if let clip = verified.first(where: { $0.id == id }) {
                ordered.append(clip)
            }
        }
        for clip in verified where !ordered.contains(where: { $0.id == clip.id }) {
            ordered.append(clip)
        }
        if ordered.isEmpty { ordered = studyLibrary }
        return Array(ordered.prefix(max(limit, 1)))
    }

    /// Offline-first reel for DEBUG builds. Every returned record has a bundled MP4,
    /// so this part of the feed remains playable without a YouTube embed or network.
    func debugShowcaseClips(limit: Int = 3) -> [Clip] {
        let local = studyLibrary.filter { $0.hasLocalVideo && !$0.lines.isEmpty }
        let preferred = [
            "hoshizora-academy-07",
            "boss-rush-live-09",
        ]
        var ordered: [Clip] = []
        for id in preferred {
            if let clip = local.first(where: { $0.id == id }) {
                ordered.append(clip)
            }
        }
        ordered.append(contentsOf: local.filter { candidate in
            !ordered.contains(where: { $0.id == candidate.id })
        })
        return Array(ordered.prefix(max(limit, 1)))
    }

    /// Clips whose transcript contains this dictionary form or surface, in library order.
    func clipsMentioning(_ word: String, limit: Int = 4) -> [Clip] {
        guard !word.isEmpty, let ids = clipIdsByWord[word] else { return [] }
        var result: [Clip] = []
        result.reserveCapacity(min(limit, ids.count))
        for id in ids {
            guard let clip = clipsById[id] else { continue }
            result.append(clip)
            if result.count == limit { break }
        }
        return result
    }

    /// Other dictionary forms with the same part of speech and JLPT tag.
    func relatedForms(pos: String, jlpt: String?, excluding: String, limit: Int = 4) -> [String] {
        let bucket = formsByPosJLPT["\(pos)|\(jlpt ?? "")"] ?? []
        var result: [String] = []
        for form in bucket where form != excluding {
            result.append(form)
            if result.count == limit { break }
        }
        return result
    }

    private func rebuildClips(remoteClips: [Clip]? = nil) {
        // A successful sync already decoded these rows off the UI actor.
        let remote = remoteClips ?? ((try? context.fetch(FetchDescriptor<RemoteClip>())) ?? []).compactMap { row -> Clip? in
            try? JSONDecoder().decode(Clip.self, from: row.json)
        }
        // Bundled, remote, and learner supplied clips all pass through the same pinned
        // vocabulary reference before they are ranked or shown in the library.
        var merged = seedClips.map(enrich)
        var positions: [String: Int] = [:]
        for (index, clip) in merged.enumerated() where positions[clip.id] == nil { positions[clip.id] = index }
        for clip in remote {
            let enriched = enrich(clip)
            if let index = positions[clip.id] {
                merged[index] = enriched
            } else {
                positions[clip.id] = merged.count
                merged.append(enriched)
            }
        }
        // Drop videos real phones couldn't play: this device's own failures, and bundled
        // clips whose video the server catalog retired (it is the authority once synced).
        let blocked = PlaybackHealth.blockedVideoIds
        let published = PlaybackHealth.publishedVideoIds
        let publishedClips = PlaybackHealth.publishedClipIds
        let remoteIds = Set(remote.map(\.id))
        merged.removeAll { clip in
            guard clip.hasRealVideo else { return false }
            if blocked.contains(clip.videoId) { return true }
            if let publishedClips, !remoteIds.contains(clip.id), !publishedClips.contains(clip.id) { return true }
            if publishedClips == nil, let published, !remoteIds.contains(clip.id), !published.contains(clip.videoId) { return true }
            return false
        }
        // Keep complete Shorts and longer coherent locally processed lessons.
        // Bundled clips predate the range and stay as they are.
        let bundledIds = Set(seedClips.map(\.id))
        merged.removeAll { clip in
            clip.hasRealVideo
                && !bundledIds.contains(clip.id)
                && !clip.hasSupportedDuration
        }
        // Only clips whose transcript was taken from the video are study material.
        let reviewed = merged.compactMap(\.reviewedLesson)
        let verified = reviewed.filter(\.hasVerifiedTranscript)
        let eligible = verified.isEmpty ? reviewed : verified
        clips = eligible.filter(\.isStudyReady)
        var indexed = clips
        var indexedIds = Set(clips.map(\.id))
        for clip in personalClips where clip.isStudyReady && indexedIds.insert(clip.id).inserted {
            indexed.append(clip)
        }
        indexLibrary(indexed)
        rankedCache = nil
        rankedCacheKey = ""
        catalogGeneration += 1
        assignFirstClip(preservingExisting: profile.onboardingCompleted)
    }

    private func indexLibrary(_ library: [Clip]) {
        var byId: [String: Clip] = [:]
        var words: [String: [String]] = [:]
        var related: [String: [String]] = [:]
        byId.reserveCapacity(library.count)
        for clip in library {
            byId[clip.id] = clip
            var seenWords = Set<String>()
            for line in clip.lines {
                for token in line.tokens {
                    remember(token.dictionaryForm, clipId: clip.id, seen: &seenWords, into: &words)
                    if token.surface != token.dictionaryForm {
                        remember(token.surface, clipId: clip.id, seen: &seenWords, into: &words)
                    }
                    guard token.tappable, !token.dictionaryForm.isEmpty else { continue }
                    let key = "\(token.pos)|\(token.jlpt ?? "")"
                    var forms = related[key] ?? []
                    if forms.count < 24, !forms.contains(token.dictionaryForm) {
                        forms.append(token.dictionaryForm)
                        related[key] = forms
                    }
                }
            }
        }
        clipsById = byId
        clipIdsByWord = words
        formsByPosJLPT = related
    }

    private func remember(_ word: String, clipId: String, seen: inout Set<String>, into words: inout [String: [String]]) {
        guard !word.isEmpty, seen.insert(word).inserted else { return }
        words[word, default: []].append(clipId)
    }

    /// Bumped when the synced library changes so For You can append new clips.
    var catalogGeneration: Int = 0

    /// Playable, transcript-backed lessons from the published and bundled catalogs.
    /// A remote row with the same id replaces the bundle before this readiness gate.
    var studyLibrary: [Clip] {
        clips
    }

    private func setPersonalClips(_ fresh: [Clip]) {
        let enriched = fresh.map { lexiconEnriched($0) }
        guard enriched != personalClips else { return }
        personalClips = enriched
        rebuildClips()
    }

    private func lexiconEnriched(_ clip: Clip) -> Clip { enrich(clip) }

    private func enrich(_ clip: Clip) -> Clip {
        var copy = clip
        copy.lines = clip.lines.map { line in
            var l = line
            l.tokens = line.tokens.map { token in
                var enriched = lexicon.enriched(token)
                // Transcript enrichment may suggest a JLPT label, but only the pinned
                // reference list is allowed to supply the level shown to learners.
                enriched.jlpt = JLPTVocabulary.level(for: token)
                return enriched
            }
            return l
        }
        return copy
    }

    /// Background, non-blocking clip library sync from Supabase. Bundled clips stay the offline source of truth.
    func startRemoteSync() {
        guard SupabaseAPI.shared.isConfigured, refreshTask == nil else { return }
        startUserDataSync()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshRemoteClips()
                try? await Task.sleep(for: .seconds(5 * 60))
            }
        }
    }

    func refreshRemoteClips(force: Bool = false) async {
        // Avoid overlapping feed-tail and timer refreshes while remaining responsive
        // when users return to For You or reach the end of their current queue.
        let minimumInterval: TimeInterval = clips.count > 500 ? 15 * 60 : 45
        guard !isRefreshingRemoteClips,
              force || Date().timeIntervalSince(lastRemoteClipRefreshAt) >= minimumInterval else { return }
        isRefreshingRemoteClips = true
        defer { isRefreshingRemoteClips = false }
        lastRemoteClipRefreshAt = .now
        do {
            let rows = try await SupabaseAPI.shared.fetchPublishedClips { [weak self] firstPage in
                await self?.addFirstCatalogPage(firstPage)
            }
            mergePublishedClips(rows, complete: true)
            print("[AppModel] merged \(rows.count) remote clips")
        } catch {
            print("[AppModel] clip sync skipped: \(error.localizedDescription)")
        }
    }

    private func addFirstCatalogPage(_ rows: [(clip: Clip, json: Data)]) {
        // The bundled starter set is usable immediately. Expand it as soon as the
        // first remote page arrives on a new install or an otherwise sparse cache.
        guard clips.count < 50 else { return }
        mergePublishedClips(rows, complete: false)
    }

    private func mergePublishedClips(_ rows: [(clip: Clip, json: Data)], complete: Bool) {
        guard let existing = try? context.fetch(FetchDescriptor<RemoteClip>()) else { return }
        var byId: [String: RemoteClip] = [:]
        var changed = false
        for row in existing {
            if byId[row.clipId] != nil {
                context.delete(row)
                changed = true
            } else {
                byId[row.clipId] = row
            }
        }
        let publishedIds = Set(rows.map(\.clip.id))
        let membershipChanged = complete && PlaybackHealth.publishedClipIds != publishedIds
        if complete {
            PlaybackHealth.notePublished(videoIds: Set(rows.map(\.clip.videoId)), clipIds: publishedIds)
            for row in byId.values where !publishedIds.contains(row.clipId) {
                context.delete(row)
                changed = true
            }
        }
        for (clip, json) in rows {
            if let row = byId[clip.id] {
                if row.json != json {
                    row.json = json
                    row.updatedAt = .now
                    changed = true
                }
            } else {
                let row = RemoteClip(clipId: clip.id, json: json)
                context.insert(row)
                byId[clip.id] = row
                changed = true
            }
        }
        if changed { save() }
        if changed || membershipChanged {
            rebuildClips(remoteClips: complete ? rows.map(\.clip) : nil)
        }
    }

    // MARK: Synced learner data

    private static let pendingServerDeletionKey = "jojo.account.pendingServerDeletion"
    private static let pendingAnalyticsDeletionKey = "jojo.account.pendingAnalyticsInstall"

    /// Anonymous session, vocab mirror, and video-lesson refresh. All background, all optional:
    /// the app keeps working fully offline when any of it fails.
    private func startUserDataSync() {
        // Visitors still in onboarding don't need a server identity yet.
        guard profile.onboardingCompleted || UserDefaults.standard.bool(forKey: Self.pendingServerDeletionKey) else { return }
        Task { [weak self] in
            guard let self else { return }
            if UserDefaults.standard.bool(forKey: Self.pendingServerDeletionKey) {
                // A previous "Delete all data" couldn't reach the server. Finish it before syncing again.
                guard await self.finishServerDeletion() else { return }
            }
            self.vocabSync.launchSync(
                allWords: { [weak self] in (try? self?.context.fetch(FetchDescriptor<SavedWord>())) ?? [] },
                insertMissing: { [weak self] rows in self?.insertRemoteWords(rows) }
            )
            await self.immersion.refresh()
        }
    }

    /// Adds words that exist in the learner's synced vocab but not on this device.
    private func insertRemoteWords(_ rows: [RemoteVocabRow]) {
        var added = 0
        for row in rows {
            let key = SavedWord.makeKey(surface: row.term, reading: row.reading)
            guard fetchWord(key: key) == nil else { continue }
            let word = SavedWord(
                key: key,
                surface: row.term,
                readings: row.reading.isEmpty ? [] : [row.reading],
                romaji: row.romaji ?? "",
                pos: row.pos ?? "",
                conjugationClass: nil,
                jlpt: row.jlpt,
                definitions: row.definitions
            )
            word.contextSentence = row.contextSentence ?? ""
            word.contextNote = row.contextNote ?? ""
            word.contextSurface = row.surface ?? row.term
            word.contextClipId = row.clipId ?? ""
            word.contextLineIndex = row.lineIndex ?? 0
            word.occurrenceCount = max(1, row.encounterCount)
            word.state = SRSState(rawValue: row.srsState) ?? .new
            word.dueAt = Date().addingTimeInterval(Self.firstReviewDelay)
            context.insert(word)
            added += 1
        }
        guard added > 0 else { return }
        save()
        reloadLookedUpKeys()
        scheduleReviewAvailabilityRefresh()
        track("vocab_restored", props: ["count": String(added)])
    }

    /// Deletes the anonymous Supabase user (vocab, practice, requests cascade). True when done.
    @discardableResult
    private func finishServerDeletion() async -> Bool {
        vocabSync.suspend()
        do {
            // Never create a session just to delete it.
            if await SupabaseAuth.shared.currentUserId != nil {
                try await UserDataAPI.shared.deleteMyData(
                    installId: UserDefaults.standard.string(forKey: Self.pendingAnalyticsDeletionKey)
                )
            }
        } catch ImmersionAPIError.unauthorized {
            // No session left to delete: nothing on the server is reachable from this device.
        } catch {
            UserDefaults.standard.set(true, forKey: Self.pendingServerDeletionKey)
            return false
        }
        await SupabaseAuth.shared.reset()
        UserDefaults.standard.removeObject(forKey: Self.pendingServerDeletionKey)
        UserDefaults.standard.removeObject(forKey: Self.pendingAnalyticsDeletionKey)
        vocabSync.resetMarkers()
        vocabSync.resume()
        return true
    }

    /// For You. Onboarding is the cold start. After that, the next clips cluster around
    /// what this person finished, saved, favorited, or skipped. The promised first clip stays
    /// at the top until they've actually watched. Shorts rank first regardless of duration,
    /// with other playable videos available after the Shorts portion of the feed.
    var forYouClips: [Clip] {
        var ordered = rankedStudyClips().filter(\.hasPlayableVideo)
        if ordered.isEmpty {
            // A strict JLPT match never silently degrades to unrelated or unrated clips.
            // The feed presents a clear empty state with a route to browse or loosen this.
            if !profile.gateContentByLevel {
                let playable = studyLibrary.filter(\.hasPlayableVideo)
                ordered = spreadSimilar(playable.filter(\.isPortraitVideo))
                    + spreadSimilar(playable.filter { !$0.isPortraitVideo })
            }
        }
        if shouldPinFirstClip {
            // The first few seconds should teach even if the promised clip fails to load.
            ordered = ordered.filter(\.startsWithDialogue) + ordered.filter { !$0.startsWithDialogue }
            if let promised = profile.firstClipId.flatMap(clip(id:)), promised.startsWithDialogue,
               ordered.contains(where: { $0.id == promised.id }) {
                ordered.removeAll { $0.id == promised.id }
                ordered.insert(promised, at: 0)
            }
        }
        return ordered
    }

    /// Writes the current best clip onto the profile so a relaunch opens the same personal feed.
    func assignFirstClip(preservingExisting: Bool = false) {
        let ranked = forYouClips
        if preservingExisting, let first = profile.firstClipId,
           ranked.contains(where: { $0.id == first && $0.startsWithDialogue }) { return }
        let id = (ranked.first(where: \.startsWithDialogue) ?? ranked.first)?.id
        guard profile.firstClipId != id else { return }
        profile.firstClipId = id
        save()
    }

    /// The best single clip for the user's answers (demo card and Day-1 clip).
    func recommendedClip(preferShort: Bool = false) -> Clip? {
        let candidates = rankedStudyClips()
        if preferShort {
            let short = candidates.prefix(8).filter { clip in
                guard let line = clip.lines.first else { return false }
                return line.end - line.start <= 6 && line.tokens.contains { $0.containsKanji && $0.tappable }
            }
            return short.first ?? candidates.first
        }
        return candidates.first
    }

    /// Any clip list in For You order: the same taste, level, and vocabulary signals as the
    /// feed. Clips the level gate keeps out of For You stay browsable, after the ranked ones.
    func personalized(_ clips: [Clip]) -> [Clip] {
        guard clips.count > 1 else { return clips }
        let ranked = rankedStudyClips()
        let index = personalRankIndex ?? Dictionary(
            ranked.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        personalRankIndex = index
        return clips.enumerated().sorted { a, b in
            let ra = index[a.element.id] ?? Int.max
            let rb = index[b.element.id] ?? Int.max
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
    }

    func vocabularyCoverage(in clip: Clip) -> ClipVocabularyCoverage? {
        let tokens = clip.lines.flatMap(\.tokens).filter {
            $0.tappable && !$0.isPunctuation && !GrammarFormNotes.isGrammarOnly($0)
                && !$0.surface.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let keys = Set(tokens.map { vocabularyCardKey(for: $0) })
        guard !keys.isEmpty else { return nil }
        let known = keys.filter { wordStates[$0] == .known || wordStates[$0] == .easy }.count
        return ClipVocabularyCoverage(known: known, total: keys.count)
    }

    /// Reorders a short list of unwatched, already-personalized candidates by vocabulary fit.
    func exploreRecommendations(_ clips: [Clip]) -> [(clip: Clip, coverage: ClipVocabularyCoverage?)] {
        let ranked = personalized(clips)
        let unwatched = ranked.filter { !hasFinished($0.id) }
        let candidates = unwatched.isEmpty ? ranked : unwatched
        let scored = candidates.prefix(36).map { (clip: $0, coverage: vocabularyCoverage(in: $0)) }
        guard scored.contains(where: { ($0.coverage?.known ?? 0) > 0 }) else { return scored }
        return scored.enumerated().sorted { lhs, rhs in
            let a = lhs.element.coverage?.distanceFromComfortable ?? Int.max
            let b = rhs.element.coverage?.distanceFromComfortable ?? Int.max
            return a == b ? lhs.offset < rhs.offset : a < b
        }.map(\.element)
    }

    /// Unwatched clips where a saved word comes back, best personal fit first, with the line it is on.
    func clipsReinforcing(wordKey: String, excluding clipId: String? = nil, limit: Int = 3) -> [(clip: Clip, line: Int)] {
        var hits: [(clip: Clip, line: Int)] = []
        for clip in personalized(studyLibrary) where clip.id != clipId && !hasFinished(clip.id) {
            guard let line = clip.lines.firstIndex(where: { line in
                line.tokens.contains { $0.isDictionaryWord && vocabularyCardKey(for: $0) == wordKey }
            }) else { continue }
            hits.append((clip: clip, line: line))
            if hits.count == limit { break }
        }
        return hits
    }

    /// Today's watch: among the learner's best-fit unwatched clips, the one where the most
    /// words they are reviewing come back. Falls back to the plain recommendation.
    func reviewReinforcingClip(dueKeys: [String]) -> (clip: Clip, matches: Int)? {
        let due = Set(dueKeys)
        let candidates = rankedStudyClips().filter { !hasFinished($0.id) }.prefix(40)
        let fallback: (clip: Clip, matches: Int)? = candidates.first.map { (clip: $0, matches: 0) }
        guard !due.isEmpty else { return fallback }
        var best: (clip: Clip, matches: Int)?
        for clip in candidates {
            var matched = Set<String>()
            for token in clip.lines.flatMap(\.tokens) where token.tappable {
                let key = vocabularyCardKey(for: token)
                if due.contains(key) { matched.insert(key) }
            }
            if matched.count > (best?.matches ?? 0) { best = (clip: clip, matches: matched.count) }
        }
        return best ?? fallback
    }

    /// Where JLPT browsing should open for this learner.
    var suggestedJLPTLevel: String {
        switch profile.readingLevel {
        case .beginner: lookedUpKeys.count >= 400 ? "N4" : "N5"
        case .intermediate: "N3"
        case .advanced: "N2"
        }
    }

    /// Liked swipes outrank motivations. A pass beats a motivation for that genre.
    private func rankedStudyClips() -> [Clip] {
        let key = rankingKey()
        if rankedCacheKey == key, let rankedCache { return rankedCache }
        let ranked = computeRankedStudyClips()
        rankedCacheKey = key
        rankedCache = ranked
        personalRankIndex = nil
        return ranked
    }

    private func rankingKey() -> String {
        [
            String(catalogGeneration),
            profile.readingLevel.rawValue,
            UserDefaults.standard.string(forKey: "jojo.jlptLevel") ?? "",
            String(profile.dailyGoalMinutes),
            profile.gateContentByLevel ? "1" : "0",
            profile.tastesLiked.joined(separator: ","),
            profile.tastesDisliked.joined(separator: ","),
            profile.motivations.joined(separator: ","),
            profile.firstName,
            profile.finishedClipIds.joined(separator: ","),
            profile.favoriteClipIds.joined(separator: ","),
            profile.likedClipIds.joined(separator: ","),
            profile.watchLaterClipIds.joined(separator: ","),
            profile.followedChannelNames.joined(separator: ","),
            profile.tasteTrace.joined(separator: ";"),
            lookedUpKeys.sorted().joined(separator: ",")
        ].joined(separator: "|")
    }

    private func computeRankedStudyClips() -> [Clip] {
        let liked = Set(profile.tastesLiked.compactMap(Taste.init(rawValue:)).flatMap(\.categories))
        let disliked = Set(profile.tastesDisliked.compactMap(Taste.init(rawValue:)).flatMap(\.categories))
        let motivated = Set(profile.motivations.compactMap(Motivation.init(rawValue:)).flatMap(\.categories))
            .subtracting(disliked)
        let wanted = liked.union(motivated)
        let level = profile.readingLevel.difficulty.rank
        let targetJLPT = JLPTVocabulary.rank(for: UserDefaults.standard.string(forKey: "jojo.jlptLevel"))
            ?? JLPTVocabulary.fallbackRank(for: profile.readingLevel)

        let playable = studyLibrary.filter(\.hasPlayableVideo)
        let source = playable.isEmpty ? studyLibrary : playable
        let withoutPasses = source.filter { !disliked.contains($0.categoryKind) }
        let base = withoutPasses.isEmpty ? source : withoutPasses
        // Interest boosts rank eligible clips; they must never bypass the learner's level gate.
        let pool = profile.gateContentByLevel
            ? base.filter { clip in
                guard let rank = JLPTVocabulary.rank(for: clip.dominantJLPT) else { return false }
                return rank <= min(5, targetJLPT + 1)
            }
            : base

        let mirror = tasteMirror()
        let likedIds = Set(profile.likedClipIds)
        let favoriteIds = Set(profile.favoriteClipIds)
        let seenIds = Set(profile.finishedClipIds)
        let followed = Set(profile.followedChannelNames)
        let explicitIds = Array(profile.likedClipIds.suffix(12)) + Array(profile.favoriteClipIds.suffix(6))
        let explicit = Set(explicitIds)
        let recentWatchIds = mirror.recentPositiveClips.reversed().filter { !explicit.contains($0) }.prefix(10)
        let anchors = (explicitIds.map { ($0, 1.0) } + recentWatchIds.map { ($0, 0.55) })
            .compactMap { id, strength -> (clip: Clip, words: Set<String>, strength: Double)? in
                guard let clip = clip(id: id) else { return nil }
                return (clip, contentWords(in: clip), strength)
            }
        let prior = max(0.25, 1 - Double(mirror.positives + explicit.count) * 0.12)
        let targetLevel = mirroredLevel(fallback: targetJLPT, mass: mirror.difficultyMass)

        func score(_ clip: Clip) -> Double {
            var s = 0.0
            let category = clip.categoryKind
            if disliked.contains(category) {
                s -= 80
            } else if liked.contains(category) {
                s += 50 * prior
            } else if motivated.contains(category) {
                s += 28 * prior
            } else if !wanted.isEmpty {
                s -= 18 * prior
            }
            s += min(55, max(-18, mirror.category[clip.category] ?? 0))
            s += min(30, max(-12, mirror.channel[clip.channelName] ?? 0))
            // Affinity comes from this clip's neighbors. A video already liked or watched
            // should leave room for new lessons even when it helped shape the recommendations.
            if !anchors.isEmpty {
                let words = contentWords(in: clip)
                let similarity = anchors.lazy.map { anchor -> Double in
                    let similarTopic = clip.category == anchor.clip.category ? 20.0 : 0
                    let sameCreator = clip.channelName == anchor.clip.channelName ? 16.0 : 0
                    let sharedWords = Double(min(words.intersection(anchor.words).count, 5)) * 3
                    return anchor.strength * (similarTopic + sameCreator + sharedWords)
                }.max() ?? 0
                s += similarity
            }
            if clip.category == mirror.lastPositiveCategory { s += 8 }
            if followed.contains(clip.channelName) { s += 22 }
            if likedIds.contains(clip.id) || favoriteIds.contains(clip.id) { s -= 55 }
            if let previous = mirror.clip[clip.id], previous < 0 { s -= 24 }
            if let rank = JLPTVocabulary.rank(for: clip.dominantJLPT) {
                s -= abs(Double(rank) - targetLevel) * 8
            } else {
                // Unrated clips remain browsable when gating is off, but verified
                // vocabulary matches rank first.
                s -= 14
            }
            if let difficulty = clip.curatedDifficulty {
                s -= abs(Double(difficulty.rank) - Double(level)) * 2
            }
            // Prefer vertical Shorts regardless of duration; some Shorts run longer than a minute.
            if clip.isPortraitVideo { s += 32 }
            s += durationFitScore(for: clip.durationSec, level: profile.readingLevel)
            s += savedVocabularyFitScore(for: clip)
            if clip.hasVerifiedTranscript { s += 4 }
            // Word-by-word karaoke is the core experience; line-only clips stay eligible but rank lower.
            let spoken = clip.lines.filter { !$0.tokens.isEmpty }
            if !spoken.isEmpty {
                s += 20 * Double(spoken.filter(\.hasWordTiming).count) / Double(spoken.count)
            }
            if seenIds.contains(clip.id) { s -= 400 }
            s += feedTieBreak(clip.id)
            return s
        }
        let ranked = pool.map { (clip: $0, value: score($0)) }
            .sorted { $0.value > $1.value }
            .map(\.clip)
        let discover: (Clip) -> Bool = { clip in
            !seenIds.contains(clip.id) && !explicit.contains(clip.id)
                && (mirror.clip[clip.id] ?? 0) == 0
                && !wanted.contains(clip.categoryKind)
                && (mirror.category[clip.category] ?? 0) >= 0
                && (mirror.category[clip.category] ?? 0) < 8
        }
        func order(_ candidates: [Clip]) -> [Clip] {
            let fresh = candidates.filter { !seenIds.contains($0.id) }
            let previouslyWatched = candidates.filter { seenIds.contains($0.id) }
            return spreadSimilar(fresh, discovery: prior < 1 ? discover : { _ in false })
                + spreadSimilar(previouslyWatched)
        }
        return order(ranked.filter(\.isPortraitVideo)) + order(ranked.filter { !$0.isPortraitVideo })
    }

    /// Clip length is a gentle preference, never an eligibility rule: complete, teachable
    /// excerpts should stay discoverable even when they fall outside the starting targets.
    private func durationFitScore(for duration: Double, level: ReadingLevel) -> Double {
        let preferred: ClosedRange<Double>
        switch level {
        case .beginner: preferred = 15...60
        case .intermediate: preferred = 30...90
        case .advanced: preferred = 45...120
        }
        let sessionUpper = min(preferred.upperBound, max(30, Double(profile.dailyGoalMinutes) * 12))
        let sessionRange = min(preferred.lowerBound, sessionUpper)...sessionUpper
        if sessionRange.contains(duration) { return 5 }
        let distance = duration < sessionRange.lowerBound
            ? sessionRange.lowerBound - duration
            : duration - sessionRange.upperBound
        return max(-8, 5 - distance / 6)
    }

    /// Re-encountering saved words gives the feed a lightweight memory of what the learner
    /// has actually studied. Cap the boost so genre, level, and fresh discovery still lead.
    private func savedVocabularyFitScore(for clip: Clip) -> Double {
        guard !lookedUpKeys.isEmpty else { return 0 }
        var matched = Set<String>()
        for token in clip.lines.flatMap(\.tokens) where token.tappable {
            let key = vocabularyCardKey(for: token)
            if lookedUpKeys.contains(key) { matched.insert(key) }
        }
        return min(Double(matched.count), 4) * 1.5
    }

    private func contentWords(in clip: Clip) -> Set<String> {
        Set(clip.lines.flatMap(\.tokens).filter { token in
            let pos = token.pos.lowercased()
            return token.tappable && (pos.contains("noun") || pos.contains("verb") ||
                pos.contains("adjective") || pos.contains("adverb"))
        }.map { vocabularyIdentity(for: $0) })
    }

    /// Recent behavior. Newer marks count more, so the feed follows what they just did.
    private struct TasteMirror {
        var category: [String: Double] = [:]
        var channel: [String: Double] = [:]
        var clip: [String: Double] = [:]
        var difficultyMass: [Int: Double] = [:]
        var lastPositiveCategory: String?
        var positives = 0
        var recentPositiveClips: [String] = []
    }

    private func tasteMirror() -> TasteMirror {
        var mirror = TasteMirror()
        let rows = profile.tasteTrace
        let count = rows.count
        let favorites = Set(profile.favoriteClipIds)
        for (index, row) in rows.enumerated() {
            let parts = row.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 4 else { continue }
            let weight: Double
            if let signal = ForYouWatchSignal(rawValue: parts[0]) {
                weight = signal.weight
            } else if parts[0] == "save" {
                weight = 4
            } else if parts[0] == "love", favorites.contains(parts[3]) {
                weight = 10
            } else {
                continue
            }
            let recency = count <= 1 ? 1.0 : 0.2 + 0.8 * (Double(index) / Double(count - 1))
            let amount = weight * recency
            mirror.category[parts[1], default: 0] += amount
            mirror.channel[parts[2], default: 0] += amount * 0.85
            mirror.clip[parts[3], default: 0] += amount
            if amount > 0 {
                mirror.positives += 1
                mirror.lastPositiveCategory = parts[1]
                mirror.recentPositiveClips.removeAll { $0 == parts[3] }
                mirror.recentPositiveClips.append(parts[3])
                if let watched = clip(id: parts[3]),
                   let rank = JLPTVocabulary.rank(for: watched.dominantJLPT) {
                    mirror.difficultyMass[rank, default: 0] += amount
                }
            }
        }
        return mirror
    }

    private func mirroredLevel(fallback: Int, mass: [Int: Double]) -> Double {
        let total = mass.values.reduce(0, +)
        guard total > 0 else { return Double(fallback) }
        let watched = mass.reduce(0) { $0 + Double($1.key) * $1.value } / total
        let pull = min(total / 12, 1)
        return Double(fallback) * (1 - pull) + watched * pull
    }

    /// Mix a different topic or creator into a long run of otherwise similar clips.
    private func spreadSimilar(_ ranked: [Clip], discovery: (Clip) -> Bool = { _ in false }) -> [Clip] {
        var rest = ranked
        var out: [Clip] = []
        while !rest.isEmpty {
            let index = ForYouPersonalization.nextIndex(
                in: rest, after: out, category: \.category, creator: \.channelName, discovery: discovery
            )
            out.append(rest.remove(at: index))
        }
        return out
    }

    func noteForYouWatch(_ signal: ForYouWatchSignal, clip: Clip) {
        if signal != .completed, profile.finishedClipIds.contains(clip.id) { return }
        if signal == .skipped, isLiked(clip.id) || isFavorite(clip.id) { return }
        rememberTaste(signal.rawValue, clip: clip)
    }

    private func rememberTaste(_ kind: String, clip: Clip) {
        var rows = profile.tasteTrace
        let separator: Character = "\u{1f}"
        if ForYouWatchSignal(rawValue: kind) != nil {
            rows.removeAll { row in
                let parts = row.split(separator: separator, omittingEmptySubsequences: false)
                return parts.count == 4 && parts[3] == clip.id
                    && ForYouWatchSignal(rawValue: String(parts[0])) != nil
            }
        } else {
            rows.removeAll { $0.hasPrefix("\(kind)\u{1f}") && $0.hasSuffix("\u{1f}\(clip.id)") }
        }
        rows.append([kind, clip.category, clip.channelName, clip.id].joined(separator: String(separator)))
        if rows.count > 40 { rows.removeFirst(rows.count - 40) }
        guard rows != profile.tasteTrace else { return }
        profile.tasteTrace = rows
        tasteRevision += 1
        save()
    }

    /// Keeps the clip we named during onboarding at the front of the first session.
    private var shouldPinFirstClip: Bool {
        guard profile.onboardingCompleted else { return false }
        return totalWatchSeconds - profile.feedbackBaselineWatchSeconds < 30
    }

    /// Stable per-person shuffle that only breaks ties. Taste and level always win.
    private func feedTieBreak(_ clipId: String) -> Double {
        var hash = 17
        let salt = profile.firstName.lowercased() + "|" + profile.motivations.sorted().joined(separator: ",")
        for byte in salt.utf8 { hash = hash &* 31 &+ Int(byte) }
        for byte in clipId.utf8 { hash = hash &* 31 &+ Int(byte) }
        return Double(abs(hash % 1000)) / 2500.0
    }

    // MARK: Favorites

    func isLiked(_ clipId: String) -> Bool { profile.likedClipIds.contains(clipId) }

    @discardableResult
    func toggleLike(_ clipId: String) -> Bool {
        if let index = profile.likedClipIds.firstIndex(of: clipId) {
            profile.likedClipIds.remove(at: index)
        } else {
            profile.likedClipIds.append(clipId)
        }
        tasteRevision += 1
        save()
        track(isLiked(clipId) ? "clip_liked" : "clip_unliked", props: ["clip": clipId])
        return isLiked(clipId)
    }

    func isFavorite(_ clipId: String) -> Bool {
        profile.favoriteClipIds.contains(clipId)
    }

    @discardableResult
    func toggleFavorite(_ clipId: String) -> Bool {
        if let index = profile.favoriteClipIds.firstIndex(of: clipId) {
            profile.favoriteClipIds.remove(at: index)
        } else {
            profile.favoriteClipIds.append(clipId)
        }
        save()
        if isFavorite(clipId), let clip = clip(id: clipId) {
            rememberTaste("love", clip: clip)
        } else {
            tasteRevision += 1
        }
        return isFavorite(clipId)
    }

    // MARK: Watch later / Library

    func isWatchLater(_ clipId: String) -> Bool {
        profile.watchLaterClipIds.contains(clipId)
    }

    @discardableResult
    func toggleWatchLater(_ clipId: String) -> Bool {
        if let index = profile.watchLaterClipIds.firstIndex(of: clipId) {
            profile.watchLaterClipIds.remove(at: index)
        } else {
            profile.watchLaterClipIds.append(clipId)
        }
        save()
        tasteRevision += 1
        return isWatchLater(clipId)
    }

    func hasFinished(_ clipId: String) -> Bool {
        profile.finishedClipIds.contains(clipId)
    }

    /// Clips for Library shelves.
    func libraryClips(shelf: LibraryShelf) -> [Clip] {
        let ids: [String]
        switch shelf {
        case .watched: ids = profile.finishedClipIds.reversed()
        case .liked: ids = profile.likedClipIds.reversed()
        case .saved: ids = profile.favoriteClipIds.reversed()
        case .later: ids = profile.watchLaterClipIds.reversed()
        }
        return ids.compactMap { clip(id: $0) }.filter(\.isStudyReady)
    }

    /// Rough clips remaining for today's minute goal (~45s average clip).
    var clipsLeftToday: Int {
        guard !isGoalReached else { return 0 }
        return max(1, Int(ceil(Double(minutesLeft) * 60 / 45)))
    }

    // MARK: Following

    func isFollowing(channel: String) -> Bool {
        profile.followedChannelNames.contains(channel)
    }

    @discardableResult
    func toggleFollow(channel: String) -> Bool {
        if let index = profile.followedChannelNames.firstIndex(of: channel) {
            profile.followedChannelNames.remove(at: index)
        } else {
            profile.followedChannelNames.append(channel)
        }
        followRevision += 1
        tasteRevision += 1
        save()
        track("channel_follow_toggled", props: ["channel": channel, "on": String(isFollowing(channel: channel))])
        return isFollowing(channel: channel)
    }

    /// Clips from followed channels, newest-feeling first (same scoring taste bias as For You).
    var followingClips: [Clip] {
        let followed = Set(profile.followedChannelNames)
        guard !followed.isEmpty else { return [] }
        return forYouClips.filter { followed.contains($0.channelName) }
    }

    /// Saves every tappable token on a line (double-tap gesture). Returns how many were recorded.
    @discardableResult
    func saveLine(clip: Clip, lineIndex: Int) -> Int {
        guard let line = clip.lines[safe: lineIndex] else { return 0 }
        var count = 0
        for token in line.tokens where token.tappable {
            let explanation = lexicon.instantExplanation(for: token)
            _ = recordTap(token: token, explanation: explanation, clip: clip, lineIndex: lineIndex, persist: false)
            count += 1
        }
        if count > 0 {
            rememberTaste("save", clip: clip)
            save()
            track("line_saved", props: ["clip": clip.id, "line": String(lineIndex), "words": String(count)])
        }
        return count
    }

    // MARK: Words

    var savedSentences: [SavedStudySentence] {
        guard let data = profile.savedSentencesData else { return [] }
        return (try? JSONDecoder().decode([SavedStudySentence].self, from: data)) ?? []
    }

    func toggleSavedSentence(_ sentence: SavedStudySentence) {
        var sentences = savedSentences
        if let index = sentences.firstIndex(where: { $0.id == sentence.id }) {
            sentences.remove(at: index)
        } else {
            sentences.insert(sentence, at: 0)
        }
        guard let data = try? JSONEncoder().encode(sentences) else { return }
        profile.savedSentencesData = data
        save()
    }

    static func wordKey(for token: Token) -> String {
        SavedWord.makeKey(surface: token.dictionaryForm, reading: token.dictionaryReading)
    }

    func vocabularyIdentity(for token: Token) -> String {
        let form = VocabularyForm(surface: token.surface, reading: token.reading,
                                  base: token.baseForm, baseReading: token.baseReading, pos: token.pos)
        if let identity = vocabularyIdentities[form] { return identity }
        let identity = lexicon.dictionaryIdentity(for: token)
        let key = SavedWord.makeKey(surface: identity.surface, reading: identity.reading)
        vocabularyIdentities[form] = key
        return key
    }

    private func vocabularyIdentity(for word: SavedWord) -> String {
        vocabularyIdentity(for: Token(surface: word.surface, reading: word.primaryReading, romaji: word.romaji,
                                      start: 0, end: 0, pos: word.pos))
    }

    private func vocabularyCardKey(for token: Token) -> String {
        let identity = vocabularyIdentity(for: token)
        return vocabularyCardKeys[identity] ?? identity
    }

    func vocabularyMark(for token: Token) -> VocabularyMark {
        mark(forIdentity: vocabularyIdentity(for: token))
    }

    func vocabularyMark(for word: SavedWord) -> VocabularyMark {
        mark(forIdentity: vocabularyIdentity(for: word))
    }

    private func mark(forIdentity identity: String) -> VocabularyMark {
        if let mark = vocabularyMarks[identity] { return mark }
        let mark = VocabularyMark()
        mark.reviewState = vocabularyCardKeys[identity].flatMap { wordStates[$0] }
        mark.hasEncountered = encounterOnlyKeys.contains(identity)
        vocabularyMarks[identity] = mark
        return mark
    }

    /// Preview-only dictionary lookups should color words without adding review cards.
    func recordVocabularyEncounter(_ token: Token) {
        let identity = vocabularyIdentity(for: token)
        guard rememberEncounterOnly(identity) else { return }
        save()
    }

    @discardableResult
    private func rememberEncounterOnly(_ identity: String) -> Bool {
        guard encounterOnlyKeys.insert(identity).inserted else { return false }
        vocabularyMarks[identity]?.hasEncountered = true
        profile.vocabularyEncounterData = try? JSONEncoder().encode(encounterOnlyKeys.sorted())
        return true
    }

    func isLookedUp(_ token: Token) -> Bool {
        vocabularyMark(for: token).encounter.hasEncountered
    }

    private func reloadLookedUpKeys() {
        let words = (try? context.fetch(FetchDescriptor<SavedWord>())) ?? []
        encounterOnlyKeys = profile.vocabularyEncounterData
            .flatMap { try? JSONDecoder().decode([String].self, from: $0) }.map(Set.init) ?? []
        lookedUpKeys = Set(words.map(\.key))
        wordStates = Dictionary(words.map { ($0.key, $0.state) }, uniquingKeysWith: { _, latest in latest })
        vocabularyCardKeys = [:]
        for word in words.sorted(by: { $0.addedAt < $1.addedAt }) {
            let identity = vocabularyIdentity(for: word)
            if vocabularyCardKeys[identity] == nil { vocabularyCardKeys[identity] = word.key }
        }
        for (identity, mark) in vocabularyMarks {
            let state = vocabularyCardKeys[identity].flatMap { wordStates[$0] }
            if mark.reviewState != state { mark.reviewState = state }
            let encountered = encounterOnlyKeys.contains(identity)
            if mark.hasEncountered != encountered { mark.hasEncountered = encountered }
        }
    }

    func wordState(for token: Token) -> SRSState? {
        vocabularyMark(for: token).reviewState
    }

    private func updateVocabularyMark(_ word: SavedWord, identity: String? = nil) {
        let identity = identity ?? vocabularyIdentity(for: word)
        if wordStates[word.key] != word.state { wordStates[word.key] = word.state }
        if vocabularyCardKeys[identity] == nil { vocabularyCardKeys[identity] = word.key }
        if vocabularyCardKeys[identity] == word.key,
           let mark = vocabularyMarks[identity], mark.reviewState != word.state {
            mark.reviewState = word.state
        }
    }

    private func fetchWord(key: String) -> SavedWord? {
        let descriptor = FetchDescriptor<SavedWord>(predicate: #Predicate { $0.key == key }, sortBy: [SortDescriptor(\.addedAt)])
        let matches = (try? context.fetch(descriptor)) ?? []
        guard let first = matches.first else { return nil }
        for duplicate in matches.dropFirst() {
            first.occurrenceCount += duplicate.occurrenceCount
            context.delete(duplicate)
        }
        return first
    }

    /// Upserts a tapped word with its sentence + clip context and increments its encounter count.
    /// Returns the new occurrence count. `occurrenceCount == 1` means this tap created the flashcard.
    @discardableResult
    func recordTap(token: Token, explanation: WordExplanation?, clip: Clip, lineIndex: Int, persist: Bool = true) -> Int {
        let identity = lexicon.dictionaryIdentity(for: token)
        let canonical = SavedWord.makeKey(surface: identity.surface, reading: identity.reading)
        let key = vocabularyCardKeys[canonical] ?? canonical
        let line = clip.lines[safe: lineIndex]
        let word: SavedWord
        let isNew: Bool
        if let existing = fetchWord(key: key) {
            word = existing
            isNew = false
        } else {
            isNew = true
            var readings = identity.reading.isEmpty ? [] : [identity.reading]
            if identity.surface == token.surface {
                readings += token.allReadings.filter { !readings.contains($0) }
            }
            word = SavedWord(
                key: key,
                surface: identity.surface,
                readings: readings,
                romaji: token.baseRomaji ?? lexicon.entry(for: identity.surface)?.romaji ?? token.dictionaryRomaji,
                pos: token.pos,
                conjugationClass: token.conjugationClass,
                jlpt: token.jlpt,
                definitions: WordExplanation.meaningfulDefinitions(explanation?.definitions ?? token.definitions),
                jaDefinitions: WordExplanation.meaningfulDefinitions(explanation?.jaDefinitions ?? token.jaDefinitions)
            )
            word.contextSentence = line?.text ?? ""
            word.contextSurface = token.surface
            word.contextClipId = clip.id
            word.contextLineIndex = lineIndex
            word.dueAt = Date().addingTimeInterval(Self.firstReviewDelay)
            context.insert(word)
        }
        let savedDefinitions = WordExplanation.meaningfulDefinitions(word.definitions)
        word.definitions = savedDefinitions.isEmpty
            ? WordExplanation.meaningfulDefinitions(explanation?.definitions ?? token.definitions) : savedDefinitions
        let savedJapanese = WordExplanation.meaningfulDefinitions(word.jaDefinitions)
        word.jaDefinitions = savedJapanese.isEmpty
            ? WordExplanation.meaningfulDefinitions(explanation?.jaDefinitions ?? token.jaDefinitions) : savedJapanese
        word.occurrenceCount += 1
        if word.contextSentence.isEmpty, let line {
            word.contextSentence = line.text
            word.contextSurface = token.surface
            word.contextClipId = clip.id
            word.contextLineIndex = lineIndex
        }
        if let line, word.contextClipId == clip.id, word.contextLineIndex == lineIndex,
           word.contextSentence == line.text, word.contextSurface == token.surface {
            if word.contextTranslation == nil { word.contextTranslation = line.translation }
            if word.contextWordOffset == nil, line.hasWordTiming, token.start.isFinite {
                word.contextWordOffset = token.start
            }
        }
        if !lookedUpKeys.contains(key) { lookedUpKeys.insert(key) }
        updateVocabularyMark(word, identity: canonical)
        if isNew {
            noteWeeklyWordSaved()
            updateStreakActivity(for: Date()) { $0.wordsSaved += 1 }
            noteFirstSessionTap()
        }
        if persist {
            rememberTaste("save", clip: clip)
            if isNew {
                track("vocab_saved", props: ["clip": clip.id])
            }
            save()
            refreshFirstReviewReminder()
            scheduleReviewAvailabilityRefresh()
        }
        return word.occurrenceCount
    }

    /// Removes a saved word from the deck (and from synced vocab).
    func removeWord(_ word: SavedWord) {
        let key = word.key
        if word.occurrenceCount > 0 { rememberEncounterOnly(vocabularyIdentity(for: word)) }
        let descriptor = FetchDescriptor<SavedWord>(predicate: #Predicate { $0.key == key })
        ((try? context.fetch(descriptor)) ?? []).forEach { context.delete($0) }
        save()
        reloadLookedUpKeys()
        refreshFirstReviewReminder()
        scheduleReviewAvailabilityRefresh()
        track("vocab_removed")
    }

    /// Mark a word known, familiar, or still learning without leaving the clip.
    func paint(token: Token, explanation: WordExplanation?, clip: Clip, lineIndex: Int, mark: SRSState) {
        _ = recordTap(token: token, explanation: explanation, clip: clip, lineIndex: lineIndex, persist: false)
        guard let word = fetchWord(key: vocabularyCardKey(for: token)) else { return }
        apply(mark, to: word)
        if mark != .new { noteFirstSessionGood() }
    }

    func paint(_ word: SavedWord, mark: SRSState) {
        apply(mark, to: word)
    }

    private func apply(_ mark: SRSState, to word: SavedWord, fromImport: Bool = false) {
        switch mark {
        case .known:
            word.state = .known
            word.intervalStepIndex = SRS.maxStep
            word.dueAt = Date().addingTimeInterval(365 * 86_400)
        case .easy:
            word.state = .easy
            word.intervalStepIndex = 3
            word.dueAt = Date().addingTimeInterval(21 * 86_400)
        case .familiar:
            word.state = .familiar
            word.intervalStepIndex = 2
            word.dueAt = Date().addingTimeInterval(7 * 86_400)
        case .learning:
            word.state = .learning
            word.intervalStepIndex = 0
            word.dueAt = Date().addingTimeInterval(Self.firstReviewDelay)
        case .new:
            word.state = .new
            word.intervalStepIndex = 0
            word.dueAt = Date().addingTimeInterval(Self.firstReviewDelay)
        }
        if fromImport { return }
        updateVocabularyMark(word)
        word.lastReviewedAt = Date()
        save()
        refreshFirstReviewReminder()
        scheduleReviewAvailabilityRefresh()
    }

    /// Imports plain Japanese headwords using the bundled dictionary.
    func importKnownWords(_ surfaces: [String]) throws -> (added: Int, updated: Int, unmatched: Int) {
        let saved = try context.fetch(FetchDescriptor<SavedWord>())
        let bySurface = Dictionary(grouping: saved, by: \.surface)
        var byKey = Dictionary(saved.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var inserted: [SavedWord] = []
        var previous: [(word: SavedWord, state: SRSState, step: Int, due: Date)] = []
        var added = 0
        var updated = 0
        var unmatched = 0
        for surface in surfaces {
            if let existing = bySurface[surface] {
                for word in existing where word.state != .known {
                    previous.append((word, word.state, word.intervalStepIndex, word.dueAt))
                    apply(.known, to: word, fromImport: true)
                    updated += 1
                }
                continue
            }
            guard let entry = lexicon.entry(for: surface) else {
                unmatched += 1
                continue
            }
            let token = Token(surface: entry.surface, reading: entry.readings.first, romaji: entry.romaji,
                              start: 0, end: 0, pos: entry.pos, baseForm: entry.baseForm, baseReading: entry.baseReading)
            let key = vocabularyCardKey(for: token)
            if let word = byKey[key] {
                if word.state != .known {
                    previous.append((word, word.state, word.intervalStepIndex, word.dueAt))
                    apply(.known, to: word, fromImport: true)
                    updated += 1
                }
                continue
            }
            let word = SavedWord(key: key, surface: entry.surface, readings: entry.readings,
                                 romaji: entry.romaji, pos: entry.pos, conjugationClass: entry.conjugationClass,
                                 jlpt: entry.jlpt, definitions: entry.definitions, jaDefinitions: entry.jaDefinitions)
            context.insert(word)
            inserted.append(word)
            byKey[key] = word
            apply(.known, to: word, fromImport: true)
            added += 1
        }
        if added + updated > 0 {
            do {
                try persistChanges()
            } catch {
                for item in previous {
                    item.word.state = item.state
                    item.word.intervalStepIndex = item.step
                    item.word.dueAt = item.due
                }
                for word in inserted { context.delete(word) }
                throw error
            }
            for word in inserted {
                lookedUpKeys.insert(word.key)
                updateVocabularyMark(word)
            }
            for item in previous { updateVocabularyMark(item.word) }
            refreshFirstReviewReminder()
            scheduleReviewAvailabilityRefresh()
        }
        return (added, updated, unmatched)
    }

    /// Imports into the existing vocabulary scheduler, preserving reviews on a matching card.
    func importReviewDeck(_ entries: [VocabularyImport.Word], named name: String) throws -> (added: Int, existing: Int) {
        let words = try context.fetch(FetchDescriptor<SavedWord>())
        var byKey = Dictionary(words.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let bySurface = Dictionary(grouping: words, by: \.surface)
        var keys: [String] = []
        var seen: Set<String> = []
        var inserted: [SavedWord] = []

        for entry in entries {
            let dictionary = lexicon.entry(for: entry.surface)
            let reading = entry.reading.isEmpty ? (dictionary?.readings.first ?? "") : entry.reading
            let token = Token(surface: entry.surface, reading: reading, romaji: dictionary?.romaji ?? "",
                              start: 0, end: 0, pos: dictionary?.pos ?? "", baseForm: dictionary?.baseForm,
                              baseReading: dictionary?.baseReading)
            let key = vocabularyCardKey(for: token)
            let candidates = bySurface[entry.surface, default: []]
            let matching = byKey[key] ?? (entry.reading.isEmpty && candidates.count == 1 ? candidates.first : nil)
            if let matching {
                if seen.insert(matching.key).inserted { keys.append(matching.key) }
                continue
            }
            guard seen.insert(key).inserted else { continue }
            let word = SavedWord(key: key, surface: entry.surface, readings: reading.isEmpty ? [] : [reading],
                                 romaji: dictionary?.romaji ?? "", pos: dictionary?.pos ?? "",
                                 conjugationClass: dictionary?.conjugationClass, jlpt: dictionary?.jlpt,
                                 definitions: entry.meaning.isEmpty ? (dictionary?.definitions ?? []) : [entry.meaning],
                                 jaDefinitions: dictionary?.jaDefinitions ?? [])
            word.contextSentence = entry.sentence
            context.insert(word)
            inserted.append(word)
            byKey[key] = word
            keys.append(key)
        }

        guard !keys.isEmpty else { throw VocabularyImport.Failure.empty }
        let deck = CustomDeck(name: name, filterKind: "imported", filterValue: UUID().uuidString,
                              importedWordKeys: keys)
        context.insert(deck)
        do {
            try persistChanges()
        } catch {
            context.delete(deck)
            for word in inserted { context.delete(word) }
            throw error
        }
        for word in inserted {
            lookedUpKeys.insert(word.key)
            updateVocabularyMark(word)
        }
        refreshFirstReviewReminder()
        scheduleReviewAvailabilityRefresh()
        return (inserted.count, keys.count - inserted.count)
    }

    private var deckReviewBudgets: [String: DeckReviewBudget] {
        get {
            guard let data = profile.deckReviewBudgetData else { return [:] }
            return (try? JSONDecoder().decode([String: DeckReviewBudget].self, from: data)) ?? [:]
        }
        set { profile.deckReviewBudgetData = try? JSONEncoder().encode(newValue) }
    }

    func deckCardLimit(_ deckID: String) -> Int? {
        deckReviewBudgets[deckID]?.limit
    }

    func deckCardsRemaining(_ deckID: String, at date: Date = Date()) -> Int? {
        deckReviewBudgets[deckID]?.remaining(on: Self.streakDayKey(date))
    }

    func setDeckCardLimit(_ limit: Int?, for deckID: String) {
        var budgets = deckReviewBudgets
        budgets[deckID, default: DeckReviewBudget()].limit = limit.map { min(200, max(1, $0)) }
        deckReviewBudgets = budgets
        save()
    }

    /// Due cards the learner actually meets, most-seen first.
    func relevantDueKeys(limit: Int = 10) -> [String] {
        let words = (try? context.fetch(FetchDescriptor<SavedWord>())) ?? []
        return ReviewQueue.due(in: words).prefix(max(0, limit)).map(\.key)
    }

    /// Re-evaluates when any learning card becomes due, including one-minute Again cards.
    private func scheduleReviewAvailabilityRefresh() {
        reviewAvailabilityTask?.cancel()
        let now = Date()
        let words = (try? context.fetch(FetchDescriptor<SavedWord>())) ?? []
        guard let nextDue = words
            .filter({ $0.state != .known && $0.dueAt > now })
            .map(\.dueAt)
            .min() else { return }
        let wait = max(1, nextDue.timeIntervalSince(now))
        reviewAvailabilityTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.reviewAvailabilityRevision += 1
            self.refreshAllReminders()
            self.scheduleReviewAvailabilityRefresh()
        }
    }

    /// POS / JLPT pockets with the most struggling cards.
    func weakWordPockets(limit: Int = 3) -> [WeakWordPocket] {
        let words = (try? context.fetch(FetchDescriptor<SavedWord>())) ?? []
        let struggling = words.filter { $0.state == .new || $0.state == .learning || ($0.state == .familiar && $0.occurrenceCount >= 2) }
        guard !struggling.isEmpty else { return [] }

        var byPos: [String: [SavedWord]] = [:]
        for word in struggling {
            let label = StudyPosFilter.normalizedLabel(for: word.pos)
            byPos[label, default: []].append(word)
        }
        var pockets: [WeakWordPocket] = byPos
            .map { key, group in
                let keys = group.sorted { $0.occurrenceCount > $1.occurrenceCount }.prefix(8).map(\.key)
                return WeakWordPocket(
                    title: key,
                    subtitle: "\(group.count) words still soft — short review tightens this pocket",
                    keys: Array(keys)
                )
            }
            .sorted { $0.keys.count > $1.keys.count }

        let n5 = struggling.filter { $0.jlpt == "N5" && (StudyPosFilter.verb.matches($0.pos) || StudyPosFilter.particle.matches($0.pos)) }
        if n5.count >= 3 {
            pockets.insert(
                WeakWordPocket(
                    title: "N5 verbs & particles",
                    subtitle: "Core beginner forms that keep showing up",
                    keys: Array(n5.prefix(8).map(\.key))
                ),
                at: 0
            )
        }
        return Array(pockets.prefix(limit))
    }

    /// When a spoken token matches a saved word that isn't known yet, surface a one-shot toast.
    func noteSpokenWordCameBack(token: Token, clipId: String) {
        let key = vocabularyCardKey(for: token)
        guard key != lastCameBackProbeKey else { return }
        lastCameBackProbeKey = key
        guard lookedUpKeys.contains(key), wordStates[key] != .known else { return }
        let day = Self.dayKey(Date())
        let toastKey = "\(day)|\(key)"
        guard !cameBackShownKeys.contains(toastKey) else { return }
        cameBackShownKeys.insert(toastKey)
        noteWildCatch(surface: token.surface, day: day)
        let gloss = fetchWord(key: key)?.gloss ?? token.definitions.first ?? ""
        cameBackToast = CameBackPayload(surface: token.surface, gloss: gloss, wordKey: key, clipId: clipId)
        track("word_came_back", props: ["word": token.surface])
    }

    func dismissCameBackToast() {
        cameBackToast = nil
    }

    /// Reset-or-bump the daily "caught in the wild" counter when a saved word reappears.
    private func noteWildCatch(surface: String, day: String) {
        if profile.wildCatchDayKey != day {
            profile.wildCatchDayKey = day
            profile.wildCatchCountToday = 0
            profile.wildCatchSurfacesData = nil
        }
        var surfaces = (try? JSONDecoder().decode([String].self, from: profile.wildCatchSurfacesData ?? Data())) ?? []
        guard !surfaces.contains(surface) else { return }
        surfaces.insert(surface, at: 0)
        if surfaces.count > 40 { surfaces = Array(surfaces.prefix(40)) }
        profile.wildCatchCountToday = surfaces.count
        profile.wildCatchSurfacesData = try? JSONEncoder().encode(surfaces)
        save()
    }

    var wildCatchesToday: [String] {
        let day = Self.dayKey(Date())
        guard profile.wildCatchDayKey == day else { return [] }
        return (try? JSONDecoder().decode([String].self, from: profile.wildCatchSurfacesData ?? Data())) ?? []
    }

    var wildCatchCountToday: Int {
        let day = Self.dayKey(Date())
        return profile.wildCatchDayKey == day ? profile.wildCatchCountToday : 0
    }

    var immersionHours: Double { totalWatchSeconds / 3600.0 }

    var immersionLevel: ImmersionHoursLevel? {
        ImmersionHoursLevel.current(hours: immersionHours)
    }

    var nextImmersionLevel: ImmersionHoursLevel? {
        ImmersionHoursLevel.next(after: immersionHours)
    }

    /// Words looked up / saved today (distinct).
    var wordsCaughtToday: Int {
        let day = Self.dayKey(Date())
        let context = container.mainContext
        let words = (try? context.fetch(FetchDescriptor<SavedWord>())) ?? []
        return words.filter { Self.dayKey($0.addedAt) == day }.count
    }

    func noteClipComprehension(_ clip: Clip) {
        let result = ClipComprehension.measure(clip: clip) { wordState(for: $0) }
        profile.lastClipComprehension = result.percent
        ensureWeeklyStatsBucket()
        profile.weeklyComprehensionSum += result.percent
        profile.weeklyComprehensionSamples += 1
        save()
        track("clip_comprehension", props: ["clip": clip.id, "percent": String(result.percent)])
    }

    var weeklyComprehensionAverage: Int? {
        ensureWeeklyStatsBucket()
        guard profile.weeklyComprehensionSamples > 0 else { return nil }
        return profile.weeklyComprehensionSum / max(1, profile.weeklyComprehensionSamples)
    }

    func seriesMastery(limit: Int = 8) -> [SeriesMastery] {
        let context = container.mainContext
        let words = (try? context.fetch(FetchDescriptor<SavedWord>())) ?? []
        var seen: [String: Set<String>] = [:]
        var known: [String: Set<String>] = [:]
        for word in words {
            guard let channel = clip(id: word.contextClipId)?.channelName, !channel.isEmpty else { continue }
            seen[channel, default: []].insert(word.key)
            if word.state == .known || word.state == .easy {
                known[channel, default: []].insert(word.key)
            }
        }
        return seen.map { channel, keys in
            SeriesMastery(
                channelName: channel,
                knownUnique: known[channel]?.count ?? 0,
                seenUnique: keys.count
            )
        }
        .sorted { $0.seenUnique > $1.seenUnique }
        .prefix(limit)
        .map { $0 }
    }

    func kanjiWallProgress() -> KanjiWallProgress {
        let context = container.mainContext
        let words = (try? context.fetch(FetchDescriptor<SavedWord>())) ?? []
        let known = words.filter { $0.state == .known || $0.state == .easy }.map(\.surface)
        return KanjiWallProgress.from(knownSurfaces: known)
    }

    // MARK: First-session win

    func advanceFirstSession(to step: FirstSessionStep) {
        guard profile.firstSessionStep >= 0, profile.firstSessionStep < FirstSessionStep.done.rawValue else { return }
        if step.rawValue > profile.firstSessionStep {
            profile.firstSessionStep = step.rawValue
            save()
        }
    }

    func noteFirstSessionTap() {
        advanceFirstSession(to: .hear)
    }

    func noteFirstSessionHeard() {
        advanceFirstSession(to: .good)
        track("word_heard")
    }

    /// True when this install already finished/skipped the old coach or is clearly not new,
    /// so the guided tour is marked done instead of shown.
    var guidedTourLegacyFinished: Bool {
        // Only a finished (done) or skipped (-1) old coach counts; the onboarding demo tap
        // also nudges the step forward, so in-between values still get the tour.
        profile.firstSessionStep < 0
            || profile.firstSessionStep >= FirstSessionStep.done.rawValue
            || profile.mainAppOpenCount > 2
    }

    func noteFirstSessionGood() {
        advanceFirstSession(to: .done)
        track("first_session_win")
    }

    func skipFirstSessionCoach() {
        profile.firstSessionStep = -1
        save()
    }

    // MARK: Streak freeze

    /// Refreshes the once-per-week freeze allowance and patches a missed day when eligible.
    func refreshStreakFreezeIfNeeded() {
        let week = Self.weekKey(Date())
        var changed = false
        if profile.streakFreezeWeekKey != week {
            profile.streakFreezeWeekKey = week
            profile.streakFreezeRemaining = 1
            profile.streakFreezeUsedDay = ""
            changed = true
        }
        if applyStreakFreezeIfNeeded() {
            changed = true
        } else if changed {
            save()
        }
    }

    /// If yesterday's streak day was missed but the day before was active, consume one freeze.
    @discardableResult
    private func applyStreakFreezeIfNeeded() -> Bool {
        guard profile.streakFreezeRemaining > 0, profile.streakFreezeUsedDay.isEmpty else { return false }
        let calendar = Calendar.current
        let startMinutes = UserDefaults.standard.integer(forKey: "jojo.streakDayStartMinutes")
        let logicalToday = calendar.date(byAdding: .minute, value: -startMinutes, to: Date()) ?? Date()
        let today = calendar.startOfDay(for: logicalToday)
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today),
              let dayBefore = calendar.date(byAdding: .day, value: -2, to: today) else { return false }
        let yKey = Self.dayKey(yesterday)
        let beforeKey = Self.dayKey(dayBefore)
        // Only freeze when today hasn't started and yesterday is empty but the streak was alive.
        guard studySeconds(for: today) < 60,
              studySeconds(for: yesterday) < 60,
              studySeconds(for: dayBefore) >= 60 else { return false }
        var patched = streakActivity[yKey] ?? StreakDayActivity()
        patched.streakFreezeSeconds = max(patched.streakFreezeSeconds, 60)
        streakActivity[yKey] = patched
        profile.streakFreezeRemaining = 0
        profile.streakFreezeUsedDay = yKey
        profile.streakActivityData = try? JSONEncoder().encode(streakActivity)
        save()
        track("streak_freeze_used", props: ["day": yKey])
        return true
    }

    static func weekKey(_ date: Date) -> String {
        let cal = Calendar.current
        let week = cal.component(.weekOfYear, from: date)
        let year = cal.component(.yearForWeekOfYear, from: date)
        return String(format: "%04d-W%02d", year, week)
    }

    func ensureWeeklyStatsBucket() {
        let week = Self.weekKey(Date())
        guard profile.weeklyStatsWeekKey != week else { return }
        profile.weeklyStatsWeekKey = week
        profile.weeklyReviewCount = 0
        profile.weeklyWordsSaved = 0
        profile.weeklyComprehensionSum = 0
        profile.weeklyComprehensionSamples = 0
        save()
    }

    func noteWeeklyWordSaved() {
        ensureWeeklyStatsBucket()
        profile.weeklyWordsSaved += 1
        save()
    }

    func markWeeklyReportSeen() {
        profile.lastWeeklyReportWeek = Self.weekKey(Date())
        save()
    }

    var shouldOfferWeeklyReport: Bool {
        guard profile.onboardingCompleted else { return false }
        return profile.lastWeeklyReportWeek != Self.weekKey(Date())
            && Calendar.current.component(.weekday, from: Date()) == 1 // Sunday nudge
            && weeklyMinutes.contains { $0.minutes > 0 }
    }

    func buildWeeklyReport() -> WeeklyLearningReport {
        ensureWeeklyStatsBucket()
        let minutes = Int(weeklyMinutes.reduce(0) { $0 + $1.minutes }.rounded())
        let goalDays = weeklyMinutes.filter { $0.minutes * 60 >= dailyGoalSeconds }.count
        let words = (try? context.fetch(FetchDescriptor<SavedWord>())) ?? []
        let top = words.sorted { $0.occurrenceCount > $1.occurrenceCount }.prefix(5).map(\.surface)
        let weak = weakWordPockets(limit: 1).first?.title
        let headline: String
        if minutes >= profile.dailyGoalMinutes * 5 {
            headline = "Strong week"
        } else if minutes > 0 {
            headline = "You showed up"
        } else {
            headline = "Quiet week"
        }
        return WeeklyLearningReport(
            headline: headline,
            subtitle: minutes > 0
                ? "\(minutes) minutes in real Japanese — streak \(currentStreak)."
                : "Open For You for a few minutes and next Sunday will look different.",
            minutesWatched: minutes,
            wordsSaved: profile.weeklyWordsSaved,
            cardsReviewed: profile.weeklyReviewCount,
            streak: currentStreak,
            goalDays: goalDays,
            dayMinutes: weeklyMinutes,
            topWords: Array(top),
            weakPocketTitle: weak
        )
    }

    /// Clip teaser used by contextual local notifications.
    func reminderClipTeaser() -> (title: String, channel: String, clipId: String)? {
        let words = (try? context.fetch(FetchDescriptor<SavedWord>())) ?? []
        if let due = words.filter({ $0.dueAt <= Date() && !$0.contextClipId.isEmpty }).sorted(by: { $0.dueAt < $1.dueAt }).first,
           let clip = clip(id: due.contextClipId) {
            return (clip.title, clip.channelName, clip.id)
        }
        if let clip = forYouClips.first(where: { !profile.finishedClipIds.contains($0.id) }) {
            return (clip.title, clip.channelName, clip.id)
        }
        if let id = profile.firstClipId, let clip = clip(id: id) {
            return (clip.title, clip.channelName, clip.id)
        }
        if let clip = forYouClips.first {
            return (clip.title, clip.channelName, clip.id)
        }
        return nil
    }

    /// Saves a word read from a photo or screenshot. The sentence is the line it was found in.
    @discardableResult
    func saveCaptured(hit: CaptureHit) -> Bool {
        let token = Token(surface: hit.surface, reading: hit.reading, romaji: hit.romaji,
                          start: 0, end: 0, pos: hit.pos)
        let identity = lexicon.dictionaryIdentity(for: token)
        let key = vocabularyCardKey(for: token)
        let word: SavedWord
        let isNew: Bool
        if let existing = fetchWord(key: key) {
            word = existing
            isNew = false
        } else {
            isNew = true
            word = SavedWord(
                key: key,
                surface: identity.surface,
                readings: identity.reading.isEmpty ? [] : [identity.reading],
                romaji: hit.romaji,
                pos: hit.pos,
                conjugationClass: hit.conjugationClass,
                jlpt: hit.jlpt,
                definitions: hit.definitions,
                jaDefinitions: hit.jaDefinitions
            )
            word.contextSentence = hit.sentence
            word.contextSurface = hit.surface
            word.contextClipId = ""
            word.contextLineIndex = 0
            word.dueAt = Date().addingTimeInterval(Self.firstReviewDelay)
            context.insert(word)
        }
        word.occurrenceCount += 1
        if word.contextSentence.isEmpty {
            word.contextSentence = hit.sentence
            word.contextSurface = hit.surface
        }
        lookedUpKeys.insert(key)
        updateVocabularyMark(word)
        save()
        if isNew {
            refreshFirstReviewReminder()
            scheduleReviewAvailabilityRefresh()
        }
        track("capture_word_saved", props: ["surface": hit.surface, "new": String(isNew)])
        return isNew
    }

    func markVocabSaveCoachSeen() {
        guard !profile.didShowVocabSaveCoach else { return }
        profile.didShowVocabSaveCoach = true
        save()
    }

    /// Keeps the in-sentence explanation on the saved word so review can show it offline.
    /// A fallback note fills an empty card. A live note replaces whatever is stored.
    func rememberContext(_ note: String, token: Token, preferExisting: Bool) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let word = fetchWord(key: vocabularyCardKey(for: token)) else { return }
        if preferExisting, !word.contextNote.isEmpty, !word.contextNote.contains("means “this word”") { return }
        guard word.contextNote != trimmed else { return }
        word.contextNote = trimmed
        save()
    }

    /// Resolve meanings already on this device before asking a remote service.
    func localWordExplanation(for token: Token, sentence: String) -> WordExplanation? {
        var local = lexicon.instantExplanation(for: token)
        if local?.hasEnglishMeaning == true { return local }
        let key = WordExplainService.lookupKey(for: token, sentence: sentence)
        let cached = (try? context.fetch(FetchDescriptor<CachedExplanation>(
            predicate: #Predicate { $0.cacheKey == key }
        ))) ?? []
        if let row = cached.first,
           let explanation = WordExplainService.decodeLookup(row.payload, token: token, source: .cache) {
            local = local?.fillingMissingDefinitions(from: explanation) ?? explanation
            if local?.hasEnglishMeaning == true { return local }
        }
        guard let word = fetchWord(key: vocabularyCardKey(for: token)) else { return local }
        let explanation = WordExplanation(
            word: token.surface, readings: token.allReadings.isEmpty ? word.readings : token.allReadings,
            romaji: token.romaji.isEmpty ? word.romaji : token.romaji, pos: word.pos,
            conjugationClass: word.conjugationClass, jlpt: word.jlpt,
            definitions: word.definitions, jaDefinitions: word.jaDefinitions,
            formalityNote: token.formality, source: .cache
        )
        return explanation.hasMeaning ? (local?.fillingMissingDefinitions(from: explanation) ?? explanation) : local
    }

    /// Upgrades a saved word's definitions once a live explanation arrives.
    func updateDefinitions(for token: Token, with explanation: WordExplanation) {
        guard explanation.source == .live || explanation.source == .cache,
              let word = fetchWord(key: vocabularyCardKey(for: token)) else { return }
        let definitions = explanation.englishDefinitions
        let japanese = WordExplanation.meaningfulDefinitions(explanation.jaDefinitions)
        if !definitions.isEmpty { word.definitions = definitions }
        if !japanese.isEmpty { word.jaDefinitions = japanese }
        if word.conjugationClass == nil { word.conjugationClass = explanation.conjugationClass }
        save()
    }

    func persistCache(_ payload: CachePayload?) {
        guard let payload else { return }
        let key = payload.key
        let existing = (try? context.fetch(FetchDescriptor<CachedExplanation>(predicate: #Predicate { $0.cacheKey == key }))) ?? []
        if let row = existing.first {
            row.payload = payload.data
            row.createdAt = Date()
        } else {
            context.insert(CachedExplanation(cacheKey: payload.key, kind: payload.kind, payload: payload.data))
        }
        save()
    }

    private func preloadCaches() {
        let rows = (try? context.fetch(FetchDescriptor<CachedExplanation>())) ?? []
        guard !rows.isEmpty else { return }
        var entries: [String: Data] = [:]
        for row in rows { entries[row.cacheKey] = row.payload }
        let service = explainService
        Task { await service.preload(entries) }
    }

    // MARK: Review scheduling

    @discardableResult
    func answer(_ word: SavedWord, good: Bool, deckID: String? = nil) -> Bool {
        if let deckID {
            let day = Self.streakDayKey(Date())
            var budgets = deckReviewBudgets
            var budget = budgets[deckID] ?? DeckReviewBudget()
            guard budget.remaining(on: day) != 0 else { return false }
            budget.record(on: day)
            budgets[deckID] = budget
            deckReviewBudgets = budgets
        }
        if good {
            let interval = SRS.goodInterval(fromStep: word.intervalStepIndex)
            word.intervalStepIndex = min(word.intervalStepIndex + 1, SRS.maxStep)
            word.dueAt = Date().addingTimeInterval(interval)
            if interval >= SRS.knownThreshold {
                word.state = .known
            } else if word.state == .easy || word.state == .familiar {
                // Keep manual paint marks through Good until the known threshold.
            } else {
                word.state = .learning
            }
            if firstSessionCoach == .good || firstSessionCoach == .hear {
                noteFirstSessionGood()
            }
        } else {
            word.intervalStepIndex = 0
            word.dueAt = Date().addingTimeInterval(SRS.againInterval)
            word.state = .learning
        }
        word.lastReviewedAt = Date()
        updateVocabularyMark(word)
        ensureWeeklyStatsBucket()
        profile.weeklyReviewCount += 1
        updateStreakActivity(for: Date()) { $0.cardsReviewed += 1 }
        save()
        reviewAvailabilityRevision += 1
        refreshAllReminders()
        scheduleReviewAvailabilityRefresh()
        return true
    }

    // MARK: Watch time & goal

    static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func streakDayKey(_ date: Date) -> String {
        let startMinutes = UserDefaults.standard.integer(forKey: "jojo.streakDayStartMinutes")
        let adjustedDate = Calendar.current.date(byAdding: .minute, value: -startMinutes, to: date) ?? date
        return dayKey(adjustedDate)
    }

    func setStreakDayStartMinutes(_ minutes: Int) {
        let value = min(1439, max(0, minutes))
        profile.streakDayStartMinutes = value
        UserDefaults.standard.set(value, forKey: "jojo.streakDayStartMinutes")
        profile.streak = currentStreak
        save()
    }

    func activity(for date: Date) -> StreakDayActivity {
        streakActivity[Self.dayKey(date)] ?? StreakDayActivity()
    }

    func studySeconds(for date: Date) -> Double {
        let key = Self.dayKey(date)
        if let activity = streakActivity[key] {
            let trackedSeconds = activity.videoSeconds + activity.flashcardSeconds + activity.streakFreezeSeconds
            if trackedSeconds > 0 { return trackedSeconds }
        }
        return watchLog[key] ?? 0
    }

    func addFlashcardStudy(seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        updateStreakActivity(for: Date()) { $0.flashcardSeconds += seconds }
        profile.streakActivityData = try? JSONEncoder().encode(streakActivity)
        profile.streak = currentStreak
        save()
    }

    private func updateStreakActivity(
        for date: Date,
        persist: Bool = true,
        change: (inout StreakDayActivity) -> Void
    ) {
        let key = Self.streakDayKey(date)
        var activity = streakActivity[key] ?? StreakDayActivity()
        change(&activity)
        streakActivity[key] = activity
        if persist { profile.streakActivityData = try? JSONEncoder().encode(streakActivity) }
    }

    var todayWatchedSeconds: Double { watchLog[Self.dayKey(Date())] ?? 0 }
    var dailyGoalSeconds: Double { Double(max(profile.dailyGoalMinutes, 1) * 60) }
    var goalProgress: Double { min(todayWatchedSeconds / dailyGoalSeconds, 1) }
    var isGoalReached: Bool { todayWatchedSeconds >= dailyGoalSeconds }
    var minutesLeft: Int { max(0, Int(ceil((dailyGoalSeconds - todayWatchedSeconds) / 60))) }
    var totalWatchSeconds: Double { watchLog.values.reduce(0, +) }

    /// Puts a finished clip behind ones the learner has not seen. Finishing it again keeps it at the back.
    func markClipFinished(_ id: String, recordPreference: Bool) {
        guard !id.isEmpty else { return }
        DailyPlanProgress.mark(.watch)
        var ids = profile.finishedClipIds
        ids.removeAll { $0 == id }
        ids.append(id)
        let changed = ids != profile.finishedClipIds
        if changed { profile.finishedClipIds = ids }
        if let clip = clip(id: id) {
            noteClipComprehension(clip)
            track("clip_completed", props: [
                "clip": id,
                "duration_seconds": String(Int(clip.durationSec)),
                "understood_percent": String(profile.lastClipComprehension),
            ])
            if recordPreference { noteForYouWatch(.completed, clip: clip) }
        }
        if changed { save() }
    }

    func addWatch(seconds: Double, clipId: String? = nil) {
        // Watching counts as active use even without touches.
        SessionTracker.shared.noteActivity()
        GuidanceCenter.shared.noteWatched(seconds: seconds)
        let now = Date()
        let key = Self.dayKey(now)
        let wasReached = isGoalReached
        watchLog[key, default: 0] += seconds
        updateStreakActivity(for: now, persist: false) { activity in
            activity.videoSeconds += seconds
            if let clipId, !activity.watchedClipIds.contains(clipId) {
                activity.watchedClipIds.append(clipId)
            }
        }
        unsavedWatchSeconds += seconds
        if !wasReached, isGoalReached, profile.lastGoalCelebratedDay != key {
            profile.lastGoalCelebratedDay = key
            goalCelebrationCount += 1
            Haptics.success()
            NotificationService.cancelDailyReminderToday()
            NotificationService.cancelStreakAtRisk()
            track("daily_goal_reached", props: ["minutes": String(profile.dailyGoalMinutes)])
            persistWatchLog()
        } else if unsavedWatchSeconds >= 10 {
            persistWatchLog()
        }
    }

    func persistWatchLog() {
        unsavedWatchSeconds = 0
        profile.watchLogData = try? JSONEncoder().encode(watchLog)
        profile.streakActivityData = try? JSONEncoder().encode(streakActivity)
        profile.streak = currentStreak
        save()
    }

    /// Consecutive streak days with at least one minute of tracked study, ending today
    /// (or yesterday if today's custom rollover window hasn't started).
    /// A once-per-week soft freeze can patch a single missed day into the watch log via `refreshStreakFreezeIfNeeded()`.
    var currentStreak: Int {
        let calendar = Calendar.current
        let startMinutes = UserDefaults.standard.integer(forKey: "jojo.streakDayStartMinutes")
        let logicalNow = calendar.date(byAdding: .minute, value: -startMinutes, to: Date()) ?? Date()
        var day = calendar.startOfDay(for: logicalNow)
        if studySeconds(for: day) < 60 {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = yesterday
        }
        var streak = 0
        while studySeconds(for: day) >= 60 {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return streak
    }

    var streakFreezeAvailable: Bool {
        profile.streakFreezeRemaining > 0
    }

    /// Minutes watched for each of the last 7 days (oldest first).
    var weeklyMinutes: [DayMinutes] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<7).reversed().compactMap { offset -> DayMinutes? in
            guard let date = calendar.date(byAdding: .day, value: -offset, to: today) else { return nil }
            return DayMinutes(date: date, minutes: (watchLog[Self.dayKey(date)] ?? 0) / 60)
        }
    }

    func setDailyGoal(_ minutes: Int) {
        profile.dailyGoalMinutes = min(120, max(1, minutes))
        tasteRevision += 1
        save()
        refreshAllReminders()
    }

    /// Older builds stored the accent in `appearanceMode` (`sakura`, `plum`, `orange`, `system`).
    /// Light and dark now apply to whichever accent is selected. Lavender becomes Sakura; Orange becomes Amber.
    private func migrateAppearanceIfNeeded() {
        switch profile.appearanceMode {
        case "plum", "purple":
            profile.accentTheme = AccentTheme.sakura.rawValue
            profile.appearanceMode = JojoScheme.dark.rawValue
        case "orange":
            profile.accentTheme = AccentTheme.amber.rawValue
            profile.appearanceMode = JojoScheme.dark.rawValue
        case "sakura", "system":
            profile.accentTheme = AccentTheme.sakura.rawValue
            profile.appearanceMode = JojoScheme.dark.rawValue
        case "light", "dark":
            migrateAccentThemeIfNeeded()
        default:
            profile.appearanceMode = JojoScheme.dark.rawValue
            migrateAccentThemeIfNeeded()
        }
        migrateAccentThemeIfNeeded()
    }

    /// Maps retired accent names onto Sakura or Amber.
    private func migrateAccentThemeIfNeeded() {
        switch profile.accentTheme {
        case "plum", "purple":
            profile.accentTheme = AccentTheme.sakura.rawValue
        case "orange":
            profile.accentTheme = AccentTheme.amber.rawValue
        default:
            if AccentTheme(rawValue: profile.accentTheme) == nil {
                profile.accentTheme = AccentTheme.amber.rawValue
            }
        }
    }

    func setTheme(_ theme: AccentTheme) {
        profile.theme = theme
        JojoPalette.activate(theme: theme, scheme: profile.scheme)
        save()
    }

    func setScheme(_ scheme: JojoScheme) {
        profile.scheme = scheme
        JojoPalette.activate(theme: profile.theme, scheme: scheme)
        save()
    }

    func setGlowLevel(_ level: GlowLevel) {
        profile.glow = level
        save()
    }

    func setFullTextGlow(_ enabled: Bool) {
        profile.fullTextGlow = enabled
        save()
    }

    /// Puts the saved theme back after a Sakura-only marketing demo.
    func restorePalette() {
        JojoPalette.activate(theme: profile.theme, scheme: profile.scheme)
    }

    func completeSubtitleSetup() {
        guard !profile.subtitleSetupCompleted else { return }
        profile.subtitleSetupCompleted = true
        save()
    }

    func setDailyVocabularyGoal(_ words: Int) {
        profile.dailyVocabularyGoal = min(50, max(1, words))
        save()
    }

    func setLearningMode(_ mode: LearningMode) {
        let display = mode.display
        profile.subtitles = display.english == .hidden ? .japanese : .both
        profile.furiganaMode = display.furigana ? .on : .off
        profile.showRomaji = display.romaji
        profile.englishVisibility = display.english.rawValue
        save()
    }

    func setEnglishVisibility(_ visibility: EnglishVisibility) {
        profile.englishVisibility = visibility.rawValue
        profile.subtitles = visibility == .hidden ? .japanese : .both
        save()
    }

    func setSubtitleMode(_ mode: SubtitleMode) {
        profile.subtitles = mode
        // The existing language picker continues to mean always-visible English.
        profile.englishVisibility = EnglishVisibility.shown.rawValue
        save()
    }

    func setShowFurigana(_ enabled: Bool) {
        profile.furiganaMode = enabled ? .on : .off
        save()
    }

    func setFuriganaMode(_ mode: FuriganaMode) {
        profile.furiganaMode = mode
        save()
    }

    func cycleFuriganaMode() {
        profile.furiganaMode = profile.furiganaMode.next
        save()
    }

    func setShowRomaji(_ enabled: Bool) {
        profile.showRomaji = enabled
        save()
    }

    func setDictionaryMode(_ mode: DictionaryMode) {
        profile.dictionary = mode
        save()
    }

    func setHideDailyGoalBar(_ hide: Bool) {
        profile.hideDailyGoalBar = hide
        save()
    }

    func setFadeWatchChrome(_ enabled: Bool) {
        profile.fadeWatchChrome = enabled
        if !enabled { feedChromeHidden = false }
        save()
    }

    func setAutoAdvanceEnabled(_ enabled: Bool) {
        profile.autoAdvanceEnabled = enabled
        save()
    }

    func setAutoAdvancePause(_ seconds: Double) {
        profile.autoAdvancePauseSeconds = min(3, max(0, (seconds * 2).rounded() / 2))
        save()
    }

    func setGateContentByLevel(_ enabled: Bool) {
        profile.gateContentByLevel = enabled
        tasteRevision += 1
        save()
    }

    func setReadingLevel(_ level: ReadingLevel) {
        profile.readingLevel = level
        tasteRevision += 1
        save()
    }

    /// Persist one exact JLPT selection and refresh the For You ranking immediately.
    func setJLPTLevel(_ level: JLPTStep) {
        UserDefaults.standard.set(level.rawValue, forKey: "jojo.jlptLevel")
        profile.readingLevel = level.readingLevel
        rankedCache = nil
        rankedCacheKey = ""
        tasteRevision += 1
        assignFirstClip()
        save()
    }

    func setReminders(_ enabled: Bool) async {
        if enabled {
            let granted = await NotificationService.requestAuthorization()
            profile.remindersEnabled = granted
            if granted {
                refreshAllReminders()
            }
        } else {
            profile.remindersEnabled = false
            NotificationService.cancelReminders()
        }
        save()
    }

    func refreshStreakReminder() {
        guard profile.remindersEnabled, !isGoalReached else { return }
        NotificationService.scheduleStreakAtRisk(streak: currentStreak)
    }

    /// Re-schedule daily, review, and streak-at-risk notifications from current local state.
    func refreshAllReminders() {
        // Clear trial reminders scheduled by older app versions; the paywall now carries the trial disclosure.
        NotificationService.cancelTrialReminder()
        guard profile.remindersEnabled else { return }
        let teaser = reminderClipTeaser()
        NotificationService.scheduleDailyReminder(clipTitle: teaser?.title, channel: teaser?.channel,
                                                  clipId: teaser?.clipId, goalReachedToday: isGoalReached)
        NotificationService.scheduleReviewReminder(dueCount: dueWordCount, clipTitle: teaser?.title, clipId: teaser?.clipId)
        if isGoalReached {
            NotificationService.cancelStreakAtRisk()
        } else {
            NotificationService.scheduleStreakAtRisk(streak: currentStreak, clipTitle: teaser?.title, clipId: teaser?.clipId)
        }
        refreshFirstReviewReminder()
    }

    /// A new dictionary card becomes reviewable after ten minutes, not mid-immersion.
    private func refreshFirstReviewReminder() {
        guard profile.remindersEnabled else {
            NotificationService.cancelFirstReviewReminder()
            return
        }
        let words = (try? context.fetch(FetchDescriptor<SavedWord>())) ?? []
        let now = Date()
        guard let first = words
            .filter({ $0.state == .new && $0.dueAt > now })
            .min(by: { $0.dueAt < $1.dueAt }) else {
            NotificationService.cancelFirstReviewReminder()
            return
        }
        NotificationService.scheduleFirstReviewReminder(dueAt: first.dueAt)
    }

    var dueWordCount: Int {
        let words = (try? context.fetch(FetchDescriptor<SavedWord>())) ?? []
        let now = Date()
        return words.filter { $0.isDueForReview(at: now) }.count
    }

    // MARK: Onboarding

    func setOnboardingStep(_ step: OnboardingStep) {
        profile.onboardingStep = step.rawValue
        save()
    }

    /// One persisted preference handoff, used by every onboarding question.
    func updateOnboardingPreferences(motivations: [String]? = nil, liked: [String]? = nil, disliked: [String]? = nil, level: ReadingLevel? = nil, jlpt: JLPTStep? = nil) {
        if let motivations {
            let selected = Set(motivations)
            profile.motivations = Motivation.allCases.filter { selected.contains($0.rawValue) }.map(\.rawValue)
        }
        if let liked {
            let selected = Set(liked)
            profile.tastesLiked = Taste.allCases.filter { selected.contains($0.rawValue) }.map(\.rawValue)
        }
        if let disliked {
            let selected = Set(disliked).subtracting(profile.tastesLiked)
            profile.tastesDisliked = Taste.allCases.filter { selected.contains($0.rawValue) }.map(\.rawValue)
        }
        if let jlpt {
            UserDefaults.standard.set(jlpt.rawValue, forKey: "jojo.jlptLevel")
            profile.readingLevel = jlpt.readingLevel
            if !profile.onboardingCompleted {
                let mode: LearningMode = jlpt.readingLevel == .beginner ? .beginner : jlpt.readingLevel == .intermediate ? .guided : .advanced
                setLearningMode(mode)
            }
        } else if let level {
            profile.readingLevel = level
            if !profile.onboardingCompleted {
                let mode: LearningMode = level == .beginner ? .beginner : level == .intermediate ? .guided : .advanced
                setLearningMode(mode)
            }
        }
        rankedCache = nil
        rankedCacheKey = ""
        tasteRevision += 1
        assignFirstClip()
        save()
    }

    func setFirstName(_ name: String) {
        profile.firstName = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24))
        save()
    }

    /// Their name when we have one, otherwise a warm stand-in so copy always reads naturally.
    var displayName: String {
        profile.firstName.isEmpty ? "friend" : profile.firstName
    }

    /// Remembers the word tapped in the onboarding demo so it can come back as their first card.
    func noteFirstTappedWord(_ token: Token) {
        guard profile.firstTappedWordKey.isEmpty else { return }
        profile.firstTappedWordKey = vocabularyCardKey(for: token)
        save()
    }

    func markFlashcardTried() {
        guard !profile.didTryFlashcard else { return }
        profile.didTryFlashcard = true
        save()
    }

    func savedWord(key: String) -> SavedWord? {
        fetchWord(key: key)
    }

    /// Release onboarding never invents watch history or saved words. Debug builds may.
    /// Nonisolated so it can be a default argument; it only reads the build configuration.
    nonisolated static var seedsDemoOnOnboarding: Bool { false }

    func completeOnboarding(seedDemo: Bool = AppModel.seedsDemoOnOnboarding) {
        restorePalette()
        assignFirstClip(preservingExisting: true)
        #if DEBUG
        if seedDemo { seedDemoDataIfNeeded() }
        #endif
        profile.onboardingCompleted = true
        profile.onboardingCompletedAt = Date()
        profile.lastWelcomedDay = Self.dayKey(Date())
        // Baselines exclude seeded watch history + seed vocab from the soft ask.
        profile.feedbackBaselineWatchSeconds = totalWatchSeconds
        profile.feedbackBaselineWordCount = savedWordCount
        save()
        if SupabaseAPI.shared.isConfigured { startUserDataSync() }
        track("onboarding_completed", props: ["first_clip": profile.firstClipId ?? "none"])
    }

    // MARK: Feedback prompt

    private var savedWordCount: Int {
        ((try? context.fetch(FetchDescriptor<SavedWord>())) ?? []).count
    }

    /// Once a day, after a previous study day, the due count and streak spring in.
    func claimWelcomeHome() -> (due: Int, streak: Int)? {
        let today = Self.dayKey(Date())
        guard profile.onboardingCompleted, profile.lastWelcomedDay != today else { return nil }
        profile.lastWelcomedDay = today
        let due = dueWordCount
        let streak = currentStreak
        save()
        guard due > 0 || streak > 0 else { return nil }
        return (due, streak)
    }

    /// Call when the main tabs appear. Returns true when the enjoy/feedback sheet should show.
    @discardableResult
    func noteMainAppOpenAndShouldAskFeedback() -> Bool {
        guard profile.onboardingCompleted else { return false }
        ensureFeedbackBaselinesIfNeeded()
        profile.mainAppOpenCount += 1
        save()
        return shouldPresentFeedbackPrompt
    }

    /// Legacy profiles (completed before baselines existed) get a fresh cool-down from now.
    private func ensureFeedbackBaselinesIfNeeded() {
        guard profile.onboardingCompleted, profile.onboardingCompletedAt == nil else { return }
        profile.onboardingCompletedAt = Date()
        profile.feedbackBaselineWatchSeconds = totalWatchSeconds
        profile.feedbackBaselineWordCount = savedWordCount
    }

    /// Learners who already saw the prompt keep their one-time dismissal.
    /// The main tabs handle presentation at a quiet moment.
    var shouldPresentFeedbackPrompt: Bool {
        guard profile.onboardingCompleted,
              !profile.hasSubmittedFeedback,
              profile.feedbackPromptState != "completed",
              !experiencePrompt.hasShown else { return false }
        return FeedbackPromptConfig.hasEnoughStudy(streakActivity.values)
    }

    /// App Review requests are learner-triggered and should only be offered once.
    var shouldOfferAppReview: Bool {
        !profile.hasRequestedAppReview
    }

    func markAppReviewRequested() {
        guard !profile.hasRequestedAppReview else { return }
        profile.hasRequestedAppReview = true
        save()
    }

    /// Prevents the automatic feedback ask after feedback was sent elsewhere in the app.
    func markFeedbackSubmitted() {
        profile.hasSubmittedFeedback = true
        profile.feedbackPromptState = "completed"
        profile.feedbackPromptDeferredUntil = nil
        experiencePrompt.markShown()
        save()
    }

    /// Records that the prompt appeared. It never returns, whatever the answer.
    func markExperiencePromptShown() {
        experiencePrompt.markShown()
        completeFeedbackPrompt()
        track("feedback_prompt_shown")
    }

    /// Moments where nothing is playing or recording (e.g. a review just finished).
    func noteCalmMoment() {
        calmMomentTick += 1
    }

    func deferFeedbackPrompt(days: Int) {
        profile.feedbackPromptState = "deferred"
        profile.feedbackPromptDeferredUntil = Calendar.current.date(byAdding: .day, value: days, to: Date())
        save()
    }

    func completeFeedbackPrompt() {
        profile.feedbackPromptState = "completed"
        profile.feedbackPromptDeferredUntil = nil
        save()
    }

    /// True when RevenueCat reports a trial cancel and we haven't surveyed this period yet.
    var shouldPresentCancellationSurvey: Bool {
        guard purchases.pendingCancellationSurvey else { return false }
        let exp = purchases.pendingCancellationSurveyExpiration?.timeIntervalSince1970 ?? 0
        if exp > 0, abs(profile.cancellationSurveyExpiration - exp) < 1 {
            return false
        }
        return true
    }

    func markCancellationSurveyHandled(expiration: Date? = nil) {
        if let period = expiration ?? purchases.pendingCancellationSurveyExpiration {
            profile.cancellationSurveyExpiration = period.timeIntervalSince1970
        }
        purchases.clearCancellationSurvey()
        save()
    }

    // MARK: Demo data

    /// Seeds 36 saved words (with real clip context) and a short watch history so no screen is empty.
    func seedDemoDataIfNeeded() {
        guard !profile.didSeedDemoData else { return }
        let entries = ContentLibrary.loadSeedVocab()
        let now = Date()
        for entry in entries {
            guard let clip = clip(id: entry.clipId),
                  let line = clip.lines[safe: entry.lineIndex],
                  let token = line.tokens.first(where: { $0.surface == entry.surface }) else { continue }
            let key = Self.wordKey(for: token)
            if let existing = fetchWord(key: key) {
                existing.occurrenceCount += entry.occurrenceCount
                continue
            }
            let explanation = lexicon.instantExplanation(for: token)
            let word = SavedWord(
                key: key,
                surface: token.dictionaryForm,
                readings: token.baseForm != nil ? [token.baseReading].compactMap { $0 } : token.allReadings,
                romaji: token.dictionaryRomaji,
                pos: token.pos,
                conjugationClass: token.conjugationClass,
                jlpt: token.jlpt,
                definitions: explanation?.definitions ?? token.definitions,
                jaDefinitions: explanation?.jaDefinitions ?? token.jaDefinitions
            )
            word.contextSentence = entry.contextSentence
            word.contextSurface = token.surface
            word.contextClipId = entry.clipId
            word.contextLineIndex = entry.lineIndex
            word.occurrenceCount = entry.occurrenceCount
            word.srsState = entry.srsState
            word.intervalStepIndex = entry.intervalStepIndex
            word.addedAt = now.addingTimeInterval(-Double(entry.addedDaysAgo) * 86_400 - Double(entries.count) * 60)
            word.dueAt = now.addingTimeInterval(entry.dueOffsetHours * 3600)
            context.insert(word)
        }
        let calendar = Calendar.current
        let demoMinutes: [Double] = [8, 12, 6, 14, 9, 11]
        for (offset, minutes) in demoMinutes.enumerated() {
            guard let date = calendar.date(byAdding: .day, value: -(offset + 1), to: now) else { continue }
            let key = Self.dayKey(date)
            if watchLog[key] == nil { watchLog[key] = minutes * 60 }
        }
        profile.didSeedDemoData = true
        persistWatchLog()
        reloadLookedUpKeys()
    }

    func resetDemoData() {
        ((try? context.fetch(FetchDescriptor<SavedWord>())) ?? []).forEach { context.delete($0) }
        ((try? context.fetch(FetchDescriptor<CustomDeck>())) ?? []).forEach { context.delete($0) }
        watchLog = [:]
        streakActivity = [:]
        profile.streakActivityData = nil
        profile.streakDetailsTrackingStartedAt = Date()
        profile.favoriteClipIds = []
        profile.likedClipIds = []
        profile.watchLaterClipIds = []
        profile.tasteTrace = []
        profile.lastGoalCelebratedDay = ""
        profile.didSeedDemoData = false
        save()
        seedDemoDataIfNeeded()
        track("demo_data_reset")
    }

    /// Apple 5.1.1-style deletion: wipe all on-device learning data and return to onboarding.
    /// Jojo has no cloud account; App Store subscriptions are canceled in Apple ID settings.
    func deleteAllUserData() {
        Haptics.warning()
        NotificationService.cancelAll()
        // Stop mirroring before the wipe so local deletions aren't replayed one by one;
        // the server copy is removed in one call (retried on next launch if offline).
        vocabSync.suspend()
        UserDefaults.standard.set(true, forKey: Self.pendingServerDeletionKey)
        // Usage analytics: forget the unsent queue and start a brand-new install id. The old id goes
        // to the server with the deletion request so its rows are removed too.
        UserDefaults.standard.set(InstallIdentity.id, forKey: Self.pendingAnalyticsDeletionKey)
        InstallIdentity.reset()
        Task { await AnalyticsUploader.shared.purge() }
        SessionTracker.shared.consentChanged()
        immersion.reset()
        Task { [weak self] in await self?.finishServerDeletion() }

        ((try? context.fetch(FetchDescriptor<SavedWord>())) ?? []).forEach { context.delete($0) }
        ((try? context.fetch(FetchDescriptor<CustomDeck>())) ?? []).forEach { context.delete($0) }
        ((try? context.fetch(FetchDescriptor<CachedExplanation>())) ?? []).forEach { context.delete($0) }
        ((try? context.fetch(FetchDescriptor<RemoteClip>())) ?? []).forEach { context.delete($0) }

        watchLog = [:]
        streakActivity = [:]
        lookedUpKeys = []
        wordStates = [:]
        vocabularyCardKeys = [:]
        encounterOnlyKeys = []
        for mark in vocabularyMarks.values {
            mark.reviewState = nil
            mark.hasEncountered = false
        }
        pendingFeedClipId = nil
        pendingVocabWordKey = nil
        pendingDeepLink = nil
        goalCelebrationCount = 0
        unsavedWatchSeconds = 0

        let defaults = UserDefaults.standard
        // Entitlement cache and the debug bypass are local leftovers. RevenueCat keeps its own anonymous ID.
        defaults.removeObject(forKey: "nagare.entitlement.cached")
        defaults.removeObject(forKey: "nagare.debug.bypass")
        defaults.removeObject(forKey: "nagare.local.anon.id")
        defaults.removeObject(forKey: "nagare.analytics.log")
        defaults.removeObject(forKey: "nagare.explain.calllog")
        defaults.removeObject(forKey: "jojo.streakDayStartMinutes")
        defaults.removeObject(forKey: "jojo.acquisitionPromptDismissed")
        defaults.removeObject(forKey: InsightsService.pendingAcquisitionKey)
        experiencePrompt.reset()
        GuidanceCenter.shared.resetAll()
        ResumePlaybackStore.clear()

        let fresh = UserProfile()
        context.delete(profile)
        context.insert(fresh)
        profile = fresh
        JojoPalette.activateOnboarding()
        save()
        rebuildClips()
        track("account_data_deleted")
    }
}
