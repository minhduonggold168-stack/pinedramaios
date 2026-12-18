import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit
import WebKit

private enum YouTubeWebContentRules {
    static let identifier = "PinePlayYouTubeWebAdRules"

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

private final class YouTubeWebWeakHandler: NSObject, WKScriptMessageHandler {
    weak var delegate: WKScriptMessageHandler?

    init(delegate: WKScriptMessageHandler) {
        self.delegate = delegate
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        delegate?.userContentController(userContentController, didReceive: message)
    }
}

private final class YouTubeWebLifecycleBag: @unchecked Sendable {
    var observers: [NSObjectProtocol] = []

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
        observers.removeAll()
    }
}

@MainActor
final class YouTubeWebSessionController: ObservableObject {
    static let homeURL = URL(string: "https://m.youtube.com/")!
    static let signInURL = URL(
        string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fm.youtube.com%2F"
    )!
    static let accountSwitcherURL = URL(
        string: "https://accounts.google.com/AccountChooser?service=youtube&continue=https%3A%2F%2Fm.youtube.com%2F"
    )!
    nonisolated static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Mobile/15E148 Safari/604.1"

    weak var mainWebView: WKWebView?
    weak var refreshControl: UIRefreshControl?

    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var isLoading: Bool = true
    @Published var isRefreshing: Bool = false
    @Published var isShortsPage: Bool = false
    @Published var currentURL: URL = homeURL
    @Published var lastValidURL: URL = homeURL
    @Published var pageTitle: String = "YouTube"
    @Published var loadErrorMessage: String? = nil

    @Published var isYouTubeSignedIn: Bool = false
    @Published var youtubeAccountLabel: String? = nil

    @Published var isPlaying: Bool = false
    @Published var isPiPActive: Bool = false
    @Published var canStartPiP: Bool = false
    @Published var pipHintMessage: String? = nil

    @Published var currentVideoTitle: String = ""
    @Published var currentChannelName: String = ""
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var playbackRate: Double = 1.0
    @Published var oauthPopupWebView: WKWebView? = nil

    var canGoNext: Bool = false
    var canGoPrevious: Bool = false

    fileprivate var userRequestedPause = false
    fileprivate var backgroundKeepAliveUntil: TimeInterval = 0
    fileprivate var didLastNavigationFail = false

    private let lifecycleBag = YouTubeWebLifecycleBag()
    private var audioSessionConfigured = false
    private var activeArtwork: MPMediaItemArtwork?
    private var artworkVideoID: String = ""
    private var artworkTask: Task<Void, Never>?
    private var pipHintDismissTask: Task<Void, Never>?
    private var refreshTimeoutTask: Task<Void, Never>?
    private var lastNowPlayingSync: TimeInterval = 0
    private var webBackgroundedWithoutPiP = false
    private var didShowAutoPiPHintForURL = ""
    private var wasPlayingBeforeInterruption = false

    init() {
        VaultPlaybackManager.shared.activeYouTubeWebController = self
        installLifecycleObservers()
        refreshYouTubeAuthCookies()
    }

    // MARK: - Navigation & Reload

