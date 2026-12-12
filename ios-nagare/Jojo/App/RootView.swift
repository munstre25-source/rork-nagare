import SwiftUI
import SwiftData

/// Routes to onboarding/paywall until onboarding is complete AND the entitlement is active.
struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    @State private var showCancellationSurvey = false
    @State private var showFeedbackInbox = false

    private var canPresentCancellationSurvey: Bool {
        app.profile.onboardingCompleted && app.shouldPresentCancellationSurvey
            && scenePhase == .active && !app.isManagingSubscription
            && !app.hidesMainTabBar && !app.isReviewSessionActive && !showFeedbackInbox
    }

    var body: some View {
        ZStack {
            if !app.profile.onboardingCompleted {
                OnboardingFlowView()
                    .transition(.opacity)
            } else if !app.purchases.isSubscribed {
                // Returning user whose subscription lapsed: hard paywall, no tabs.
                ZStack {
                    JojoBrandBackground(scene: .templeDusk, showsHills: false)
                    PaywallView {}
                        .frame(maxWidth: 560)
                }
                .safeAreaInset(edge: .top, spacing: 0) {
                    Button("Messages with Jojo", systemImage: "bubble.left.and.bubble.right") {
                        showFeedbackInbox = true
                    }
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(minHeight: 44)
                }
                .environment(\.brandSurface, .night)
                .environment(\.colorScheme, .dark)
                .transition(.opacity)
            } else {
                MainTabView()
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.4), value: app.profile.onboardingCompleted)
        .animation(.easeInOut(duration: 0.4), value: app.purchases.isSubscribed)
        .task(id: canPresentCancellationSurvey) {
            guard canPresentCancellationSurvey else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, canPresentCancellationSurvey else { return }
            showCancellationSurvey = true
        }
        .sheet(isPresented: $showCancellationSurvey, onDismiss: {
            if app.shouldPresentCancellationSurvey { app.markCancellationSurveyHandled() }
        }) {
            CancellationSurveySheet(context: .cancelled) { showCancellationSurvey = false }
        }
        .sheet(isPresented: $showFeedbackInbox) {
            NavigationStack {
                FeedbackInboxView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showFeedbackInbox = false }
                        }
                    }
            }
        }
    }
}

nonisolated enum AppTab: Hashable, Sendable {
    case library, feed, vocab, explore, profile
}

/// Vocab, Feed, and Profile sit in the bottom bar. Explore opens from the top switch.
struct MainTabView: View {
    @Environment(AppModel.self) private var app
    @State private var tab: AppTab = .feed
    @State private var showFeedbackPrompt = false
    @State private var showAcquisitionSurvey = false
    @AppStorage("jojo.acquisitionPromptDismissed") private var acquisitionPromptDismissed = false
    @State private var showManualFeedback = false
    @Query private var savedWords: [SavedWord]
    @State private var showingExplore = false
    @State private var feedHomeRequest = 0
    @State private var welcome: (due: Int, streak: Int)?
    @State private var experiencePromptTask: Task<Void, Never>?
    @State private var floatingDockHeight: CGFloat = 64
    private let guide = GuidanceCenter.shared

    private var anySheetUp: Bool {
        showFeedbackPrompt || showAcquisitionSurvey || showManualFeedback
    }

    private var shouldOfferAcquisitionSurvey: Bool {
        app.profile.acquisitionSource.isEmpty && !acquisitionPromptDismissed &&
        (app.profile.finishedClipIds.count >= 2 || app.totalWatchSeconds >= 120)
    }

    /// The badge is a real Vocab notification: cards the learner can review now.
    /// It deliberately survives visiting Vocab and clears only as the cards are rescheduled.
    private var dueVocabNotificationCount: Int {
        _ = app.reviewAvailabilityRevision
        let now = Date()
        return savedWords.reduce(into: 0) { count, word in
            if word.isDueForReview(at: now) {
                count += 1
            }
        }
    }

    private var isImmersionFeed: Bool { tab == .feed && !showingExplore }

    private var dock: some View {
        JojoDock(selection: $tab, vocabBadge: dueVocabNotificationCount, onFeedTap: openDefaultFeed)
    }

