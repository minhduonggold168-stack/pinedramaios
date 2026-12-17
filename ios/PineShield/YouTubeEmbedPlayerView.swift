import AVFoundation
import Foundation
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
    @Published var isMuted: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var playbackRate: Double = 1.0
    var onVideoEnded: (() -> Void)?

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
    }

    func seekBy(_ seconds: Double) {
        let clamped = max(-300.0, min(300.0, seconds))
        let target = max(0.0, currentTime + clamped)
        currentTime = target
        webView?.evaluateJavaScript("window.pineYTSeekBy && window.pineYTSeekBy(\(clamped));")
    }

    func setPlaybackRate(_ rate: Double) {
        let clamped = max(0.25, min(2.0, rate))
        playbackRate = clamped
        webView?.evaluateJavaScript("window.pineYTSetRate && window.pineYTSetRate(\(clamped));")
    }

    func toggleMute() {
        let nextMuted = !isMuted
        isMuted = nextMuted
        webView?.evaluateJavaScript("window.pineYTSetMuted && window.pineYTSetMuted(\(nextMuted ? "true" : "false"));")
    }

    func requestPictureInPicture() {
        webView?.evaluateJavaScript("window.pineYTRequestPiP && window.pineYTRequestPiP();")
    }

    func activatePlaybackSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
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
    @ObservedObject var controller: YouTubePlayerController

    final class Coordinator: NSObject, WKScriptMessageHandler {
        var loadedVideoID: String?
        var rulesApplied = false
        var playerReady = false
        weak var controller: YouTubePlayerController?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "pineYT",
                  let payload = message.body as? [String: Any],
                  let eventName = payload["event"] as? String else {
                return
            }
            let stateCode = (payload["state"] as? NSNumber)?.intValue
            let cur = (payload["currentTime"] as? NSNumber)?.doubleValue
            let dur = (payload["duration"] as? NSNumber)?.doubleValue
            let muted = (payload["muted"] as? NSNumber)?.boolValue

            Task { @MainActor [weak self] in
                guard let self, let controller = self.controller else { return }
                switch eventName {
                case "ready":
                    self.playerReady = true
                    controller.isPlayerReady = true
                    if let dur, dur.isFinite, dur > 0 {
                        controller.duration = dur
                    }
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
                        controller.isPlaying = (stateCode == 1)
                    }
                case "stateChange":
                    guard let stateCode else { return }
                    switch stateCode {
                    case 1:
                        controller.activatePlaybackSession()
                        controller.isPlaying = true
                    case 2, 3, -1:
                        controller.isPlaying = false
                    case 0:
                        controller.isPlaying = false
                        controller.onVideoEnded?()
                    default:
                        break
                    }
                default:
                    break
                }
            }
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
        if context.coordinator.loadedVideoID == videoID && context.coordinator.rulesApplied {
            return
        }

        let targetID = videoID
        let initialRate = controller.playbackRate
        if context.coordinator.rulesApplied {
            if context.coordinator.playerReady {
                context.coordinator.loadedVideoID = targetID
                uiView.evaluateJavaScript("window.pineYTLoadVideo && window.pineYTLoadVideo('\(targetID)', \(initialRate));")
            } else {
                Self.loadEmbedHTML(in: uiView, videoID: targetID, initialRate: initialRate, coordinator: context.coordinator)
            }
            return
        }

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: YouTubeContentRules.identifier,
            encodedContentRuleList: YouTubeContentRules.json
        ) { ruleList, _ in
            DispatchQueue.main.async {
                if let ruleList {
                    uiView.configuration.userContentController.add(ruleList)
                }
                context.coordinator.rulesApplied = true
                Self.loadEmbedHTML(in: uiView, videoID: targetID, initialRate: initialRate, coordinator: context.coordinator)
            }
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.loadedVideoID = nil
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
                    var dur = 0;
                    try { dur = Number(e.target.getDuration() || 0); } catch (err) {}
                    pineNotify({ event: 'ready', duration: dur });
                    startTicking();
                  },
                  onStateChange: function (e) {
                    pineNotify({ event: 'stateChange', state: e.data });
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
