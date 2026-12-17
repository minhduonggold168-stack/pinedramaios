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

struct YouTubeEmbedWebView: UIViewRepresentable {
    let videoID: String

    final class Coordinator {
        var loadedVideoID: String?
        var rulesApplied = false
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        guard YouTubeService.isValidVideoID(videoID) else { return }
        if context.coordinator.loadedVideoID == videoID && context.coordinator.rulesApplied {
            return
        }

        let targetID = videoID
        if context.coordinator.rulesApplied {
            Self.loadEmbedHTML(in: uiView, videoID: targetID, coordinator: context.coordinator)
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
                Self.loadEmbedHTML(in: uiView, videoID: targetID, coordinator: context.coordinator)
            }
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.loadedVideoID = nil
        uiView.stopLoading()
        uiView.loadHTMLString("", baseURL: nil)
    }

    private static func loadEmbedHTML(in webView: WKWebView, videoID: String, coordinator: Coordinator) {
        coordinator.loadedVideoID = videoID
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <meta charset="utf-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0" />
          <meta name="referrer" content="strict-origin-when-cross-origin" />
          <style>
            html, body {
              margin: 0;
              padding: 0;
              width: 100%;
              height: 100%;
              background: #000;
              overflow: hidden;
            }
            iframe {
              position: fixed;
              inset: 0;
              width: 100%;
              height: 100%;
              border: 0;
            }
          </style>
        </head>
        <body>
          <iframe
            src="https://www.youtube-nocookie.com/embed/\(videoID)?playsinline=1&rel=0&modestbranding=1"
            allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; fullscreen"
            allowfullscreen>
          </iframe>
        </body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: URL(string: "https://minhduonggold168-stack.github.io"))
    }
}
