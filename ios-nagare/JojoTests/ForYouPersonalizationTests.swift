import Testing
@testable import Jojo

struct ForYouPersonalizationTests {
    @Test func longerRealPlaybackProducesStrongerSignals() {
        #expect(ForYouWatchSignal.progress(watched: 0, duration: 30) == nil)
        #expect(ForYouWatchSignal.progress(watched: 8, duration: 30) == nil)
        #expect(ForYouWatchSignal.progress(watched: 9, duration: 30) == .sampled)
        #expect(ForYouWatchSignal.progress(watched: 20, duration: 30) == .engaged)
        #expect(ForYouWatchSignal.progress(watched: 40, duration: 300) == .engaged)
        #expect(ForYouWatchSignal.completed.weight > ForYouWatchSignal.engaged.weight)
        #expect(ForYouWatchSignal.progress(watched: .infinity, duration: 30) == nil)
    }

    @Test func failedPlaybackAndLongerWatchesDoNotCountAsSkips() {
        #expect(ForYouWatchSignal.isQuickSkip(watched: 1, duration: 30, playedSuccessfully: true))
        #expect(!ForYouWatchSignal.isQuickSkip(watched: 0, duration: 30, playedSuccessfully: true))
        #expect(!ForYouWatchSignal.isQuickSkip(watched: 1, duration: 30, playedSuccessfully: false))
        #expect(!ForYouWatchSignal.isQuickSkip(watched: 6, duration: 30, playedSuccessfully: true))
    }

    private struct Candidate {
        let category: String
        let creator: String
        var discoverable = false
    }

    @Test func mixesInFreshTopicsWithoutReplacingTheLeadingRecommendation() {
        let cooking = Candidate(category: "cooking", creator: "a")
        let travel = Candidate(category: "travel", creator: "b", discoverable: true)
        let drama = Candidate(category: "drama", creator: "c")
        let remaining = [drama, travel]
        func next(after history: [Candidate], remaining: [Candidate]) -> Int {
            ForYouPersonalization.nextIndex(
                in: remaining, after: history,
                category: \.category, creator: \.creator, discovery: \.discoverable
            )
        }
        #expect(next(after: [], remaining: remaining) == 0)
        #expect(next(after: [cooking, drama, cooking, drama], remaining: remaining) == 1)
        #expect(next(after: [cooking, cooking], remaining: [cooking, drama]) == 1)
        #expect(next(after: [cooking, cooking], remaining: [cooking]) == 0)
    }
}
