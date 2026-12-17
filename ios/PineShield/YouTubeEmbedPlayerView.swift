import AVFoundation
import Foundation
import MediaPlayer
import SwiftUI
import WebKit

private enum YouTubeContentRules {
    static let identifier = "PineShieldYouTubeLiteRules"

    static let json = """
    [
      {
        "trigger": { "url-filter": ".*doubleclick\\\\.net.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*googlesyndication\\\\.com.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*googleadservices\\\\.com.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*youtube\\\\.com/api/stats/ads.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*youtube\\\\.com/pagead/.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*youtube\\\\.com/ptracking.*" },
        "action": { "type": "block" }
      }
    ]
    """
}

@MainActor
final class YouTubePlayerController: ObservableObject {
    static let supportedRates: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    weak var webView: WKWebView?
    @Published var isPlayerReady: Bool = false
    @Published var isPlaying: Bool = false
    @Published var isBuffering: Bool = false
    @Published var isMuted: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var playbackRate: Double = 1.0
    @Published var playerErrorMessage: String?

    private var audioSessionConfigured = false
    private(set) var activeVideoTitle: String = ""
    private(set) var activeChannelTitle: String = ""
    private var lastNowPlayingSync: TimeInterval = 0

    var onVideoEnded: (() -> Void)?

    func setActiveMetadata(title: String, channel: String) {
        activeVideoTitle = title
        activeChannelTitle = channel
        updateNowPlayingInfo(force: true)
    }

