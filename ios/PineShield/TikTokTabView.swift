import SwiftUI
import UIKit
import WebKit

private enum TikTokContentRules {
    static let identifier = "PinePlayTikTokAdRules"

    // Block dedicated TikTok ad & telemetry hosts without touching accounts.google.com or video CDNs.
    static let json = """
    [
      {
        "trigger": { "url-filter": ".*ads\\\\.tiktok\\\\.com.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*analytics\\\\.tiktok\\\\.com.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*business-api\\\\.tiktok\\\\.com.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*mon\\\\.tiktokv\\\\.com.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*log-va\\\\.tiktokv\\\\.com.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": ".*doubleclick\\\\.net.*" },
        "action": { "type": "block" }
      }
    ]
    """
}

enum TikTokSection: String, CaseIterable, Identifiable {
    case forYou = "Dành cho bạn"
    case following = "Đang Follow"
    case profile = "Hồ sơ"

    var id: String { rawValue }

    var url: URL {
        switch self {
        case .forYou:
            return URL(string: "https://www.tiktok.com/foryou")!
        case .following:
            return URL(string: "https://www.tiktok.com/following")!
        case .profile:
            return URL(string: "https://www.tiktok.com/profile")!
        }
    }
}

private final class TikTokWeakHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

@MainActor
final class TikTokWebController: ObservableObject {
    nonisolated static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.3 Mobile/15E148 Safari/604.1"

    weak var mainWebView: WKWebView?
    @Published var activeSection: TikTokSection = .forYou
    @Published var isLoading: Bool = true
    @Published var isLoggedIn: Bool = false
    @Published var dismissLoginBanner: Bool = false
    @Published var oauthPopupWebView: WKWebView?
    @Published var statusMessage: String?

    init() {
        refreshCookies()
    }

    func selectSection(_ section: TikTokSection) {
        PineHaptics.light()
        activeSection = section
        statusMessage = nil
        load(url: section.url)
    }

    func startGoogleLogin() {
        PineHaptics.light()
        statusMessage = nil
        if let loginURL = URL(string: "https://www.tiktok.com/login") {
            load(url: loginURL)
        }
    }

    func reload() {
        statusMessage = nil
        if let webView = mainWebView {
            if webView.url != nil {
                webView.reload()
            } else {
                load(url: activeSection.url)
            }
        }
    }

    func load(url: URL) {
        let request = URLRequest(url: url)
        mainWebView?.load(request)
    }

    func pauseMedia() {
        mainWebView?.evaluateJavaScript("window.pineTikTokPauseAll && window.pineTikTokPauseAll();")
    }

    func refreshCookies() {
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
            let logged = cookies.contains { cookie in
                let domain = cookie.domain.lowercased()
                let isTikTokDomain = domain.contains("tiktok.com") || domain.contains("tiktokv.com")
                let authNames: Set<String> = ["sessionid", "sid_tt", "uid_tt", "sessionid_ss"]
                return isTikTokDomain && authNames.contains(cookie.name) && !cookie.value.isEmpty
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let becameLoggedIn = !self.isLoggedIn && logged
                self.isLoggedIn = logged
                if becameLoggedIn {
                    self.dismissLoginBanner = true
                    if self.mainWebView?.url?.path.contains("/login") == true {
                        self.load(url: self.activeSection.url)
                    }
                }
            }
        }
    }
}

