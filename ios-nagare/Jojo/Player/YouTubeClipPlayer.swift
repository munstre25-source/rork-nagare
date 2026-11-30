import Foundation
import Observation
import WebKit

/// Plays real YouTube clips with the official IFrame Player API inside a WKWebView.
/// Supports seek, playback rate, loop-segment and current-time polling. Video is never re-hosted.
@Observable
@MainActor
final class YouTubeClipPlayer: NSObject, ClipPlayer, WKScriptMessageHandler {
    let clip: Clip
    private(set) var currentTime: Double = 0
    private(set) var isPlaying = false
    private(set) var seekRevision = 0
    private(set) var rate: Double = 1
    private(set) var isMuted = false
    private(set) var loopRange: ClosedRange<Double>?
    private(set) var isReady = false
    /// True only once YouTube has actually rendered moving frames (state 1 or advancing time).
    /// Until then the web view stays invisible, so YouTube's own pages — the bot check,
    /// "Sign in", error slates — are never shown inside Jojo.
    private(set) var hasRenderedVideo = false
    private(set) var needsUserPlayback = false
    /// True after the IFrame API reports an embed/playability error.
    private(set) var embedFailed = false
    /// The last IFrame player error code (2, 5, 100, 101, 150…), for on-screen diagnostics.
    private(set) var embedErrorCode: Int?
    /// Actual media aspect, independent of incomplete/legacy catalog orientation tags.
    private(set) var videoAspectRatio: Double?
    private(set) var spokenLine: Int = 0
    private(set) var spokenToken: Int?
    @ObservationIgnored var onFinished: (() -> Void)?
    @ObservationIgnored var onWatchTick: ((Double) -> Void)?

    @ObservationIgnored private var poller: Task<Void, Never>?
    /// Learner intent is observable so every play/pause control updates immediately,
    /// even while the YouTube embed is still buffering or acknowledging the command.
    private var wantsPlay = false
    @ObservationIgnored private var pauseAcknowledgementUntil = Date.distantPast
    @ObservationIgnored private var pendingSeek: (time: Double, until: Date)?
    @ObservationIgnored private var watchAccumulator: Double = 0
    @ObservationIgnored private var didFinish = false
    @ObservationIgnored private var clock: Double = 0
    @ObservationIgnored private var apiLoaded = false
    @ObservationIgnored private var loadWatchdog: Task<Void, Never>?
    @ObservationIgnored private var lastReportedTime: Double = -1
    @ObservationIgnored private var lastProgressAt = Date()
    @ObservationIgnored private var currentWebView: WKWebView?
    var webView: WKWebView {
        if let currentWebView { return currentWebView }
        let view = makeWebView()
        currentWebView = view
        loadEmbed(in: view)
        return view
    }
    @ObservationIgnored private var autoRetryTask: Task<Void, Never>?
    @ObservationIgnored private var autoRetries = 0
    @ObservationIgnored private var ladderTask: Task<Void, Never>?
    private static let pollMilliseconds = 33
    /// How long a video may take to become ready once YouTube's API script has loaded.
    private static let readyTimeout: Duration = .seconds(15)
    /// Retries get a shorter leash so a failing device shows the failure card quickly
    /// instead of a long silent wait between strategies.
    private static let retryReadyTimeout: Duration = .seconds(8)
    /// How long playback may sit at the same time after play was requested.
    private static let stallTimeout: TimeInterval = 15

    /// Integration retries retain the bundle-ID identity. The final strategy sends the
    /// Referer explicitly on a direct navigation to the documented embed URL.
    private enum EmbedLoad: Equatable {
        case iframeAPI(host: String, baseURL: String)
        case directEmbed
    }

    private static var embedLadder: [EmbedLoad] {
        [
            .iframeAPI(host: "https://www.youtube.com", baseURL: appReferrer),
            .iframeAPI(host: "https://www.youtube-nocookie.com", baseURL: appReferrer),
            .directEmbed,
        ]
    }

    @ObservationIgnored private var loadAttempt = 0
    @ObservationIgnored private var loadMode: EmbedLoad = .iframeAPI(host: "https://www.youtube.com", baseURL: "")
    @ObservationIgnored private var didInstallDirectBridge = false