    func load(url: URL) {
        loadErrorMessage = nil
        didLastNavigationFail = false
        if let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            lastValidURL = url
            currentURL = url
        }
        updateShortsRefreshMode(for: url)
        mainWebView?.load(URLRequest(url: url))
    }

    func goBack() {
        PineHaptics.light()
        loadErrorMessage = nil
        mainWebView?.goBack()
    }

    func goForward() {
        PineHaptics.light()
        loadErrorMessage = nil
        mainWebView?.goForward()
    }

    func goHome() {
        PineHaptics.light()
        load(url: Self.homeURL)
    }

    func openYouTubeSignInOrSwitcher() {
        PineHaptics.light()
        loadErrorMessage = nil
        load(url: isYouTubeSignedIn ? Self.accountSwitcherURL : Self.signInURL)
    }

    func openYouTubePath(_ urlString: String) {
        guard let target = URL(string: urlString) else { return }
        PineHaptics.light()
        load(url: target)
    }

    func reloadCurrentPage() {
        guard let webView = mainWebView else { return }
        loadErrorMessage = nil
        isRefreshing = true
        refreshTimeoutTask?.cancel()
        refreshTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled, let self else { return }
            self.finishRefreshing()
        }

        let currentAbs = webView.url?.absoluteString ?? ""
        if didLastNavigationFail || webView.url == nil || currentAbs == "about:blank" {
            didLastNavigationFail = false
            webView.load(URLRequest(url: lastValidURL))
            return
        }

        didLastNavigationFail = false
        webView.evaluateJavaScript("window.__pineYT && window.__pineYT.resetPlaybackGuard && window.__pineYT.resetPlaybackGuard();")
        webView.reload()
    }

    func finishRefreshing() {
        refreshTimeoutTask?.cancel()
        refreshTimeoutTask = nil
        isRefreshing = false
        if let rc = refreshControl, rc.isRefreshing {
            rc.endRefreshing()
        }
    }

    func handleHomeTabRetapped() {
        PineHaptics.light()
        let activeURL = mainWebView?.url ?? currentURL
        if Self.isMainFeedURL(activeURL) {
            mainWebView?.evaluateJavaScript("window.__pineYT && window.__pineYT.scrollToTop && window.__pineYT.scrollToTop();")
            mainWebView?.scrollView.setContentOffset(.zero, animated: true)
            reloadCurrentPage()
        } else {
            load(url: Self.homeURL)
        }
    }

    func updateShortsRefreshMode(for url: URL?) {
        let isShorts = Self.isShortsURL(url)
        if isShortsPage != isShorts {
            isShortsPage = isShorts
        }
        guard let scrollView = mainWebView?.scrollView else { return }
        if isShorts {
            finishRefreshing()
            if scrollView.refreshControl != nil {
                scrollView.refreshControl = nil
            }
            scrollView.alwaysBounceVertical = false
        } else {
            if let rc = refreshControl, scrollView.refreshControl !== rc {
                scrollView.refreshControl = rc
            }
            scrollView.bounces = true
            scrollView.alwaysBounceVertical = true
        }
    }

    nonisolated static func isMainFeedURL(_ url: URL?) -> Bool {
        guard let url, let host = url.host?.lowercased() else { return true }
        guard host == "m.youtube.com" || host == "www.youtube.com" || host == "youtube.com" else {
            return false
        }
        let path = url.path.lowercased()
        let query = url.query?.lowercased() ?? ""
        if query.contains("v=") || query.contains("search_query=") {
            return false
        }
        return path.isEmpty || path == "/"
    }

    nonisolated static func isShortsURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.path.lowercased().hasPrefix("/shorts")
    }

    // MARK: - Media, Background Audio & PiP

    func activatePlaybackSession() {
        let session = AVAudioSession.sharedInstance()
        if !audioSessionConfigured || session.category != .playback {
            do {
                try session.setCategory(
                    .playback,
                    mode: .moviePlayback,
                    options: [.allowAirPlay, .allowBluetoothA2DP]
                )
                try session.setActive(true)
                audioSessionConfigured = true
            } catch {
                audioSessionConfigured = false
            }
        }
    }

    func togglePictureInPicture() {
        activatePlaybackSession()
        mainWebView?.evaluateJavaScript("window.__pineYT && window.__pineYT.togglePiP && window.__pineYT.togglePiP();")
    }

    func play() {
        userRequestedPause = false
        activatePlaybackSession()
        mainWebView?.evaluateJavaScript("window.__pineYT && window.__pineYT.play && window.__pineYT.play();")
        isPlaying = true
        updateNowPlayingInfo(force: true)
    }

    func pause() {
        userRequestedPause = true
        mainWebView?.evaluateJavaScript("window.__pineYT && window.__pineYT.pause && window.__pineYT.pause();")
        isPlaying = false
        updateNowPlayingInfo(force: true)
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func seekBy(_ delta: Double) {
        let clamped = max(-300.0, min(300.0, delta))
        mainWebView?.evaluateJavaScript("window.__pineYT && window.__pineYT.seekBy && window.__pineYT.seekBy(\(clamped));")
        currentTime = max(0, currentTime + clamped)
        updateNowPlayingInfo(force: true)
    }

    func seekTo(_ seconds: Double) {
        let clamped = max(0.0, seconds)
        mainWebView?.evaluateJavaScript("window.__pineYT && window.__pineYT.seekTo && window.__pineYT.seekTo(\(clamped));")
        currentTime = clamped
        updateNowPlayingInfo(force: true)
    }

    func showPiPHint(_ message: String) {
        pipHintDismissTask?.cancel()
        pipHintMessage = message
        pipHintDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled, let self else { return }
            self.pipHintMessage = nil
        }
    }

    func updateNowPlayingInfo(force: Bool = false) {
        guard VaultPlaybackManager.shared.currentVideo == nil,
              VaultPlaybackManager.shared.activeYouTubeController?.currentVideoID.isEmpty ?? true else {
            return
        }
        guard !currentVideoTitle.isEmpty || isPlaying else { return }

        let now = Date().timeIntervalSinceReferenceDate
        if !force && now - lastNowPlayingSync < 0.9 {
            return
        }
        lastNowPlayingSync = now

        let remoteCenter = MPRemoteCommandCenter.shared()
        remoteCenter.nextTrackCommand.isEnabled = canGoNext
        remoteCenter.previousTrackCommand.isEnabled = canGoPrevious

        let resolvedTitle = currentVideoTitle.isEmpty ? (pageTitle.isEmpty ? "YouTube" : pageTitle) : currentVideoTitle
        let resolvedArtist = currentChannelName.isEmpty ? "PinePlay YouTube" : currentChannelName

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: resolvedTitle,
            MPMediaItemPropertyArtist: resolvedArtist,
            MPMediaItemPropertyAlbumTitle: "PinePlay",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime.isFinite ? max(0, currentTime) : 0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? max(0.25, playbackRate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: max(0.25, playbackRate),
        ]
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        if let activeArtwork {
            info[MPMediaItemPropertyArtwork] = activeArtwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    fileprivate func refreshArtworkIfNeeded(for urlString: String) {
        guard let vid = YouTubeService.extractVideoID(from: urlString), vid != artworkVideoID else {
            return
        }
        artworkVideoID = vid
        artworkTask?.cancel()
        activeArtwork = nil
        guard let thumbURL = URL(string: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg") else { return }
        artworkTask = Task { [weak self] in
            do {
                let (data, _) = try await URLSession.shared.data(from: thumbURL)
                guard !Task.isCancelled, let self, let image = UIImage(data: data) else { return }
                self.activeArtwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                self.updateNowPlayingInfo(force: true)
            } catch {
                // Ignore thumbnail load error without interrupting playback.
            }
        }
    }

    // MARK: - Auth Cookie Detection & Selective Sign Out

    func refreshYouTubeAuthCookies() {
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { [weak self] cookies in
            let authNames: Set<String> = [
                "SID", "HSID", "SSID", "APISID", "SAPISID",
                "__Secure-1PSID", "__Secure-3PSID", "__Secure-1PAPISID", "__Secure-3PAPISID", "LOGIN_INFO"
            ]
            var signedIn = false
            for cookie in cookies {
                let domain = cookie.domain.lowercased()
                let isYouTubeOrGoogle = domain.contains("youtube.com") || domain.contains("google.com")
                if isYouTubeOrGoogle && authNames.contains(cookie.name) && !cookie.value.isEmpty {
                    signedIn = true
                    break
                }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isYouTubeSignedIn = signedIn
                if !signedIn {
                    self.youtubeAccountLabel = nil
                }
            }
        }
    }

    func signOutYouTubeWeb() async {
        let store = WKWebsiteDataStore.default()
        let cookies = await withCheckedContinuation { continuation in
            store.httpCookieStore.getAllCookies { all in
                continuation.resume(returning: all)
            }
        }
        for cookie in cookies {
            let domain = cookie.domain.lowercased()
            if domain.contains("youtube.com") || domain.contains("google.com") || domain.contains("youtu.be") {
                await withCheckedContinuation { continuation in
                    store.httpCookieStore.delete(cookie) {
                        continuation.resume()
                    }
                }
            }
        }

        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await withCheckedContinuation { continuation in
            store.fetchDataRecords(ofTypes: allTypes) { recs in
                continuation.resume(returning: recs)
            }
        }
        let targetRecords = records.filter { rec in
            let name = rec.displayName.lowercased()
            return name.contains("youtube") || name.contains("google")
        }
        if !targetRecords.isEmpty {
            await withCheckedContinuation { continuation in
                store.removeData(ofTypes: allTypes, for: targetRecords) {
                    continuation.resume()
                }
            }
        }

        isYouTubeSignedIn = false
        youtubeAccountLabel = nil
        load(url: Self.homeURL)
    }

    // MARK: - App Lifecycle & Interruption Handlers

    private func installLifecycleObservers() {
        let nc = NotificationCenter.default

        let bgToken = nc.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleDidEnterBackground()
            }
        }

        let fgToken = nc.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleWillEnterForeground()
            }
        }

        let intToken = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw)
            }
        }

        lifecycleBag.observers = [bgToken, fgToken, intToken]
    }

    private func handleDidEnterBackground() {
        guard isPlaying && !userRequestedPause else { return }
        if !isPiPActive {
            webBackgroundedWithoutPiP = true
        }
        backgroundKeepAliveUntil = Date().timeIntervalSinceReferenceDate + 2.5
        activatePlaybackSession()
        mainWebView?.evaluateJavaScript("window.__pineYT && window.__pineYT.keepAlive && window.__pineYT.keepAlive();")
        updateNowPlayingInfo(force: true)

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard let self, !self.userRequestedPause else { return }
            if UIApplication.shared.applicationState != .active {
                self.activatePlaybackSession()
                self.mainWebView?.evaluateJavaScript(
                    "window.__pineYT && window.__pineYT.keepAlive && window.__pineYT.keepAlive();",
                    completionHandler: nil
                )
            }
        }
    }

    private func handleWillEnterForeground() {
        backgroundKeepAliveUntil = 0
        if webBackgroundedWithoutPiP {
            webBackgroundedWithoutPiP = false
            let currentKey = currentURL.absoluteString
            if !isPiPActive && !isShortsPage && didShowAutoPiPHintForURL != currentKey {
                didShowAutoPiPHintForURL = currentKey
                showPiPHint("Bấm nút Cửa sổ nổi trước khi thoát màn hình để thu nhỏ video.")
            }
        }
    }

    private func handleAudioInterruption(typeRaw: UInt?, optionsRaw: UInt) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            wasPlayingBeforeInterruption = isPlaying
            if isPlaying {
                mainWebView?.evaluateJavaScript("window.__pineYT && window.__pineYT.pause && window.__pineYT.pause();")
                isPlaying = false
                updateNowPlayingInfo(force: true)
            }
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            if options.contains(.shouldResume) && wasPlayingBeforeInterruption && !userRequestedPause {
                play()
            }
            wasPlayingBeforeInterruption = false
        @unknown default:
            break
        }
    }
}