    func clearNowPlaying() {
        activeVideoTitle = ""
        activeChannelTitle = ""
        if VaultPlaybackManager.shared.currentVideo == nil {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
    }

    func updateNowPlayingInfo(force: Bool = false) {
        guard !activeVideoTitle.isEmpty,
              VaultPlaybackManager.shared.currentVideo == nil else {
            return
        }
        let now = Date().timeIntervalSinceReferenceDate
        if !force && now - lastNowPlayingSync < 0.8 {
            return
        }
        lastNowPlayingSync = now

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: activeVideoTitle,
            MPMediaItemPropertyArtist: activeChannelTitle.isEmpty ? "PinePlay YouTube" : activeChannelTitle,
            MPMediaItemPropertyAlbumTitle: "PinePlay",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime.isFinite ? max(0, currentTime) : 0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(playbackRate)
        ]
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func play() {
        activatePlaybackSession()
        webView?.evaluateJavaScript("window.pineYTPlay && window.pineYTPlay();")
    }

    func pause() {
        webView?.evaluateJavaScript("window.pineYTPause && window.pineYTPause();")
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func seekTo(_ seconds: Double) {
        let clamped = max(0.0, seconds)
        currentTime = clamped
        webView?.evaluateJavaScript("window.pineYTSeekTo && window.pineYTSeekTo(\(clamped));")
        updateNowPlayingInfo(force: true)
    }

    func seekBy(_ seconds: Double) {
        let clamped = max(-300.0, min(300.0, seconds))
        let target = max(0.0, currentTime + clamped)
        currentTime = target
        webView?.evaluateJavaScript("window.pineYTSeekBy && window.pineYTSeekBy(\(clamped));")
        updateNowPlayingInfo(force: true)
    }

    func setPlaybackRate(_ rate: Double) {
        let clamped = max(0.25, min(2.0, rate))
        playbackRate = clamped
        webView?.evaluateJavaScript("window.pineYTSetRate && window.pineYTSetRate(\(clamped));")
        updateNowPlayingInfo(force: true)
    }

    func toggleMute() {
        let nextMuted = !isMuted
        isMuted = nextMuted
        webView?.evaluateJavaScript("window.pineYTSetMuted && window.pineYTSetMuted(\(nextMuted ? "true" : "false"));")
    }

    func requestPictureInPicture() {
        webView?.evaluateJavaScript("window.pineYTRequestPiP && window.pineYTRequestPiP();")
    }

    func reloadCurrentVideo() {
        playerErrorMessage = nil
        isBuffering = true
        activatePlaybackSession()
        webView?.evaluateJavaScript("window.pineYTReload && window.pineYTReload();")
    }

    func activatePlaybackSession() {
        let session = AVAudioSession.sharedInstance()
        if !audioSessionConfigured || session.category != .playback {
            do {
                try session.setCategory(.playback, mode: .moviePlayback)
                try session.setActive(true)
                audioSessionConfigured = true
            } catch {
                audioSessionConfigured = false
            }
        }
    }
}

private final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

struct YouTubeEmbedWebView: UIViewRepresentable {
    let videoID: String
    // Intentionally NOT @ObservedObject: prevents 2Hz currentTime updates from re-invoking updateUIView.
    let controller: YouTubePlayerController

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var loadedVideoID: String?
        var pendingVideoID: String?
        var rulesApplied = false
        var isCompilingRules = false
        var playerReady = false
        weak var controller: YouTubePlayerController?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "pineYT",
                  let payload = message.body as? [String: Any],
                  let eventName = payload["event"] as? String else {
                return
            }
            let stateCode = (payload["state"] as? NSNumber)?.intValue
            let errorCode = (payload["code"] as? NSNumber)?.intValue
            let cur = (payload["currentTime"] as? NSNumber)?.doubleValue
            let dur = (payload["duration"] as? NSNumber)?.doubleValue
            let muted = (payload["muted"] as? NSNumber)?.boolValue

            Task { @MainActor [weak self] in
                guard let self, let controller = self.controller else { return }
                switch eventName {
                case "ready":
                    self.playerReady = true
                    controller.isPlayerReady = true
                    controller.isBuffering = false
                    controller.playerErrorMessage = nil
                    if let dur, dur.isFinite, dur > 0 {
                        controller.duration = dur
                    }
                    controller.updateNowPlayingInfo(force: true)
                case "timeUpdate":
                    if let cur, cur.isFinite, cur >= 0 {
                        controller.currentTime = cur
                    }
                    if let dur, dur.isFinite, dur > 0 {
                        controller.duration = dur
                    }
                    if let muted {
                        controller.isMuted = muted
                    }
                    if let stateCode {
                        if stateCode == 1 && !controller.isPlaying {
                            controller.isPlaying = true
                            controller.isBuffering = false
                        } else if stateCode == 2 && controller.isPlaying {
                            controller.isPlaying = false
                            controller.isBuffering = false
                        }
                    }
                    controller.updateNowPlayingInfo(force: false)
                case "stateChange":
                    guard let stateCode else { return }
                    switch stateCode {
                    case 1:
                        controller.isPlaying = true
                        controller.isBuffering = false
                        controller.playerErrorMessage = nil
                        controller.updateNowPlayingInfo(force: true)
                    case 2:
                        controller.isPlaying = false
                        controller.isBuffering = false
                        controller.updateNowPlayingInfo(force: true)
                    case 3:
                        controller.isBuffering = true
                    case -1:
                        controller.isPlaying = false
                    case 0:
                        controller.isPlaying = false
                        controller.isBuffering = false
                        controller.updateNowPlayingInfo(force: true)
                        controller.onVideoEnded?()
                    default:
                        break
                    }
                case "error":
                    controller.isPlaying = false
                    controller.isBuffering = false
                    controller.playerErrorMessage = YouTubeEmbedWebView.localizedEmbedError(for: errorCode ?? -1)
                    controller.updateNowPlayingInfo(force: true)
                default:
                    break
                }
            }
        }
    }

