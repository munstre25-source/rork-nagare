import Foundation
import Observation
import WebKit

/// The cookie jar every YouTube embed shares, and the network-level health of YouTube playback.
///
/// 2026-10-30 incident: the same build played ~35 clips flawlessly, then every embed began
/// failing with error 150 ("Sign in to confirm you're not a bot") for every video. A fresh
/// in-memory visitor session did NOT clear it: YouTube was limiting the *network* (the cloud
/// simulator's datacenter IP). What made it worse was us: each failing clip fired 4-5 embed
/// loads (ladder + self-heal), and the feed auto-skipped to the next clip after 1.8s — a
/// machine-gun of embeds that looks exactly like the bot YouTube is guarding against.
///
/// So now: one storm signal (2+ distinct videos refused with no playback in between) puts
/// playback into `isLimited` mode — no ladder, no auto-skip, no session churn — and a single
/// slow probe on the clip on screen detects recovery. The first frame that plays clears it.
@Observable
@MainActor
final class YouTubeSession {
    static let shared = YouTubeSession()

    /// Multiple distinct videos were recently refused without an intervening success.
    private(set) var isLimited = false

    @ObservationIgnored let store: WKWebsiteDataStore = .nonPersistent()
    @ObservationIgnored private var recentRefusals: [String: Date] = [:]

    /// How often the on-screen clip re-probes YouTube while limited.
    static let probeInterval: Duration = .seconds(30)

    func noteSuccess() {
        recentRefusals.removeAll()
        if isLimited {
            isLimited = false
            print("[YouTube] playback restored")
        }
    }

    /// Several near-consecutive refusals are enough to throttle loading. A
    /// refusal much earlier in a watch session does not count toward the same outage.
    func noteRefusal(videoId: String) {
        let now = Date.now
        recentRefusals = recentRefusals.filter { now.timeIntervalSince($0.value) < 90 }
        recentRefusals[videoId] = now
        if recentRefusals.count >= 2, !isLimited {
            isLimited = true
            print("[YouTube] network limited: every embed refused — pausing retries")
        }
    }
}