struct YouTubeWebViewRepresentable: UIViewRepresentable {
    // Intentionally NOT @ObservedObject: keeps one persistent WKWebView across SwiftUI updates without ever reloading on re-render.
    let controller: YouTubeWebSessionController

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        weak var controller: YouTubeWebSessionController?
        weak var webView: WKWebView?
        var refreshControl: UIRefreshControl?
        var hasLoadedInitialURL = false
        private var observations: [NSKeyValueObservation] = []

        deinit {
            observations.removeAll()
        }

        @objc func handlePullToRefresh(_ sender: UIRefreshControl) {
            Task { @MainActor [weak self] in
                guard let self, let ctrl = self.controller else {
                    sender.endRefreshing()
                    return
                }
                if ctrl.isShortsPage {
                    ctrl.finishRefreshing()
                    return
                }
                PineHaptics.light()
                ctrl.reloadCurrentPage()
            }
        }

        func installObservations(on webView: WKWebView) {
            observations.removeAll()
            observations.append(webView.observe(\.canGoBack, options: [.initial, .new]) { [weak self] wv, _ in
                let val = wv.canGoBack
                Task { @MainActor [weak self] in
                    self?.controller?.canGoBack = val
                }
            })
            observations.append(webView.observe(\.canGoForward, options: [.initial, .new]) { [weak self] wv, _ in
                let val = wv.canGoForward
                Task { @MainActor [weak self] in
                    self?.controller?.canGoForward = val
                }
            })
            observations.append(webView.observe(\.isLoading, options: [.initial, .new]) { [weak self] wv, _ in
                let val = wv.isLoading
                Task { @MainActor [weak self] in
                    self?.controller?.isLoading = val
                }
            })
            observations.append(webView.observe(\.url, options: [.initial, .new]) { [weak self] wv, _ in
                let url = wv.url
                Task { @MainActor [weak self] in
                    guard let self, let ctrl = self.controller, let url else { return }
                    let abs = url.absoluteString
                    if abs != "about:blank" {
                        ctrl.currentURL = url
                        ctrl.refreshArtworkIfNeeded(for: abs)
                        ctrl.updateShortsRefreshMode(for: url)
                    }
                }
            })
            observations.append(webView.observe(\.title, options: [.initial, .new]) { [weak self] wv, _ in
                let rawTitle = wv.title ?? ""
                Task { @MainActor [weak self] in
                    guard let self, let ctrl = self.controller else { return }
                    let cleaned = rawTitle.replacingOccurrences(of: " - YouTube", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        ctrl.pageTitle = cleaned
                    }
                }
            })
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.name == "pineYTWeb",
                  let payload = message.body as? [String: Any],
                  let eventName = payload["event"] as? String else {
                return
            }

            Task { @MainActor [weak self] in
                guard let self, let ctrl = self.controller else { return }
                switch eventName {
                case "mediaState":
                    let playing = (payload["playing"] as? NSNumber)?.boolValue ?? false
                    let cur = (payload["currentTime"] as? NSNumber)?.doubleValue ?? 0
                    let dur = (payload["duration"] as? NSNumber)?.doubleValue ?? 0
                    let rate = (payload["rate"] as? NSNumber)?.doubleValue ?? 1.0
                    let pipActive = (payload["pipActive"] as? NSNumber)?.boolValue ?? false
                    let pipSupported = (payload["pipSupported"] as? NSNumber)?.boolValue ?? false
                    let title = (payload["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let channel = (payload["channel"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let accountHint = (payload["accountLabel"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    let now = Date().timeIntervalSinceReferenceDate
                    if !playing && !ctrl.userRequestedPause && now < ctrl.backgroundKeepAliveUntil {
                        ctrl.activatePlaybackSession()
                        ctrl.mainWebView?.evaluateJavaScript(
                            "window.__pineYT && window.__pineYT.keepAlive && window.__pineYT.keepAlive();",
                            completionHandler: nil
                        )
                    } else {
                        ctrl.isPlaying = playing
                    }
                    if playing {
                        ctrl.activatePlaybackSession()
                    }
                    if cur.isFinite && cur >= 0 { ctrl.currentTime = cur }
                    if dur.isFinite && dur >= 0 { ctrl.duration = dur }
                    if rate.isFinite && rate > 0 { ctrl.playbackRate = rate }
                    ctrl.isPiPActive = pipActive
                    if pipSupported { ctrl.canStartPiP = true }
                    if !title.isEmpty { ctrl.currentVideoTitle = title }
                    if !channel.isEmpty { ctrl.currentChannelName = channel }
                    if !accountHint.isEmpty { ctrl.youtubeAccountLabel = accountHint }
                    ctrl.updateNowPlayingInfo(force: false)

                case "pipState":
                    let active = (payload["active"] as? NSNumber)?.boolValue ?? false
                    let supported = (payload["supported"] as? NSNumber)?.boolValue ?? false
                    ctrl.isPiPActive = active
                    if supported { ctrl.canStartPiP = true }
                    if active { ctrl.pipHintMessage = nil }

                case "pipError":
                    ctrl.isPiPActive = false
                    ctrl.showPiPHint("Hãy bấm phát video trước rồi chạm Cửa sổ nổi.")

                case "urlChange":
                    if let urlStr = payload["url"] as? String, let parsed = URL(string: urlStr) {
                        ctrl.currentURL = parsed
                        ctrl.refreshArtworkIfNeeded(for: urlStr)
                        ctrl.updateShortsRefreshMode(for: parsed)
                    }
                    ctrl.refreshYouTubeAuthCookies()

                case "accountHint":
                    if let label = (payload["label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !label.isEmpty {
                        ctrl.youtubeAccountLabel = label
                    }

                default:
                    break
                }
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            guard webView === self.webView else { return }
            Task { @MainActor [weak self] in
                guard let self, let ctrl = self.controller else { return }
                ctrl.loadErrorMessage = nil
                ctrl.didLastNavigationFail = false
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor [weak self] in
                guard let self, let ctrl = self.controller else { return }
                if webView === self.webView {
                    ctrl.didLastNavigationFail = false
                    ctrl.loadErrorMessage = nil
                    ctrl.finishRefreshing()
                    if let url = webView.url, url.absoluteString != "about:blank" {
                        ctrl.currentURL = url
                        ctrl.lastValidURL = url
                        ctrl.updateShortsRefreshMode(for: url)
                        ctrl.refreshArtworkIfNeeded(for: url.absoluteString)
                    }
                }
                ctrl.refreshYouTubeAuthCookies()
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            handleNavigationFailure(for: webView, error: error)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            handleNavigationFailure(for: webView, error: error)
        }

        private func handleNavigationFailure(for webView: WKWebView, error: Error) {
            let nsErr = error as NSError
            if nsErr.code == NSURLErrorCancelled || nsErr.code == 102 {
                Task { @MainActor [weak self] in
                    self?.controller?.finishRefreshing()
                }
                return
            }
            guard webView === self.webView else { return }
            let message = error.localizedDescription
            Task { @MainActor [weak self] in
                guard let self, let ctrl = self.controller else { return }
                ctrl.didLastNavigationFail = true
                ctrl.finishRefreshing()
                ctrl.loadErrorMessage = "Không tải được YouTube lúc này: \(message)"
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

            // Block native YouTube / App Store deep-link hijacks cleanly.
            let blockedSchemes: Set<String> = ["youtube", "vnd.youtube", "itms-apps", "itms-appss", "itms", "intent"]
            if blockedSchemes.contains(scheme) {
                decisionHandler(.cancel)
                return
            }
            if !["http", "https", "about", "blob", "data"].contains(scheme) {
                decisionHandler(.cancel)
                return
            }
            if host == "apps.apple.com" || host == "itunes.apple.com" {
                decisionHandler(.cancel)
                return
            }

            if scheme == "http" || scheme == "https" {
                let isFirstParty = Self.isAllowedInAppHost(host)
                if !isFirstParty && navigationAction.navigationType == .linkActivated && navigationAction.targetFrame?.isMainFrame != false {
                    decisionHandler(.cancel)
                    UIApplication.shared.open(url)
                    return
                }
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
                if ["youtube", "vnd.youtube", "itms-apps", "itms-appss", "itms", "intent"].contains(scheme) {
                    return nil
                }
                if !["http", "https", "about"].contains(scheme) || host == "apps.apple.com" || host == "itunes.apple.com" {
                    return nil
                }
            }

            let popup = WKWebView(frame: .zero, configuration: configuration)
            popup.customUserAgent = YouTubeWebSessionController.mobileSafariUserAgent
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
                ctrl.refreshYouTubeAuthCookies()
            }
        }

        private static func isAllowedInAppHost(_ host: String) -> Bool {
            if host.isEmpty { return true }
            let suffixes = [
                "youtube.com",
                "youtu.be",
                "youtube-nocookie.com",
                "google.com",
                "google.com.vn",
                "googleapis.com",
                "gstatic.com",
                "googleusercontent.com",
                "googlevideo.com",
                "ytimg.com",
                "ggpht.com",
            ]
            return suffixes.contains { host == $0 || host.hasSuffix(".\($0)") }
        }
    }

    private static let mediaAndAdBlockScript = """
    (function () {
      try {
        if (window.__pineYTWebInstalled) return;
        window.__pineYTWebInstalled = true;

        function notify(payload) {
          try {
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pineYTWeb) {
              window.webkit.messageHandlers.pineYTWeb.postMessage(payload);
            }
          } catch (e) {}
        }

        // Keep background audio playing when switching apps or locking screen.
        var defineFalse = function (obj, prop) {
          try { Object.defineProperty(obj, prop, { get: function () { return false; }, configurable: true }); } catch (e) {}
        };
        var defineVisible = function (obj, prop) {
          try { Object.defineProperty(obj, prop, { get: function () { return 'visible'; }, configurable: true }); } catch (e) {}
        };
        defineFalse(document, 'hidden');
        defineFalse(document, 'webkitHidden');
        defineVisible(document, 'visibilityState');
        defineVisible(document, 'webkitVisibilityState');
        if (typeof Document !== 'undefined' && Document.prototype) {
          defineFalse(Document.prototype, 'hidden');
          defineFalse(Document.prototype, 'webkitHidden');
          defineVisible(Document.prototype, 'visibilityState');
          defineVisible(Document.prototype, 'webkitVisibilityState');
        }
        var blockedEvents = { visibilitychange: true, webkitvisibilitychange: true, pagehide: true, blur: true };
        var origWinAdd = window.addEventListener;
        var origDocAdd = document.addEventListener;
        window.addEventListener = function (type, listener, options) {
          if (blockedEvents[String(type || '').toLowerCase()]) return;
          return origWinAdd.apply(this, arguments);
        };
        document.addEventListener = function (type, listener, options) {
          if (blockedEvents[String(type || '').toLowerCase()]) return;
          return origDocAdd.apply(this, arguments);
        };
        ['visibilitychange', 'webkitvisibilitychange', 'pagehide', 'blur'].forEach(function (name) {
          try {
            origWinAdd.call(window, name, function (evt) {
              if (evt && evt.stopImmediatePropagation) evt.stopImmediatePropagation();
            }, true);
            origDocAdd.call(document, name, function (evt) {
              if (evt && evt.stopImmediatePropagation) evt.stopImmediatePropagation();
            }, true);
          } catch (err) {}
        });

        // Prevent native app deep-link hijacks.
        origDocAdd.call(document, 'click', function (evt) {
          try {
            var a = evt.target && evt.target.closest ? evt.target.closest('a[href]') : null;
            if (!a) return;
            var href = (a.getAttribute('href') || '').toLowerCase();
            if (href.indexOf('youtube:') === 0 ||
                href.indexOf('vnd.youtube:') === 0 ||
                href.indexOf('itms-apps:') === 0 ||
                href.indexOf('itms-appss:') === 0 ||
                href.indexOf('intent:') === 0) {
              evt.preventDefault();
              evt.stopPropagation();
            }
          } catch (err) {}
        }, true);

        var pineAdGuardMutedByUs = false;
        var pineLastMutedState = null;

        function findActiveVideo() {
          var videos = Array.prototype.slice.call(document.querySelectorAll('video'));
          if (!videos.length) return null;
          for (var i = 0; i < videos.length; i++) {
            if (!videos[i].paused && videos[i].readyState > 0) return videos[i];
          }
          for (var j = 0; j < videos.length; j++) {
            if (videos[j].currentSrc || videos[j].src) return videos[j];
          }
          return videos[0];
        }

        function readMeta() {
          var titleEl = document.querySelector('h2.slim-video-information-title, .slim-video-information-title, ytm-slim-video-metadata-section-renderer h2, #title h1');
          var chanEl = document.querySelector('.slim-owner-channel-name, ytm-slim-owner-renderer .YtmSlimOwnerChannelName, #channel-name');
          var rawTitle = titleEl ? (titleEl.innerText || titleEl.textContent || '') : (document.title || '');
          rawTitle = rawTitle.replace(/\\s*-\\s*YouTube$/i, '').trim();
          var rawChan = chanEl ? (chanEl.innerText || chanEl.textContent || '').trim() : '';
          var avatarBtn = document.querySelector('button[aria-label*="@"], a[aria-label*="@"], .profile-icon-img[alt], img[alt*="Avatar"]');
          var acctLabel = '';
          if (avatarBtn) {
            acctLabel = (avatarBtn.getAttribute('aria-label') || avatarBtn.getAttribute('alt') || '').trim();
          }
          return { title: rawTitle, channel: rawChan, accountLabel: acctLabel };
        }

        function trySkipVideoAds() {
          try {
            var player = document.querySelector('.html5-video-player');
            var isAd = player && (player.classList.contains('ad-showing') || player.classList.contains('ad-interrupting'));
            var v = findActiveVideo();
            if (isAd) {
              var skipSelectors = [
                '.ytp-ad-skip-button',
                '.ytp-ad-skip-button-modern',
                '.ytp-skip-ad-button',
                '.ytp-ad-skip-button-container button',
                'button[class*="skip"]'
              ];
              for (var s = 0; s < skipSelectors.length; s++) {
                var btn = document.querySelector(skipSelectors[s]);
                if (btn && typeof btn.click === 'function') {
                  btn.click();
                }
              }
              if (v && isFinite(v.duration) && v.duration > 0 && v.duration < 180) {
                if (pineLastMutedState === null) pineLastMutedState = v.muted;
                v.muted = true;
                pineAdGuardMutedByUs = true;
                if (v.currentTime < v.duration - 0.2) {
                  v.currentTime = Math.max(0, v.duration - 0.12);
                }
              }
            } else if (pineAdGuardMutedByUs && v) {
              v.muted = Boolean(pineLastMutedState);
              pineAdGuardMutedByUs = false;
              pineLastMutedState = null;
            }
          } catch (e) {}
        }

        function emitMediaState(v) {
          if (!v) return;
          var meta = readMeta();
          notify({
            event: 'mediaState',
            playing: !v.paused && !v.ended,
            currentTime: Number(v.currentTime || 0),
            duration: isFinite(v.duration) ? Number(v.duration || 0) : 0,
            rate: Number(v.playbackRate || 1),
            pipActive: v.webkitPresentationMode === 'picture-in-picture',
            pipSupported: typeof v.webkitSetPresentationMode === 'function',
            title: meta.title,
            channel: meta.channel,
            accountLabel: meta.accountLabel
          });
        }

        function hookVideo(v) {
          if (!v) return v;
          try {
            v.setAttribute('playsinline', '');
            v.setAttribute('webkit-playsinline', '');
            v.playsInline = true;
            if ('disablePictureInPicture' in v) {
              v.disablePictureInPicture = false;
            }
            if (!v.__pineHooked) {
              v.__pineHooked = true;
              v.addEventListener('webkitpresentationmodechanged', function () {
                notify({
                  event: 'pipState',
                  active: v.webkitPresentationMode === 'picture-in-picture',
                  supported: typeof v.webkitSetPresentationMode === 'function'
                });
                emitMediaState(v);
              }, false);
              ['play', 'pause', 'ended', 'loadedmetadata', 'ratechange'].forEach(function (evName) {
                v.addEventListener(evName, function () { emitMediaState(v); }, false);
              });
            }
          } catch (err) {}
          return v;
        }

        function scanMedia() {
          var v = findActiveVideo();
          if (v) hookVideo(v);
          trySkipVideoAds();
        }

        origDocAdd.call(document, 'play', function (e) {
          if (e && e.target && e.target.tagName === 'VIDEO') {
            hookVideo(e.target);
            emitMediaState(e.target);
          }
        }, true);

        setInterval(function () {
          scanMedia();
          var v = findActiveVideo();
          if (v && (!v.paused || v.webkitPresentationMode === 'picture-in-picture')) {
            emitMediaState(v);
          }
        }, 1000);

        if (!window.__pineHistoryPatched) {
          window.__pineHistoryPatched = true;
          var notifyUrlChange = function () {
            notify({
              event: 'urlChange',
              url: String(location.href || ''),
              isShorts: String(location.pathname || '').toLowerCase().indexOf('/shorts') === 0
            });
          };
          var origPush = history.pushState;
          var origReplace = history.replaceState;
          history.pushState = function () {
            var res = origPush.apply(this, arguments);
            notifyUrlChange();
            return res;
          };
          history.replaceState = function () {
            var res = origReplace.apply(this, arguments);
            notifyUrlChange();
            return res;
          };
          origWinAdd.call(window, 'popstate', notifyUrlChange, false);
          origWinAdd.call(window, 'hashchange', notifyUrlChange, false);
          origWinAdd.call(window, 'yt-navigate-finish', function () {
            notifyUrlChange();
            setTimeout(scanMedia, 300);
          }, false);
        }

        window.addEventListener('message', function (evt) {
          var d = evt && evt.data;
          if (!d || typeof d !== 'object') return;
          if (d.type === 'pineYT:togglePiP') {
            var vid = hookVideo(findActiveVideo());
            if (!vid || typeof vid.webkitSetPresentationMode !== 'function') {
              notify({ event: 'pipError', reason: 'unsupported' });
              return;
            }
            try {
              var next = vid.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture';
              vid.webkitSetPresentationMode(next);
            } catch (err) {
              notify({ event: 'pipError', reason: 'rejected' });
            }
          } else if (d.type === 'pineYT:keepAlive') {
            var kv = findActiveVideo();
            if (kv && kv.paused) {
              try { kv.play().catch(function () {}); } catch (err) {}
            }
          }
        }, false);

        window.__pineYT = {
          togglePiP: function () {
            var v = hookVideo(findActiveVideo());
            if (v && typeof v.webkitSetPresentationMode === 'function') {
              try {
                if (v.paused && v.readyState >= 1) {
                  v.play().catch(function () {});
                }
                var target = v.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture';
                v.webkitSetPresentationMode(target);
                return;
              } catch (err) {}
            }
            var iframe = document.querySelector('iframe');
            if (iframe && iframe.contentWindow) {
              iframe.contentWindow.postMessage({ type: 'pineYT:togglePiP' }, '*');
              return;
            }
            notify({ event: 'pipError', reason: 'not_ready' });
          },
          play: function () {
            var v = findActiveVideo();
            if (v && v.play) v.play().catch(function () {});
          },
          pause: function () {
            var v = findActiveVideo();
            if (v && v.pause) v.pause();
          },
          seekBy: function (delta) {
            var v = findActiveVideo();
            if (v) v.currentTime = Math.max(0, Number(v.currentTime || 0) + Number(delta || 0));
          },
          seekTo: function (sec) {
            var v = findActiveVideo();
            if (v) v.currentTime = Math.max(0, Number(sec || 0));
          },
          keepAlive: function () {
            var v = findActiveVideo();
            if (v && v.paused) {
              v.play().catch(function () {});
            }
            var iframe = document.querySelector('iframe');
            if (iframe && iframe.contentWindow) {
              iframe.contentWindow.postMessage({ type: 'pineYT:keepAlive' }, '*');
            }
          },
          scrollToTop: function () {
            try { window.scrollTo({ top: 0, behavior: 'smooth' }); } catch (e) { window.scrollTo(0, 0); }
          },
          resetPlaybackGuard: function () {
            pineAdGuardMutedByUs = false;
            pineLastMutedState = null;
          }
        };
      } catch (e) {}
    })();
    """

    private static let cleanUIScript = """
    (function () {
      try {
        if (window.__pineYTCleanInstalled) return;
        window.__pineYTCleanInstalled = true;

        var styleId = 'pineplay-yt-clean-style';
        if (!document.getElementById(styleId)) {
          var style = document.createElement('style');
          style.id = styleId;
          style.textContent = [
            'ytm-app-banner-renderer, ytm-mealbar-promo-renderer, ytm-promo-renderer,',
            'ytm-statement-banner-renderer, ytm-promoted-sparkles-web-renderer,',
            'ytm-promoted-video-renderer, ytm-in-feed-ad-layout-renderer,',
            'ytm-ad-slot-renderer, ad-slot-renderer, ytm-companion-slot,',
            '.ytp-ad-overlay-container, .ytp-ad-text-overlay,',
            'a[href^="vnd.youtube:"], a[href^="youtube:"], a[href*="apps.apple.com"],',
            '[data-e2e="open-app-button"] {',
            '  display: none !important;',
            '  opacity: 0 !important;',
            '  pointer-events: none !important;',
            '  max-height: 0 !important;',
            '  overflow: hidden !important;',
            '}'
          ].join('\\n');
          (document.head || document.documentElement).appendChild(style);
        }

        function hidePromoBanners() {
          try {
            var candidates = document.querySelectorAll('ytm-mealbar-promo-renderer, ytm-app-banner-renderer, a, button');
            for (var i = 0; i < candidates.length; i++) {
              var el = candidates[i];
              if (!el || el.dataset.pineBannerChecked) continue;
              el.dataset.pineBannerChecked = '1';
              var tag = (el.tagName || '').toLowerCase();
              if (tag === 'ytm-mealbar-promo-renderer' || tag === 'ytm-app-banner-renderer') {
                el.style.setProperty('display', 'none', 'important');
                continue;
              }
              var txt = (el.innerText || '').trim().toLowerCase();
              if (!txt || txt.length > 48) continue;
              if (txt === 'mở ứng dụng' || txt === 'open app' || txt === 'dùng ứng dụng' || txt === 'mở trong youtube' || txt === 'dùng thử miễn phí') {
                var box = el.closest('ytm-mealbar-promo-renderer, ytm-app-banner-renderer, [class*="banner"], [class*="promo"]') || el;
                box.style.setProperty('display', 'none', 'important');
              }
            }
          } catch (err) {}
        }

        hidePromoBanners();
        var cleanTimer = null;
        if (typeof MutationObserver !== 'undefined') {
          var obs = new MutationObserver(function () {
            if (cleanTimer) return;
            cleanTimer = setTimeout(function () {
              cleanTimer = null;
              hidePromoBanners();
            }, 450);
          });
          if (document.body || document.documentElement) {
            obs.observe(document.body || document.documentElement, { childList: true, subtree: true });
          }
        }
      } catch (e) {}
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
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        let mediaScript = WKUserScript(
            source: Self.mediaAndAdBlockScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        let cleanScript = WKUserScript(
            source: Self.cleanUIScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        config.userContentController.addUserScript(mediaScript)
        config.userContentController.addUserScript(cleanScript)
        config.userContentController.add(YouTubeWebWeakHandler(delegate: context.coordinator), name: "pineYTWeb")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = YouTubeWebSessionController.mobileSafariUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.bounces = true
        webView.scrollView.alwaysBounceVertical = true
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        webView.allowsBackForwardNavigationGestures = true

        let refreshControl = UIRefreshControl()
        refreshControl.tintColor = .white
        refreshControl.addTarget(context.coordinator, action: #selector(Coordinator.handlePullToRefresh(_:)), for: .valueChanged)
        webView.scrollView.refreshControl = refreshControl

        context.coordinator.webView = webView
        context.coordinator.refreshControl = refreshControl
        context.coordinator.installObservations(on: webView)

        controller.mainWebView = webView
        controller.refreshControl = refreshControl
        controller.activatePlaybackSession()

        WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: YouTubeWebContentRules.identifier,
            encodedContentRuleList: YouTubeWebContentRules.json
        ) { ruleList, _ in
            DispatchQueue.main.async {
                if let ruleList {
                    webView.configuration.userContentController.add(ruleList)
                }
                if !context.coordinator.hasLoadedInitialURL {
                    context.coordinator.hasLoadedInitialURL = true
                    webView.load(URLRequest(url: YouTubeWebSessionController.homeURL))
                }
            }
        }

        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        // Intentional NO-OP: never reload on SwiftUI re-renders or tab switches.
        context.coordinator.controller = controller
        if controller.mainWebView !== uiView {
            controller.mainWebView = uiView
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "pineYTWeb")
        uiView.stopLoading()
    }
}

private struct YouTubeOAuthPopupRepresentable: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct YouTubeWebHomeView: View {
    @ObservedObject var webController: YouTubeWebSessionController
    @Binding var showSettingsSheet: Bool
    @Binding var showAssistantSheet: Bool

    var body: some View {
        VStack(spacing: 0) {
            topBrowserToolbar
            Divider().overlay(PineTheme.divider)

            ZStack {
                Color.black

                YouTubeWebViewRepresentable(controller: webController)

                if let errorMsg = webController.loadErrorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 32))
                            .foregroundStyle(.orange)
                        Text(errorMsg)
                            .font(.subheadline)
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button {
                            PineHaptics.light()
                            webController.reloadCurrentPage()
                        } label: {
                            Label("Tải lại", systemImage: "arrow.clockwise")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 10)
                                .background(PineTheme.lavenderButton)
                                .clipShape(Capsule())
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(PineTheme.bg.opacity(0.95))
                }

                if let pipHint = webController.pipHintMessage, !pipHint.isEmpty {
                    VStack {
                        Spacer()
                        Text(pipHint)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.black.opacity(0.84), in: Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(Color.white.opacity(0.18), lineWidth: 0.7)
                            )
                            .padding(.horizontal, 18)
                            .padding(.bottom, 16)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(PineTheme.bg)
        .sheet(
            isPresented: Binding(
                get: { webController.oauthPopupWebView != nil },
                set: { presented in
                    if !presented {
                        webController.oauthPopupWebView = nil
                        webController.refreshYouTubeAuthCookies()
                    }
                }
            )
        ) {
            if let popup = webController.oauthPopupWebView {
                NavigationStack {
                    YouTubeOAuthPopupRepresentable(webView: popup)
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle("Tài khoản YouTube Google")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("Đóng") {
                                    webController.oauthPopupWebView = nil
                                    webController.refreshYouTubeAuthCookies()
                                }
                            }
                        }
                }
                .preferredColorScheme(.dark)
            }
        }
    }

    private var topBrowserToolbar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Button {
                    webController.goBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(webController.canGoBack ? .white : PineTheme.subtleText.opacity(0.45))
                        .frame(width: 34, height: 34)
                }
                .disabled(!webController.canGoBack)
                .accessibilityLabel("Quay lại")

                Button {
                    webController.goForward()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(webController.canGoForward ? .white : PineTheme.subtleText.opacity(0.45))
                        .frame(width: 34, height: 34)
                }
                .disabled(!webController.canGoForward)
                .accessibilityLabel("Tiến tới")

                Button {
                    webController.goHome()
                } label: {
                    Image(systemName: "house")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Trang chủ YouTube")

                Button {
                    PineHaptics.light()
                    webController.reloadCurrentPage()
                } label: {
                    if webController.isLoading || webController.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                            .frame(width: 34, height: 34)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                    }
                }
                .accessibilityLabel("Tải lại")
            }

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                Button {
                    PineHaptics.light()
                    webController.togglePictureInPicture()
                } label: {
                    Image(systemName: webController.isPiPActive ? "pip.exit" : "pip.enter")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(webController.isPiPActive ? PineTheme.lavenderButton : .white)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Cửa sổ nổi PiP")

                Button {
                    PineHaptics.light()
                    showSettingsSheet = true
                } label: {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(PineTheme.emerald)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Chặn quảng cáo")

                Button {
                    PineHaptics.light()
                    showAssistantSheet = true
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Trợ lý")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(PineTheme.bg)
    }
}