    static func localizedEmbedError(for code: Int) -> String {
        switch code {
        case 2:
            return "Mã video YouTube không hợp lệ (mã 2)."
        case 5:
            return "Trình phát HTML5 gặp sự cố với video này (mã 5). Bấm Thử lại để tải lại."
        case 100:
            return "Video không tồn tại hoặc đang đặt ở chế độ Riêng tư (mã 100)."
        case 101, 150:
            return "Chủ sở hữu video không cho phép phát nhúng ngoài ứng dụng YouTube (mã \(code))."
        default:
            return "Không thể phát video nhúng (mã lỗi YouTube: \(code))."
        }
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.controller = controller
        return coordinator
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.userContentController.add(WeakScriptMessageHandler(delegate: context.coordinator), name: "pineYT")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        controller.webView = webView
        controller.activatePlaybackSession()
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.controller = controller
        if controller.webView !== uiView {
            controller.webView = uiView
        }
        guard YouTubeService.isValidVideoID(videoID) else { return }

        if context.coordinator.loadedVideoID == videoID {
            return
        }

        context.coordinator.pendingVideoID = videoID
        let initialRate = controller.playbackRate

        if context.coordinator.rulesApplied {
            Task { @MainActor [weak ctrl = controller] in
                guard let ctrl else { return }
                ctrl.playerErrorMessage = nil
                ctrl.isBuffering = true
                ctrl.currentTime = 0
                ctrl.duration = 0
            }
            if context.coordinator.playerReady {
                context.coordinator.loadedVideoID = videoID
                uiView.evaluateJavaScript("window.pineYTLoadVideo && window.pineYTLoadVideo('\(videoID)', \(initialRate));")
            } else {
                Self.loadEmbedHTML(in: uiView, videoID: videoID, initialRate: initialRate, coordinator: context.coordinator)
            }
            return
        }

        guard !context.coordinator.isCompilingRules else {
            return
        }
        context.coordinator.isCompilingRules = true
        Task { @MainActor [weak ctrl = controller] in
            guard let ctrl else { return }
            ctrl.isBuffering = true
            ctrl.playerErrorMessage = nil
        }

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: YouTubeContentRules.identifier,
            encodedContentRuleList: YouTubeContentRules.json
        ) { ruleList, _ in
            DispatchQueue.main.async {
                context.coordinator.isCompilingRules = false
                if let ruleList {
                    uiView.configuration.userContentController.add(ruleList)
                }
                context.coordinator.rulesApplied = true
                let targetID = context.coordinator.pendingVideoID ?? videoID
                if context.coordinator.loadedVideoID != targetID {
                    Self.loadEmbedHTML(
                        in: uiView,
                        videoID: targetID,
                        initialRate: initialRate,
                        coordinator: context.coordinator
                    )
                }
            }
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.loadedVideoID = nil
        coordinator.pendingVideoID = nil
        coordinator.playerReady = false
        let ctrl = coordinator.controller
        let oldID = ObjectIdentifier(uiView)
        Task { @MainActor [weak ctrl] in
            guard let ctrl else { return }
            if let currentWV = ctrl.webView, ObjectIdentifier(currentWV) == oldID {
                ctrl.webView = nil
            }
            ctrl.isPlayerReady = false
            ctrl.isPlaying = false
            ctrl.isBuffering = false
            ctrl.playerErrorMessage = nil
            ctrl.currentTime = 0
            ctrl.duration = 0
        }
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "pineYT")
        uiView.stopLoading()
        uiView.loadHTMLString("", baseURL: nil)
    }

    private static func loadEmbedHTML(
        in webView: WKWebView,
        videoID: String,
        initialRate: Double,
        coordinator: Coordinator
    ) {
        guard YouTubeService.isValidVideoID(videoID) else { return }
        coordinator.loadedVideoID = videoID
        coordinator.playerReady = false

        let safeRate = max(0.25, min(2.0, initialRate))
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0" />
          <meta name="referrer" content="strict-origin-when-cross-origin" />
          <style>
            html, body, #player {
              margin: 0;
              padding: 0;
              width: 100%;
              height: 100%;
              background: #000;
              overflow: hidden;
            }
          </style>
        </head>
        <body>
          <div id="player"></div>
          <script>
            var pinePlayer = null;
            var pinePendingVideoId = "\(videoID)";
            var pinePendingRate = \(safeRate);
            var pineTickTimer = null;

            function pineNotify(payload) {
              try {
                if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pineYT) {
                  window.webkit.messageHandlers.pineYT.postMessage(payload);
                }
              } catch (e) {}
            }

            function startTicking() {
              if (pineTickTimer) return;
              pineTickTimer = setInterval(function () {
                if (!pinePlayer || !pinePlayer.getCurrentTime) return;
                try {
                  var cur = Number(pinePlayer.getCurrentTime() || 0);
                  var dur = Number(pinePlayer.getDuration ? (pinePlayer.getDuration() || 0) : 0);
                  var muted = Boolean(pinePlayer.isMuted && pinePlayer.isMuted());
                  var state = Number(pinePlayer.getPlayerState ? pinePlayer.getPlayerState() : -1);
                  pineNotify({ event: 'timeUpdate', currentTime: cur, duration: dur, muted: muted, state: state });
                } catch (err) {}
              }, 500);
            }

            function onYouTubeIframeAPIReady() {
              pinePlayer = new YT.Player('player', {
                host: 'https://www.youtube-nocookie.com',
                videoId: pinePendingVideoId,
                width: '100%',
                height: '100%',
                playerVars: {
                  controls: 0,
                  playsinline: 1,
                  rel: 0,
                  iv_load_policy: 3,
                  fs: 0,
                  disablekb: 1,
                  modestbranding: 1,
                  autoplay: 1,
                  enablejsapi: 1,
                  origin: 'https://minhduonggold168-stack.github.io'
                },
                events: {
                  onReady: function (e) {
                    if (pinePendingRate && pinePendingRate !== 1) {
                      try { e.target.setPlaybackRate(pinePendingRate); } catch (err) {}
                    }
                    try { e.target.playVideo(); } catch (err) {}
                    var dur = 0;
                    try { dur = Number(e.target.getDuration() || 0); } catch (err) {}
                    pineNotify({ event: 'ready', duration: dur });
                    startTicking();
                  },
                  onStateChange: function (e) {
                    pineNotify({ event: 'stateChange', state: Number(e.data) });
                  },
                  onError: function (e) {
                    pineNotify({ event: 'error', code: Number(e && e.data !== undefined ? e.data : -1) });
                  }
                }
              });
            }

            window.pineYTPlay = function () {
              if (pinePlayer && pinePlayer.playVideo) pinePlayer.playVideo();
            };
            window.pineYTPause = function () {
              if (pinePlayer && pinePlayer.pauseVideo) pinePlayer.pauseVideo();
            };
            window.pineYTSeekTo = function (sec) {
              if (pinePlayer && pinePlayer.seekTo) pinePlayer.seekTo(Math.max(0, Number(sec || 0)), true);
            };
            window.pineYTSeekBy = function (delta) {
              if (pinePlayer && pinePlayer.getCurrentTime && pinePlayer.seekTo) {
                var cur = Number(pinePlayer.getCurrentTime() || 0);
                var next = Math.max(0, cur + Number(delta || 0));
                pinePlayer.seekTo(next, true);
              }
            };
            window.pineYTSetRate = function (rate) {
              pinePendingRate = Number(rate || 1);
              if (pinePlayer && pinePlayer.setPlaybackRate) {
                pinePlayer.setPlaybackRate(pinePendingRate);
              }
            };
            window.pineYTSetMuted = function (shouldMute) {
              if (!pinePlayer) return;
              if (shouldMute && pinePlayer.mute) pinePlayer.mute();
              if (!shouldMute && pinePlayer.unMute) pinePlayer.unMute();
            };
            window.pineYTRequestPiP = function () {
              try {
                var iframe = document.querySelector('#player iframe') || document.querySelector('iframe');
                var doc = iframe && iframe.contentDocument ? iframe.contentDocument : document;
                var video = doc.querySelector('video');
                if (video && video.webkitSetPresentationMode) {
                  video.webkitSetPresentationMode(
                    video.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture'
                  );
                }
              } catch (err) {}
            };
            window.pineYTLoadVideo = function (vid, rate) {
              pinePendingVideoId = vid;
              if (rate) pinePendingRate = Number(rate);
              if (pinePlayer && pinePlayer.loadVideoById) {
                pinePlayer.loadVideoById(vid);
                if (pinePlayer.setPlaybackRate && pinePendingRate) {
                  pinePlayer.setPlaybackRate(pinePendingRate);
                }
              }
            };
            window.pineYTReload = function () {
              if (pinePlayer && pinePendingVideoId && pinePlayer.loadVideoById) {
                pinePlayer.loadVideoById(pinePendingVideoId);
              }
            };
            window.addEventListener('beforeunload', function () {
              if (pineTickTimer) {
                clearInterval(pineTickTimer);
                pineTickTimer = null;
              }
            });
          </script>
          <script src="https://www.youtube.com/iframe_api"></script>
        </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://minhduonggold168-stack.github.io"))
    }
}