    var body: some View {
        VStack(spacing: 0) {
            TabView(selection: $tab) {
                FeedTab(
                    showingExplore: $showingExplore,
                    feedActive: tab == .feed,
                    homeRequest: feedHomeRequest,
                    floatingDockHeight: isImmersionFeed ? floatingDockHeight : 0
                )
                .toolbar(.hidden, for: .tabBar)
                .background(SystemTabBarHider())
                .tabItem { Label("Feed", systemImage: "play.circle") }
                .tag(AppTab.feed)

                VocabView()
                    .toolbar(.hidden, for: .tabBar)
                    .background(SystemTabBarHider())
                    .tabItem { Label("Vocab", systemImage: "rectangle.stack") }
                    .tag(AppTab.vocab)

                ProfileView(onGiveFeedback: { showManualFeedback = true },
                            onAcquisitionSurvey: { showAcquisitionSurvey = true })
                    .toolbar(.hidden, for: .tabBar)
                    .background(SystemTabBarHider())
                    .tabItem { Label("Profile", systemImage: "person") }
                    .tag(AppTab.profile)
            }
            .tint(Color.designOrange)
            .toolbar(.hidden, for: .tabBar)
            .toolbarBackground(.hidden, for: .tabBar)
            if !isImmersionFeed && !app.hidesMainTabBar {
                Color.clear.frame(height: floatingDockHeight)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            if !app.hidesMainTabBar {
                dock.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    if height > 0 { floatingDockHeight = height }
                }
                .transition(.opacity)
            }
        }
        .background((tab == .feed ? Color.watchBackground : Color.canvas).ignoresSafeArea())
        .preferredColorScheme(app.profile.scheme.colorScheme)
        .onAppear { JojoPalette.activate(theme: app.profile.theme, scheme: app.profile.scheme) }
        .onChange(of: tab) { _, newTab in
            if newTab != .feed {
                showingExplore = false
                app.feedChromeHidden = false
            }
            if newTab == .vocab { guide.noteOpenedVocab() }
            if newTab == .profile { guide.noteOpenedProfile() }
            syncGuideVisibility()
            if newTab != .feed, app.pendingDeepLink == nil { scheduleExperiencePrompt() }
        }
        .onChange(of: showingExplore) { _, exploring in
            if exploring { app.feedChromeHidden = false }
            if exploring { guide.noteOpenedExplore() }
            syncGuideVisibility()
        }
        .onChange(of: anySheetUp) { _, _ in syncGuideVisibility() }
        .onChange(of: app.calmMomentTick) { _, _ in
            if tab != .feed, app.pendingDeepLink == nil { scheduleExperiencePrompt() }
        }
        .onChange(of: guide.feedRequestTick) { _, _ in
            showingExplore = false
            tab = .feed
        }
        .onChange(of: app.pendingFeedClipId) { _, id in
            if id != nil {
                showingExplore = false
                tab = .feed
            }
        }
        .onChange(of: app.pendingDeepLink) { _, link in
            switch link {
            case .review:
                tab = .vocab
            case .vocab:
                tab = .vocab
                app.clearDeepLink()
            case .feed:
                showingExplore = false
                tab = .feed
                app.clearDeepLink()
            case nil:
                break
            }
        }
        .overlay { CoachOverlay() }
        .overlay {
            ZStack {
                if let welcome {
                    WelcomeHomeBurst(due: welcome.due, streak: welcome.streak)
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
            }
            .allowsHitTesting(false)
        }
        .onAppear {
            if let home = app.claimWelcomeHome() {
                welcome = home
                Task {
                    try? await Task.sleep(for: .milliseconds(1700))
                    withAnimation(.easeOut(duration: 0.25)) { welcome = nil }
                }
            }
            if app.pendingDeepLink == .review { tab = .vocab }
            if app.pendingDeepLink == .vocab {
                tab = .vocab
                app.clearDeepLink()
            }
            if app.pendingDeepLink == .feed {
                showingExplore = false
                tab = .feed
                app.clearDeepLink()
            }
            // Counts opens only; the experience prompt shows at calm moments (see below).
            app.noteMainAppOpenAndShouldAskFeedback()
            syncGuideVisibility()
        }
        .sheet(isPresented: $showFeedbackPrompt) {
            FeedbackFlowSheet { showFeedbackPrompt = false }
        }
        .sheet(isPresented: $showAcquisitionSurvey, onDismiss: {
            if app.profile.acquisitionSource.isEmpty { acquisitionPromptDismissed = true }
        }) {
            AcquisitionSurveySheet { showAcquisitionSurvey = false }
        }
        .sheet(isPresented: $showManualFeedback) {
            FeedbackBoardView()
        }
    }

    private func openDefaultFeed() {
        experiencePromptTask?.cancel()
        showingExplore = false
        tab = .feed
        app.pendingFeedClipId = nil
        app.clearDeepLink()
        app.feedChromeHidden = false
        app.hidesMainTabBar = false
        // A real home action must also fire when the Feed tab is already selected.
        feedHomeRequest &+= 1
    }

    private func syncGuideVisibility() {
        switch tab {
        case .feed: guide.currentSurface = showingExplore ? .explore : .feed
        case .vocab: guide.currentSurface = .vocab
        case .profile: guide.currentSurface = .profile
        case .library, .explore: guide.currentSurface = .feed
        }
        guide.blockedByPresentation = anySheetUp
    }

    /// Ask the acquisition question after real clip use, at a quiet moment off the feed.
    /// The experience feedback prompt follows on a later visit if it is also due.
    private func scheduleExperiencePrompt() {
        experiencePromptTask?.cancel()
        guard shouldOfferAcquisitionSurvey || app.shouldPresentFeedbackPrompt,
              !app.isReviewSessionActive,
              !app.recentlyEndedReview else { return }
        let requestedTab = tab
        experiencePromptTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(FeedbackPromptConfig.calmDelaySeconds))
            guard !Task.isCancelled,
                  tab == requestedTab, tab != .feed,
                  (shouldOfferAcquisitionSurvey || app.shouldPresentFeedbackPrompt),
                  !app.isReviewSessionActive,
                  !app.recentlyEndedReview,
                  app.pendingDeepLink == nil,
                  guide.tourStep == nil,
                  guide.activeTip == nil,
                  !anySheetUp,
                  !app.isManagingSubscription,
                  !app.shouldPresentCancellationSurvey,
                  !app.hidesMainTabBar,
                  !SpeechPractice.isListening else { return }
            if shouldOfferAcquisitionSurvey {
                showAcquisitionSurvey = true
            } else {
                showFeedbackPrompt = true
            }
        }
    }
}

