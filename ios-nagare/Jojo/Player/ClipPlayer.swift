import Foundation

/// Playback engine for a clip. Implementations: `LocalClipPlayer` (bundled MP4),
/// `YouTubeClipPlayer` (WKWebView IFrame API), and `SimulatedClipPlayer` (poster + TTS).
@MainActor
protocol ClipPlayer: AnyObject {
    var clip: Clip { get }
    var currentTime: Double { get }
    var duration: Double { get }
    var isPlaying: Bool { get }
    var isMediaPlaying: Bool { get }
    var seekRevision: Int { get }
    /// The learner's intended state. This can differ from `isPlaying` while media buffers.
    var playbackRequested: Bool { get }
    var rate: Double { get }
    var isMuted: Bool { get }
    var loopRange: ClosedRange<Double>? { get }
    var onFinished: (() -> Void)? { get set }
    /// Called roughly once per second of real playback, with elapsed seconds.
    var onWatchTick: ((Double) -> Void)? { get set }
    /// Line under the playhead. Changes only when the line changes.
    var spokenLine: Int { get }
    /// Token under the playhead. Changes only when the spoken word changes.
    var spokenToken: Int? { get }

    func play()
    func pause()
    func seek(to time: Double)
    func setRate(_ rate: Double)
    func setMuted(_ muted: Bool)
    func setLoop(_ range: ClosedRange<Double>?)
    func teardown()
}

extension ClipPlayer {
    var playbackRequested: Bool { isPlaying }
    var isMediaPlaying: Bool { isPlaying }
    var seekRevision: Int { 0 }

    func togglePlay() {
        if playbackRequested {
            pause()
        } else {
            if currentTime >= duration - 0.05 { seek(to: 0) }
            play()
        }
    }

    var currentLineIndex: Int { spokenLine }

    /// Index of the token currently being spoken in the current line.
    var currentTokenIndex: Int? { spokenToken }

    func sentenceRange(at index: Int) -> ClosedRange<Double>? {
        guard let line = clip.lines[safe: index], line.start.isFinite, line.end.isFinite,
              duration.isFinite else { return nil }
        let start = max(0, line.start)
        let end = min(duration, line.end)
        return end > start ? start...end : nil
    }

    /// Cycles 1x → 0.75x → 0.5x → 1x.
    func cycleRate() {
        switch rate {
        case 1: setRate(0.75)
        case 0.75: setRate(0.5)
        default: setRate(1)
        }
    }

    /// Toggles looping the current line.
    func toggleLoopCurrentLine() {
        if loopRange != nil {
            setLoop(nil)
        } else if let line = clip.lines[safe: currentLineIndex] {
            setLoop(max(0, line.start - 0.3)...min(duration, line.end + 0.5))
        }
    }
}

/// Publishes playhead state without notifying SwiftUI on every audio frame.
/// Not main-actor isolated: the video clock calls it from AVPlayer's time callback.
enum PlaybackUI {
    /// Updates the karaoke markers when they change, and the clock about four times a second.
    static func note(
        time: Double,
        duration: Double,
        clip: Clip,
        uiTime: inout Double,
        line: inout Int,
        token: inout Int?
    ) -> Double {
        let clock = min(max(0, time), duration)
        let nextLine = clip.lineIndex(at: clock)
        let nextToken = tokenIndex(clip: clip, line: nextLine, time: clock)
        let cueChanged = nextLine != line || nextToken != token
        if nextLine != line { line = nextLine }
        if nextToken != token { token = nextToken }
        let wasInSentence = clip.lines[safe: nextLine].map { uiTime >= $0.start && uiTime < $0.end }
        let isInSentence = clip.lines[safe: nextLine].map { clock >= $0.start && clock < $0.end }
        if uiTime != clock && (cueChanged || wasInSentence != isInSentence || abs(clock - uiTime) >= 0.25) {
            uiTime = clock
        }
        return clock
    }

    static func jump(
        to time: Double,
        duration: Double,
        clip: Clip,
        uiTime: inout Double,
        line: inout Int,
        token: inout Int?
    ) {
        let clock = min(max(0, time), duration)
        uiTime = clock
        line = clip.lineIndex(at: clock)
        token = tokenIndex(clip: clip, line: line, time: clock)
    }

    /// Word cues require aligned timestamps and use half-open intervals.
    static func tokenIndex(clip: Clip, line: Int, time: Double) -> Int? {
        guard let row = clip.lines[safe: line],
              row.hasWordTiming, time >= row.start, time < row.end else { return nil }
        return row.tokens.lastIndex {
            $0.start <= time && time < $0.end && !$0.isPunctuation && !$0.surface.isEmpty
        }
    }
}

/// Builds the right player for a clip. Bundled MP4s are preferred in every build so
/// curated offline clips remain playable without a remote embed or network connection.
@MainActor
enum ClipPlayerFactory {
    static func make(for clip: Clip) -> any ClipPlayer {
        if clip.hasLocalVideo { return LocalClipPlayer(clip: clip) }
        if clip.hasRealVideo { return YouTubeClipPlayer(clip: clip) }
        return SimulatedClipPlayer(clip: clip)
    }
}

extension Array {
    nonisolated subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