private struct TikTokWebViewRepresentable: UIViewRepresentable {
    let controller: TikTokWebController

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        weak var controller: TikTokWebController?
        var hasLoadedInitialURL = false

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            // Reserved for future lightweight hooks without touching page state.
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            let webViewID = ObjectIdentifier(webView)
            Task { @MainActor [weak self] in
                guard let self, let ctrl = self.controller,
                      let mainWV = ctrl.mainWebView, ObjectIdentifier(mainWV) == webViewID else {
                    return
                }
                ctrl.isLoading = true
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let webViewID = ObjectIdentifier(webView)
            Task { @MainActor [weak self] in
                guard let self, let ctrl = self.controller else { return }
                if let mainWV = ctrl.mainWebView, ObjectIdentifier(mainWV) == webViewID {
                    ctrl.isLoading = false
                    ctrl.statusMessage = nil
                }
                ctrl.refreshCookies()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleFailure(for: webView, error: error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleFailure(for: webView, error: error)
        }

        private func handleFailure(for webView: WKWebView, error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled || nsErr.code == 102 {
                return
            }
            let webViewID = ObjectIdentifier(webView)
            let message = error.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, let ctrl = self.controller,
                      let mainWV = ctrl.mainWebView, ObjectIdentifier(mainWV) == webViewID else {
                    return
                }
                ctrl.isLoading = false
                ctrl.statusMessage = "Không tải được TikTok: \(message)"
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let scheme = (url.scheme ?? "").lowercased()
            let host = (url.host ?? "").lowercased()

            // Block deep links & App Store redirects so TikTok stays cleanly inside PinePlay.
            if !["http", "https", "about", "blob", "data"].contains(scheme) {
                decisionHandler(.cancel)
                return
            }
            if host == "apps.apple.com" || host == "itunes.apple.com" {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if let url = navigationAction.request.url {
                let scheme = (url.scheme ?? "").lowercased()
                let host = (url.host ?? "").lowercased()
                if !["http", "https", "about"].contains(scheme) || host == "apps.apple.com" || host == "itunes.apple.com" {
                    return nil
                }
            }

            // Google OAuth popups need a child WKWebView sharing the exact passed configuration (WKWebsiteDataStore.default).
            let popup = WKWebView(frame: .zero, configuration: configuration)
            popup.customUserAgent = TikTokWebController.mobileSafariUserAgent
            popup.navigationDelegate = self
            popup.uiDelegate = self
            popup.isOpaque = false
            popup.backgroundColor = .black

            let popupID = ObjectIdentifier(popup)
            Task { @MainActor [weak self, weak popup] in
                guard let self, let popup, ObjectIdentifier(popup) == popupID else { return }
                self.controller?.oauthPopupWebView = popup
            }
            return popup
        }

        func webViewDidClose(_ webView: WKWebView) {
            let webViewID = ObjectIdentifier(webView)
            Task { @MainActor [weak self] in
                guard let self, let ctrl = self.controller else { return }
                if let existing = ctrl.oauthPopupWebView, ObjectIdentifier(existing) == webViewID {
                    ctrl.oauthPopupWebView = nil
                }
                ctrl.refreshCookies()
            }
        }
    }

    private static let tiktokCleanScript = """
    (function () {
      if (window.__pineTikTokInjected) return;
      window.__pineTikTokInjected = true;

      var style = document.createElement('style');
      style.textContent = [
        'html, body { background: #000 !important; overscroll-behavior-y: contain !important; -webkit-overflow-scrolling: touch !important; }',
        '[data-e2e="open-app-button"], [data-e2e="download-app-banner"], [class*="DivOpenAppBanner"], [class*="DivDownloadBanner"], [class*="OpenApp"], [class*="DownloadApp"], [id*="open-app"], [id*="download-app"] { display: none !important; opacity: 0 !important; pointer-events: none !important; height: 0 !important; max-height: 0 !important; overflow: hidden !important; }'
      ].join('\\n');
      (document.head || document.documentElement).appendChild(style);

      function hideAppPrompts() {
        try {
          var buttons = document.querySelectorAll('a, button, div[role="button"]');
          for (var i = 0; i < buttons.length; i++) {
            var el = buttons[i];
            if (!el || el.dataset.pineChecked) continue;
            el.dataset.pineChecked = '1';
            var txt = (el.innerText || '').trim().toLowerCase();
            if (!txt || txt.length > 48) continue;
            if (txt === 'mở tiktok' || txt === 'open tiktok' || txt === 'mở ứng dụng' || txt === 'open app' || txt === 'get app' || txt === 'tải ứng dụng') {
              var banner = el.closest('[class*="Banner"], [class*="Floating"], [class*="Bottom"], [class*="Modal"]') || el;
              banner.style.setProperty('display', 'none', 'important');
            }
          }
        } catch (err) {}
      }

      hideAppPrompts();
      var obs = new MutationObserver(hideAppPrompts);
      if (document.body || document.documentElement) {
        obs.observe(document.body || document.documentElement, { childList: true, subtree: true });
      }

      window.pineTikTokPauseAll = function () {
        try {
          document.querySelectorAll('video, audio').forEach(function (media) {
            try { media.pause(); } catch (e) {}
          });
        } catch (err) {}
      };
    })();
    """

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.controller = controller
        return coordinator
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.default()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let script = WKUserScript(
            source: Self.tiktokCleanScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(script)
        config.userContentController.add(TikTokWeakHandler(delegate: context.coordinator), name: "pineTikTok")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = TikTokWebController.mobileSafariUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.allowsBackForwardNavigationGestures = true

        controller.mainWebView = webView

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: TikTokContentRules.identifier,
            encodedContentRuleList: TikTokContentRules.json
        ) { ruleList, _ in
            DispatchQueue.main.async {
                if let ruleList {
                    webView.configuration.userContentController.add(ruleList)
                }
                if !context.coordinator.hasLoadedInitialURL {
                    context.coordinator.hasLoadedInitialURL = true
                    webView.load(URLRequest(url: TikTokSection.forYou.url))
                }
            }
        }

        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.controller = controller
        if controller.mainWebView !== uiView {
            controller.mainWebView = uiView
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "pineTikTok")
        uiView.stopLoading()
    }
}

private struct TikTokOAuthPopupRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct TikTokTabView: View {
    @ObservedObject var controller: TikTokWebController
    let isActive: Bool
    var bottomDockClearance: CGFloat = 94

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            TikTokWebViewRepresentable(controller: controller)
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topQuickBar
                Spacer()