/// The system tab bar stays in the hierarchy even when SwiftUI asks it to hide, which
/// paints a second set of labels under the custom capsule. This forces it off.
private struct SystemTabBarHider: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.hide() }

    final class Controller: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            hide()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            hide()
        }

        func hide() {
            tabBarController?.tabBar.isHidden = true
        }
    }
}

/// For You and Explore share the Feed tab. The floating capsule is the only bottom chrome.
private struct FeedTab: View {
    @Binding var showingExplore: Bool
    var feedActive: Bool
    var homeRequest: Int
    var floatingDockHeight: CGFloat
    @State private var progressRowCollapsed = false
    @AppStorage(PlayerPrefs.focusModeKey) private var focusMode = false

    var body: some View {
        ZStack(alignment: .top) {
            FeedView(
                progressRowCollapsed: $progressRowCollapsed,
                isActiveTab: feedActive && !showingExplore,
                isFeedTabSelected: feedActive,
                onOpenExplore: { showingExplore = true },
                homeRequest: homeRequest,
                floatingDockHeight: floatingDockHeight
            )
            .opacity(showingExplore ? 0 : 1)
            .allowsHitTesting(!showingExplore)
            .accessibilityHidden(showingExplore)

            if showingExplore {
                ExploreHomeView(
                    onOpenFeed: { showingExplore = false },
                    progressHeaderHeight: focusMode || progressRowCollapsed ? 0 : FeedView.progressRowHeight
                )
            }
        }
    }
}

