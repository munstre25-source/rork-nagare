import Foundation
import Testing
@testable import Jojo

@MainActor
struct PlaybackProgressTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    @Test(arguments: [0.033, 0.040], [0.5, 1.0])
    func steadyPlaybackStaysHealthy(sampleInterval: Double, rate: Double) {
        var progress = PlaybackProgress(at: start)
        var now = start
        for sample in 0...750 {
            let elapsed = Double(sample) * sampleInterval
            now = start.addingTimeInterval(elapsed)
            _ = progress.record(30 + elapsed * rate, playbackRequested: true, at: now)
        }

        #expect(now.timeIntervalSince(progress.lastProgressAt) < 0.2)
        #expect(!progress.hasStalled(at: now))
    }

    @Test(arguments: [0.0, 0.015])
    func frozenClockStillStalls(jitter: Double) {
        var progress = PlaybackProgress(at: start)
        _ = progress.record(30, playbackRequested: true, at: start)
        let lastAdvance = start.addingTimeInterval(0.1)
        let advanced = progress.record(30.1, playbackRequested: true, at: lastAdvance)
        #expect(advanced)

        for sample in 1...500 {
            let time = 30.1 + (sample.isMultiple(of: 2) ? jitter : -jitter)
            let now = lastAdvance.addingTimeInterval(Double(sample) * 0.033)
            _ = progress.record(time, playbackRequested: true, at: now)
        }

        #expect(progress.lastProgressAt == lastAdvance)
        #expect(!progress.hasStalled(at: lastAdvance.addingTimeInterval(15)))
        #expect(progress.hasStalled(at: lastAdvance.addingTimeInterval(15.033)))
    }

    @Test func seekAndPauseDoNotCountAsPlaybackProgress() {
        var progress = PlaybackProgress(at: start)
        _ = progress.record(30, playbackRequested: true, at: start)
        #expect(progress.isDiscontinuity(45))
        let forwardSeek = progress.record(45, playbackRequested: true, at: start.addingTimeInterval(1))
        #expect(!forwardSeek)
        #expect(progress.isDiscontinuity(30))
        let backwardSeek = progress.record(30, playbackRequested: true, at: start.addingTimeInterval(2))
        #expect(!backwardSeek)
        let pausedSample = progress.record(30.25, playbackRequested: false, at: start.addingTimeInterval(3))
        #expect(!pausedSample)
        #expect(progress.lastProgressAt == start)

        let resumedAt = start.addingTimeInterval(20)
        progress.reset(at: resumedAt)
        let firstSample = progress.record(90, playbackRequested: true, at: resumedAt)
        let secondSample = progress.record(90.033, playbackRequested: true, at: resumedAt.addingTimeInterval(0.033))
        let thirdSample = progress.record(90.066, playbackRequested: true, at: resumedAt.addingTimeInterval(0.066))
        #expect(!firstSample)
        #expect(!secondSample)
        #expect(thirdSample)
        #expect(!progress.hasStalled(at: resumedAt.addingTimeInterval(15)))
    }
}
