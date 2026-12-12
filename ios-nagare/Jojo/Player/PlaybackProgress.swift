import Foundation

struct PlaybackProgress {
    private static let stallTimeout: TimeInterval = 15
    private(set) var lastProgressAt: Date
    private var previousSample: Double?
    private var referenceTime: Double?

    init(at now: Date = .now) {
        lastProgressAt = now
    }

    mutating func restartTimeout(at now: Date = .now) {
        lastProgressAt = now
        referenceTime = nil
    }

    mutating func reset(at now: Date = .now) {
        previousSample = nil
        restartTimeout(at: now)
    }

    func isDiscontinuity(_ time: Double) -> Bool {
        guard let previousSample else { return false }
        return time < previousSample - 0.2 || time - previousSample >= 2
    }

    mutating func record(_ time: Double, playbackRequested: Bool, at now: Date = .now) -> Bool {
        let jumped = isDiscontinuity(time)
        previousSample = time
        guard playbackRequested, !jumped, let referenceTime else {
            self.referenceTime = time
            return false
        }

        // Keep the reference until small advances add up, even at 30 Hz or a slow playback rate.
        guard time - referenceTime > 0.05 else { return false }
        self.referenceTime = time
        lastProgressAt = now
        return true
    }

    func hasStalled(at now: Date = .now) -> Bool {
        now.timeIntervalSince(lastProgressAt) > Self.stallTimeout
    }
}