/// Three root destinations in a compact, safe-area-anchored dock.
struct JojoDock: View {
    @Binding var selection: AppTab
    var vocabBadge: Int = 0
    var onFeedTap: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var iconSelection
    @ScaledMetric(relativeTo: .caption) private var labelSize: CGFloat = 12
    @ScaledMetric(relativeTo: .caption) private var labelHeight: CGFloat = 15
    @ScaledMetric(relativeTo: .caption) private var minimumDockWidth: CGFloat = 210
    @ScaledMetric(relativeTo: .caption2) private var badgeTextSize: CGFloat = 10
    @ScaledMetric(relativeTo: .caption2) private var badgeHeight: CGFloat = 17

    private var dark: Bool { colorScheme == .dark }
    private var dockFill: Color { Color(hex: dark ? "#1D1D1D" : "#FFFFFF") }
    private var dockBorder: Color { Color(hex: dark ? "#3C3C3C" : "#E5E5E5") }
    private var selectedFill: Color { Color(hex: dark ? "#362A1F" : "#FFF0D8") }
    private var selectedInk: Color { Color(hex: dark ? "#FFFFFF" : "#181818") }
    private var unselectedInk: Color { Color(hex: dark ? "#A8A7AA" : "#666666") }
    private var dockHeight: CGFloat { 29 + labelHeight + 6 + 14 }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let maximum = max(260, minimumDockWidth)
            let target = min(maximum, max(minimumDockWidth, width * (224.0 / 390.0)))
            let dockWidth = min(max(0, width - 16), target)

            HStack(spacing: 0) {
                dockItem(.vocab, title: "Vocab", symbol: "rectangle.stack", hint: "Your saved words and flashcards")
                dockItem(.feed, title: "Feed", symbol: nil, hint: "Return to your For You feed")
                dockItem(.profile, title: "Profile", symbol: "person", hint: "Progress and settings")
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 7)
            .frame(width: dockWidth, height: dockHeight)
            .background(dockFill, in: RoundedRectangle(cornerRadius: 23))
            .overlay {
                RoundedRectangle(cornerRadius: 23)
                    .strokeBorder(dockBorder, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selection)
            .frame(maxWidth: .infinity)
        }
        .frame(height: dockHeight)
        .padding(.bottom, 6)
        .accessibilityElement(children: .contain)
    }

    private var badge: some View {
        Text(vocabBadge > 99 ? "99+" : String(vocabBadge))
            .font(.system(size: min(13, badgeTextSize), weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(Color(hex: "#181818"))
            .padding(.horizontal, 3)
            .frame(minWidth: 19, minHeight: min(20, badgeHeight))
            .background(Color(hex: "#F89123"), in: Capsule())
            .fixedSize()
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    private func dockItem(_ tab: AppTab, title: String, symbol: String?, hint: String) -> some View {
        let selected = selection == tab
        let ink = selected ? selectedInk : unselectedInk

        return Button {
            guard selection != tab || tab == .feed else { return }
            Haptics.selection()
            selection = tab
            if tab == .feed { onFeedTap?() }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    if selected {
                        Capsule()
                            .fill(selectedFill)
                            .matchedGeometryEffect(id: "selectedDockIcon", in: iconSelection, properties: .position)
                    }
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 21, weight: .medium))
                            .foregroundStyle(ink)
                    } else {
                        JojoBrandIcon(size: 31)
                            .opacity(selected ? 1 : 0.85)
                            .accessibilityHidden(true)
                    }
                }
                .frame(width: 36, height: 29)
                .overlay(alignment: .topTrailing) {
                    if tab == .vocab && vocabBadge > 0 {
                        badge.offset(x: vocabBadge > 99 ? 16 : 8, y: -3)
                    }
                }

                Text(title)
                    .font(.system(size: labelSize, weight: selected ? .medium : .regular))
                    .foregroundStyle(ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(height: labelHeight)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(hint)
        .accessibilityValue(tab == .vocab && vocabBadge > 0
            ? (vocabBadge == 1 ? "1 card due for review" : "\(vocabBadge) cards due for review")
            : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .coachTarget(.vocabDock, active: tab == .vocab)
        .coachTarget(.profileDock, active: tab == .profile)
    }
}