    var duration: Double { clip.durationSec }
    private var sourceStart: Double { clip.sourceStartSec ?? 0 }
    var playbackRequested: Bool { wantsPlay }

    init(clip: Clip) {
        self.clip = clip
        super.init()
    }

    private static let mediaSizeScript = """
    (() => {
      function report(event) {
        const videos = event && event.target instanceof HTMLVideoElement
          ? [event.target] : document.querySelectorAll('video');
        for (const video of videos) {
          if (video.videoWidth > 0 && video.videoHeight > 0) {
            window.webkit.messageHandlers.yt.postMessage({e: 'aspect', v: video.videoWidth / video.videoHeight});
          }
        }
      }
      for (const event of ['loadedmetadata', 'resize', 'playing']) {
        document.addEventListener(event, report, true);
      }
      report();
    })();
    """

    private func makeWebView() -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = false
        if #available(iOS 15.4, *) {
            config.preferences.isElementFullscreenEnabled = false
        }
        config.userContentController.add(WeakMessageHandler(self), name: "yt")
        // Run in each embed frame so the video can report its own intrinsic size.
        // This observes metadata only; it does not resize or replace YouTube's player.
        config.userContentController.addUserScript(WKUserScript(source: Self.mediaSizeScript,
                                                               injectionTime: .atDocumentEnd,
                                                               forMainFrameOnly: false))
        // In-memory cookie jar shared by all embeds; see YouTubeSession for why.
        config.websiteDataStore = YouTubeSession.shared.store
        didInstallDirectBridge = false
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        view.scrollView.contentInsetAdjustmentBehavior = .never
        // Mute-first autoplay is required on iOS WKWebView; we unmute after play starts if desired.
        return view
    }

    /// Restarts loading from the first embed strategy using the shared browser session.
    private func reloadFromStart() {
        loadWatchdog?.cancel()
        loadAttempt = 0
        embedFailed = false
        embedErrorCode = nil
        isReady = false
        hasRenderedVideo = false
        needsUserPlayback = false
        didFinish = false
        lastProgressAt = Date()
        if let currentWebView { loadEmbed(in: currentWebView) }
        else { _ = webView }
    }

    /// YouTube's Required Minimum Functionality for iOS WebViews: load the player page with
    /// `loadHTMLString(_:baseURL:)` where baseURL is `https://<bundle id>` (lowercased). That
    /// becomes the HTTP Referer YouTube uses to identify the app (avoids errors 152/153).
    /// (A page served from a Supabase edge function does not work: Supabase rewrites HTML
    /// responses to text/plain with a sandbox CSP.)
    private static var appReferrer: String {
        "https://\((Bundle.main.bundleIdentifier ?? "com.socialreporthq.jojo").lowercased())"
    }

    private func loadEmbed(in view: WKWebView) {
        let videoId = clip.videoId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        guard !videoId.isEmpty else {
            embedFailed = true
            return
        }
        apiLoaded = false
        isReady = false
        hasRenderedVideo = false
        needsUserPlayback = false
        embedErrorCode = nil
        let attempt = Self.embedLadder[min(loadAttempt, Self.embedLadder.count - 1)]
        loadMode = attempt
        switch attempt {
        case .iframeAPI(let host, let baseURL):
            guard let base = URL(string: baseURL) else {
                embedFailed = true
                return
            }
            view.loadHTMLString(Self.playerHTML(videoId: videoId, host: host, origin: Self.appReferrer), baseURL: base)
        case .directEmbed:
            installDirectBridge(in: view)
            // No `origin` param here: the embed page is the top-level document, so a foreign
            // origin would make its postMessage handshake drop every event.
            var components = URLComponents(string: "https://www.youtube.com/embed/\(videoId)")!
            components.queryItems = [
                URLQueryItem(name: "enablejsapi", value: "1"),
                URLQueryItem(name: "playsinline", value: "1"),
                URLQueryItem(name: "autoplay", value: "0"),
                URLQueryItem(name: "mute", value: "1"),
                URLQueryItem(name: "controls", value: "1"),
                URLQueryItem(name: "rel", value: "0"),
                URLQueryItem(name: "modestbranding", value: "1"),
                URLQueryItem(name: "iv_load_policy", value: "3"),
                URLQueryItem(name: "cc_load_policy", value: "0"),
                URLQueryItem(name: "widget_referrer", value: Self.appReferrer),
            ]
            var request = URLRequest(url: components.url!)
            request.setValue(Self.appReferrer, forHTTPHeaderField: "Referer")
            view.load(request)
            // The embed page is YouTube's own player; if it loads at all, the network is fine.
            apiLoaded = true
        }
        startLoadWatchdog()
    }

    /// JS bridge for `.directEmbed`: a user script inside the embed page relays player events to
    /// us and exposes commands through `window.__nagareCmd` (the postMessage player protocol).
    private func installDirectBridge(in view: WKWebView) {
        guard !didInstallDirectBridge else { return }
        didInstallDirectBridge = true
        let source = """
        (function(){
          if (location.pathname.indexOf('/embed/') !== 0) return;
          if (window.__nagare) return; window.__nagare = true;
          function send(m){ try { window.webkit.messageHandlers.yt.postMessage(m); } catch(e) {} }
          function cmd(func, args){
            var msg = {event:'command', func:func, args:args||[]};
            try { window.postMessage(JSON.stringify(msg), '*'); } catch(e) {}
            try { window.postMessage(msg, '*'); } catch(e) {}
          }
          window.__nagareCmd = cmd;
          var playing = false, lastClockRequest = 0;
          // NOTE: no announce-on-load here. A dead embed page (bot check, consent wall,
          // blocked autoplay) must never report ready — that would flip the player to
          // full opacity and show the learner a blank black frame for the whole stall
          // window. Ready is only the 'listening'/'onReady' handshake above, which means
          // YouTube's player is genuinely alive.
          window.addEventListener('message', function(ev){
            var d = ev.data;
            if (typeof d === 'string') { try { d = JSON.parse(d); } catch(e) { return; } }
            if (!d || typeof d !== 'object') return;
            if (d.event === 'listening' || d.event === 'onReady') { send({e:'ready'}); }
            else if (d.event === 'onStateChange') { playing = d.info === 1; send({e:'state', v:d.info}); }
            else if (d.event === 'onError') { send({e:'error', v:d.info}); }
            else if (d.event === 'infoDelivery' && d.info && typeof d.info.currentTime === 'number') {
              send({e:'time', v:d.info.currentTime});
            }
          });
          setInterval(function(){
            if(document.hidden) return;
            var now = performance.now();
            if(!playing && now - lastClockRequest < 250) return;
            lastClockRequest = now; cmd('getCurrentTime');
          }, 40);
        })();
        """
        let script = WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        view.configuration.userContentController.addUserScript(script)
    }

    /// Executes a player command in whichever load mode is active.
    private func runCommand(_ function: String, _ args: String = "") {
        guard isReady else { return }
        let js: String
        switch loadMode {
        case .iframeAPI:
            js = "player&&player.\(function)(\(args))"
        case .directEmbed:
            js = "window.__nagareCmd&&window.__nagareCmd('\(function)',[\(args)])"
        }
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func pollTime() {
        switch loadMode {
        case .iframeAPI:
            webView.evaluateJavaScript("nTime()", completionHandler: nil)
        case .directEmbed:
            break // the bridge streams time via infoDelivery
        }
    }

    /// A player that never becomes ready shows an endless spinner. If YouTube's API loaded
    /// but this video didn't, the video is the problem (report it). If the API itself never
    /// loaded, it's the network: fail quietly so the learner can skip, but don't blame the clip.
    private func startLoadWatchdog() {
        loadWatchdog?.cancel()
        let timeout: Duration = loadAttempt == 0 ? Self.readyTimeout : Self.retryReadyTimeout
        loadWatchdog = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self, !self.isReady, !self.embedFailed else { return }
            if self.apiLoaded {
                self.fail(code: PlaybackHealth.neverReadyCode)
            } else {
                self.embedFailed = true
                self.isPlaying = false
            }
        }
    }

    /// Manual "Try again": restarts the loading ladder from the first strategy.
    func retry() {
        autoRetryTask?.cancel()
        ladderTask?.cancel()
        wantsPlay = true
        needsUserPlayback = false
        reloadFromStart()
        startPolling()
    }

    /// Failure of this load attempt: stop, surface the code, tell PlaybackHealth (which
    /// gates on environment health before blocking/reporting) — then self-heal. A fresh
    /// embed session shortly after fixes the transient 150s and never-ready sessions that
    /// plague iOS 26.x WebKit, so the learner sees the poster for ~20s instead of a dead
    /// failure card. Definitive refusals skip the per-video retry.
    private func fail(code: Int) {
        loadWatchdog?.cancel()
        poller?.cancel()
        poller = nil
        let resumeOnRetry = wantsPlay
        wantsPlay = false
        isPlaying = false
        embedErrorCode = code
        embedFailed = true
        needsUserPlayback = false
        let limited = YouTubeSession.shared.isLimited
        // 152/153 are app-identity errors that would hit every video; never blame a clip for them.
        // Nor while the whole network is limited: then no video is at fault.
        if resumeOnRetry && !limited, PlaybackHealth.definitiveCodes.contains(code) || code < 0 {
            PlaybackHealth.recordFailure(clip: clip, code: code)
        }
        guard resumeOnRetry else { return }
        if limited, code != 100 {
            // One slow probe on the clip on screen; the first frame that plays lifts the limit.
            autoRetryTask?.cancel()
            autoRetryTask = Task { [weak self] in
                try? await Task.sleep(for: YouTubeSession.probeInterval)
                guard let self, !Task.isCancelled, self.embedFailed else { return }
                self.wantsPlay = resumeOnRetry
                self.reloadFromStart()
                if resumeOnRetry { self.startPolling() }
            }
            return
        }
        guard !PlaybackHealth.definitiveCodes.contains(code), autoRetries < 2 else { return }
        autoRetryTask?.cancel()
        autoRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, !Task.isCancelled, self.embedFailed else { return }
            self.autoRetries += 1
            self.wantsPlay = resumeOnRetry
            self.reloadFromStart()
            if resumeOnRetry { self.startPolling() }
        }
    }

    private static func playerHTML(videoId: String, host: String, origin: String) -> String {
        """
        <!DOCTYPE html><html><head>
        <meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body{margin:0;padding:0;background:#000;height:100%;overflow:hidden}#p{position:absolute;inset:0;width:100%;height:100%}</style>
        </head><body><div id="p"></div>
        <script>
        var player;
        function post(m){window.webkit.messageHandlers.yt.postMessage(m);}
        function onYouTubeIframeAPIReady(){
          post({e:'api'});
          player=new YT.Player('p',{
            host:'\(host)',
            videoId:'\(videoId)',
            playerVars:{
              playsinline:1,controls:1,rel:0,modestbranding:1,fs:0,
              iv_load_policy:3,cc_load_policy:0,enablejsapi:1,autoplay:0,mute:1,
              origin:'\(origin)',widget_referrer:'\(origin)'
            },
            events:{
              onReady:function(){post({e:'ready'});},
              onStateChange:function(ev){post({e:'state',v:ev.data});},
              onAutoplayBlocked:function(){post({e:'autoplayBlocked'});},
              onError:function(ev){post({e:'error',v:ev.data});}
            }
          });
          var f=document.querySelector('iframe'); if(f){f.setAttribute('referrerpolicy','strict-origin-when-cross-origin');}
        }
        function nTime(){ if(player&&player.getCurrentTime){post({e:'time',v:player.getCurrentTime()});} }
        var api=document.createElement('script');
        api.src='https://www.youtube.com/iframe_api';
        document.head.appendChild(api);
        </script></body></html>
        """
    }

    func play() {
        guard !embedFailed else { return }
        wantsPlay = true
        pauseAcknowledgementUntil = .distantPast
        didFinish = false
        lastProgressAt = Date()
        // Start muted so iOS allows autoplay; unmute once playback actually begins if desired.
        runCommand("mute")
        runCommand("playVideo")
        startPolling()
    }

    func pause() {
        if isPlaying || wantsPlay { pauseAcknowledgementUntil = .now.addingTimeInterval(2) }
        wantsPlay = false
        isPlaying = false
        runCommand("pauseVideo")
    }

    func seek(to time: Double) {
        seekRevision &+= 1
        PlaybackUI.jump(
            to: time,
            duration: duration,
            clip: clip,
            uiTime: &currentTime,
            line: &spokenLine,
            token: &spokenToken
        )
        clock = currentTime
        pendingSeek = (currentTime, .now.addingTimeInterval(2))
        // A seek can jump the reported clock without decoding a single frame.
        lastReportedTime = -1
        lastProgressAt = Date()
        runCommand("seekTo", "\(sourceStart + currentTime),true")
    }

    func setRate(_ rate: Double) {
        self.rate = rate
        runCommand("setPlaybackRate", "\(rate)")
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        runCommand(muted ? "mute" : "unMute")
    }

    func setLoop(_ range: ClosedRange<Double>?) {
        loopRange = range
        if let range, !range.contains(clock) { seek(to: range.lowerBound) }
    }

    func teardown() {
        loadWatchdog?.cancel()
        autoRetryTask?.cancel()
        ladderTask?.cancel()
        pause()
        poller?.cancel()
        poller = nil
        onFinished = nil
        onWatchTick = nil
        currentWebView?.configuration.userContentController.removeScriptMessageHandler(forName: "yt")
    }

    private func run(_ js: String) {
        guard isReady else { return }
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func startPolling() {
        poller?.cancel()
        poller = Task { [weak self] in
            var lastTick = Date()
            while !Task.isCancelled {
                // Short particles can be under 100 ms: sample near 30 Hz while playing.
                // Paused embeds need only a slow clock refresh for explicit seeking.
                let interval = self?.isPlaying == true ? Self.pollMilliseconds : 250
                try? await Task.sleep(for: .milliseconds(interval))
                guard let self else { return }
                // A long gap means the app was suspended, not that the video stalled.
                if Date().timeIntervalSince(lastTick) > 2 { self.lastProgressAt = Date() }
                lastTick = Date()
                pollTime()
                // Ready and asked to play, but time hasn't moved: a stalled video.
                if self.isReady, self.wantsPlay, !self.embedFailed,
                   Date().timeIntervalSince(self.lastProgressAt) > Self.stallTimeout {
                    self.fail(code: PlaybackHealth.stalledCode)
                    return
                }
                if self.isPlaying, self.hasRenderedVideo,
                   Date().timeIntervalSince(self.lastProgressAt) < 1 {
                    self.watchAccumulator += Double(interval) / 1000
                    if self.watchAccumulator >= 1 {
                        self.onWatchTick?(self.watchAccumulator)
                        self.watchAccumulator = 0
                    }
                }
            }
        }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let event = body["e"] as? String else { return }
        let value = body["v"]
        let number = (value as? Double) ?? (value as? Int).map(Double.init)
        handle(event: event, value: number)
    }

    private func handle(event: String, value: Double?) {
        switch event {
        case "aspect":
            guard let value, value.isFinite, value >= 0.1, value <= 10 else { return }
            if videoAspectRatio == nil || abs((videoAspectRatio ?? value) - value) > 0.01 {
                videoAspectRatio = value
            }
        case "api":
            apiLoaded = true
        case "ready":
            loadWatchdog?.cancel()
            lastProgressAt = Date()
            lastReportedTime = -1
            isReady = true
            embedFailed = false
            embedErrorCode = nil
            setRate(rate)
            // Keep muted until we confirm playing, then apply user mute preference.
            runCommand("mute")
            runCommand("seekTo", "\(sourceStart + currentTime),true")
            if wantsPlay { play() }
        case "autoplayBlocked":
            guard isReady, wantsPlay, !embedFailed else { return }
            wantsPlay = false
            isPlaying = false
            needsUserPlayback = true
        case "time":
            guard let value, value.isFinite else { return }
            let excerptTime = value - sourceStart
            if let pendingSeek {
                guard abs(excerptTime - pendingSeek.time) < 0.8 || Date.now >= pendingSeek.until else { return }
                self.pendingSeek = nil
            } else if !isPlaying {
                // A paused native seek moves the clock discontinuously. Small late
                // samples from the prior playing state must not move the cursor.
                guard !wantsPlay, abs(excerptTime - clock) >= 0.5 else { return }
                seekRevision &+= 1
            } else if lastReportedTime >= 0 && (value < lastReportedTime - 0.2 || value > lastReportedTime + 2) {
                seekRevision &+= 1
            }
            // The initial seek and buffering updates can change currentTime while the
            // picture is frozen. Only continuous forward movement confirms playback.
            let advanced = wantsPlay && lastReportedTime >= 0 &&
                value > lastReportedTime + 0.05 && value - lastReportedTime < 2
            lastReportedTime = value
            if advanced {
                lastProgressAt = Date()
                if isReady && !hasRenderedVideo {
                    hasRenderedVideo = true
                    YouTubeSession.shared.noteSuccess()
                    PlaybackHealth.noteSuccessfulPlayback()
                }
            }
            let clock = PlaybackUI.note(
                time: excerptTime,
                duration: duration,
                clip: clip,
                uiTime: &currentTime,
                line: &spokenLine,
                token: &spokenToken
            )
            self.clock = clock
            if isPlaying, let loopRange, clock >= loopRange.upperBound {
                seek(to: loopRange.lowerBound)
            } else if isPlaying, clock >= duration - 0.1, !didFinish, loopRange == nil {
                finish()
            }
        case "state":
            // 0 ended, 1 playing, 2 paused, 3 buffering.
            if value == 0, !didFinish { finish() }
            if value == 1 {
                if !wantsPlay && ((!hasRenderedVideo && !needsUserPlayback) || Date.now < pauseAcknowledgementUntil) {
                    runCommand("pauseVideo")
                    return
                }
                wantsPlay = true
                needsUserPlayback = false
                isPlaying = true
                didFinish = false
                lastProgressAt = .now
                if poller == nil { startPolling() }
                if !isMuted { runCommand("unMute") }
            } else if value == 2 {
                pauseAcknowledgementUntil = .distantPast
                if hasRenderedVideo { wantsPlay = false }
                isPlaying = false
            } else if value == 3 {
                isPlaying = false
            }
        case "error":
            let code = value.map { Int($0) } ?? 0
            print("[YouTube] player error \(code) for \(clip.videoId) (attempt \(loadAttempt + 1)/\(Self.embedLadder.count))")
            // "ready" often fires before the error; the player is not usable, so hide it
            // again and let the ladder advance (it used to stall on a stale isReady).
            isReady = false
            hasRenderedVideo = false
            needsUserPlayback = false
            let failedAttempt = loadAttempt
            if wantsPlay && (code == 101 || code == 150) {
                YouTubeSession.shared.noteRefusal(videoId: clip.videoId)
            }
            if PlaybackHealth.definitiveCodes.contains(code) || !wantsPlay {
                // A refusal should advance or open the circuit, not reload the same video in a burst.
                fail(code: code)
            } else if YouTubeSession.shared.isLimited {
                // YouTube is refusing this network. Walking the ladder would only fire more
                // embeds at it and prolong the block; fail quietly and probe slowly instead.
                ladderTask?.cancel()
                fail(code: code)
            } else if loadAttempt + 1 < Self.embedLadder.count {
                // An integration or identity error may respond to the next supported load strategy.
                ladderTask?.cancel()
                ladderTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard let self, !Task.isCancelled, self.loadAttempt == failedAttempt, !self.isReady else { return }
                    self.loadAttempt += 1
                    self.embedFailed = false
                    self.isReady = false
                    self.didFinish = false
                    self.loadWatchdog?.cancel()
                    self.loadEmbed(in: self.webView)
                }
            } else {
                fail(code: code)
            }
        default:
            break
        }
    }

    private func finish() {
        didFinish = true
        if let onFinished {
            pause()
            onFinished()
        } else {
            seek(to: loopRange?.lowerBound ?? 0)
            play()
        }
    }
}

/// Breaks the WKUserContentController → handler retain cycle.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}
