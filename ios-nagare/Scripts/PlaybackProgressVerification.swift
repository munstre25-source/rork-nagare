import Foundation

private func verify(_ condition: @autoclosure () -> Bool, _ message: String) {
    guard condition() else {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

let start = Date(timeIntervalSinceReferenceDate: 0)

for interval in [0.033, 0.040] {
    for rate in [0.5, 1.0] {
        var progress = PlaybackProgress(at: start)
        for sample in 0...750 {
            let elapsed = Double(sample) * interval
            _ = progress.record(30 + elapsed * rate, playbackRequested: true,
                               at: start.addingTimeInterval(elapsed))
        }
        verify(!progress.hasStalled(at: start.addingTimeInterval(30)),
               "continuous playback at \(rate)x / \(interval)s sample interval must stay healthy")
    }
}
print("PASS: steady playback does not produce a false stall")

var frozen = PlaybackProgress(at: start)
_ = frozen.record(30, playbackRequested: true, at: start)
let lastAdvance = start.addingTimeInterval(0.1)
verify(frozen.record(30.1, playbackRequested: true, at: lastAdvance),
       "initial forward movement should establish playback progress")
for sample in 1...500 {
    let time = 30.1 + (sample.isMultiple(of: 2) ? 0.015 : -0.015)
    _ = frozen.record(time, playbackRequested: true,
                      at: lastAdvance.addingTimeInterval(Double(sample) * 0.033))
}
verify(frozen.lastProgressAt == lastAdvance, "clock jitter must not refresh the stall timer")
verify(!frozen.hasStalled(at: lastAdvance.addingTimeInterval(15)), "stall threshold is strictly over 15 seconds")
verify(frozen.hasStalled(at: lastAdvance.addingTimeInterval(15.033)), "a real frozen clock must cross the stall threshold")
print("PASS: a frozen playback clock is detected after 15 seconds")

var interrupted = PlaybackProgress(at: start)
_ = interrupted.record(30, playbackRequested: true, at: start)
verify(interrupted.isDiscontinuity(45), "forward seek must be identified as a discontinuity")
verify(!interrupted.record(45, playbackRequested: true, at: start.addingTimeInterval(1)),
       "forward seek must not count as playback")
verify(interrupted.isDiscontinuity(30), "backward seek must be identified as a discontinuity")
verify(!interrupted.record(30, playbackRequested: true, at: start.addingTimeInterval(2)),
       "backward seek must not count as playback")
verify(!interrupted.record(30.25, playbackRequested: false, at: start.addingTimeInterval(3)),
       "paused time samples must not count as playback")
verify(interrupted.lastProgressAt == start, "seek and pause must preserve the last genuine progress time")

let resumedAt = start.addingTimeInterval(20)
interrupted.reset(at: resumedAt)
verify(!interrupted.record(90, playbackRequested: true, at: resumedAt), "first resumed sample is a new baseline")
verify(!interrupted.record(90.033, playbackRequested: true, at: resumedAt.addingTimeInterval(0.033)),
       "sub-threshold movement must accumulate")
verify(interrupted.record(90.066, playbackRequested: true, at: resumedAt.addingTimeInterval(0.066)),
       "small continuous advances must confirm resumed playback")
verify(!interrupted.hasStalled(at: resumedAt.addingTimeInterval(15)), "resuming resets the stall window")
print("PASS: seek, pause and resume do not create false stalls")