                if !controller.isLoggedIn && !controller.dismissLoginBanner {
                    firstTimeGoogleLoginCard
                        .padding(.horizontal, 14)
                        .padding(.bottom, bottomDockClearance)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }

            if controller.isLoading {
                VStack {
                    Spacer()
                    ProgressView()
                        .tint(.white)
                        .padding(12)
                        .background(Color.black.opacity(0.65), in: Circle())
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            if let errorMsg = controller.statusMessage {
                VStack(spacing: 10) {
                    Text(errorMsg)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                    Button("Thử tải lại") {
                        controller.reload()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PineTheme.lavenderButton)
                    .foregroundStyle(.black)
                }
                .padding(16)
                .background(PineTheme.surface.opacity(0.95), in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 24)
            }
        }
        .onChange(of: isActive) { _, active in
            if active {
                controller.refreshCookies()
            } else {
                controller.pauseMedia()
            }
        }
        .sheet(
            isPresented: Binding(
                get: { controller.oauthPopupWebView != nil },
                set: { presented in
                    if !presented {
                        controller.oauthPopupWebView = nil
                        controller.refreshCookies()
                    }
                }
            )
        ) {
            if let popup = controller.oauthPopupWebView {
                NavigationStack {
                    TikTokOAuthPopupRepresentable(webView: popup)
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle("Đăng nhập TikTok Google")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Đóng") {
                                    controller.oauthPopupWebView = nil
                                    controller.refreshCookies()
                                }
                            }
                        }
                }
                .preferredColorScheme(.dark)
            }
        }
    }

    private var topQuickBar: some View {
        HStack(spacing: 6) {
            ForEach(TikTokSection.allCases) { section in
                let selected = controller.activeSection == section
                Button {
                    controller.selectSection(section)
                } label: {
                    Text(section.rawValue)
                        .font(.system(size: 12.5, weight: selected ? .bold : .semibold))
                        .foregroundStyle(selected ? .black : .white)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(selected ? Color.white : Color.black.opacity(0.48))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            if !controller.isLoggedIn && controller.dismissLoginBanner {
                Button {
                    controller.startGoogleLogin()
                } label: {
                    Text("Đăng nhập")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(PineTheme.lavenderButton)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }

            Button {
                controller.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Color.black.opacity(0.5))
                    .clipShape(Circle())
            }
            .accessibilityLabel("Tải lại TikTok")
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.68), Color.clear],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var firstTimeGoogleLoginCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "person.crop.circle.badge.checkmark")
                    .font(.title3)
                    .foregroundStyle(PineTheme.lavenderButton)
                Text("Đồng bộ TikTok cá nhân")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button("Xem luôn") {
                    withAnimation(PineTheme.youtubeSpring) {
                        controller.dismissLoginBanner = true
                    }
                }
                .font(.caption.bold())
                .foregroundStyle(PineTheme.subtleText)
            }

            Button {
                controller.startGoogleLogin()
            } label: {
                Label("Đăng nhập TikTok bằng Google (1 lần duy nhất)", systemImage: "globe")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(PineTheme.lavenderButton)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)

            // OTP nội bộ của PinePlay không tự cấp cookie TikTok; phiên đăng nhập Google tại đây được WKWebsiteDataStore lưu cục bộ cho các lần sau.
            Text("Email OTP của PinePlay không tự cấp cookie TikTok — chỉ cần chọn đúng Gmail đó ở bước đăng nhập Google 1 lần ngay đây, app sẽ tự giữ phiên cho FYP, Đang Follow, Đã thích và Hồ sơ.")
                .font(.system(size: 11.5))
                .foregroundStyle(PineTheme.subtleText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 18))
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .stroke(Color.white.opacity(0.16), lineWidth: 0.8)
        )
    }
}
