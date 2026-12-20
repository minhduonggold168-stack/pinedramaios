import AVFoundation
import MediaPlayer
import SwiftUI
import UIKit
import WebKit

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
    static let shortsURL = URL(string: "https://m.youtube.com/shorts")!
    static let signInURL = URL(
        string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https%3A%2F%2Fm.youtube.com%2F"
    )!
    static let accountSwitcherURL = URL(
        string: "https://accounts.google.com/AccountChooser?service=youtube&continue=https%3A%2F%2Fm.youtube.com%2F"
    )!
    nonisolated static let mobileSafariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.4 Mobile/15E148 Safari/604.1"

    private enum Keys {
        static let accountName = "pineplay.ytweb.accountName"
        static let accountHandle = "pineplay.ytweb.accountHandle"
        static let accountAvatar = "pineplay.ytweb.accountAvatar"
        static let preferVietnamese = "pineplay.ytweb.preferVietnamese"
        static let playbackRate = "pineplay.ytweb.playbackRate"
        static let resumeURL = "pineplay.ytweb.resumeURL"
        static let resumeTitle = "pineplay.ytweb.resumeTitle"
        static let resumeSeconds = "pineplay.ytweb.resumeSeconds"
        static let hidePlayables = "pineplay.ytweb.hidePlayables"
        static let hidePaidPromotion = "pineplay.ytweb.hidePaidPromotion"
        static let autoSkipAds = "pineplay.ytweb.autoSkipAds"
    }

    static let supportedPlaybackRates: [Double] = [1.0, 1.25, 1.5, 2.0]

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
    @Published var youtubeAccountName: String? = nil
    @Published var youtubeAccountHandle: String? = nil
    @Published var youtubeAccountAvatarURL: String? = nil

    @Published var isPlaying: Bool = false
    @Published var isPiPActive: Bool = false
    @Published var canStartPiP: Bool = false
    @Published var pipHintMessage: String? = nil

    @Published var currentVideoTitle: String = ""
    @Published var currentChannelName: String = ""
    @Published var playbackRate: Double = 1.0
    @Published var preferVietnameseYouTube: Bool = true
    @Published var sleepTimerLabel: String? = nil
    @Published private(set) var hidePlayables: Bool = true
    @Published private(set) var hidePaidPromotion: Bool = true
    @Published private(set) var autoSkipAds: Bool = true
    @Published var savedResumeTitle: String? = nil
    @Published var savedResumeSeconds: Double = 0
    @Published var oauthPopupWebView: WKWebView? = nil

    // Non-@Published so frequent time updates do not trigger full SwiftUI root re-renders.
    var currentTime: Double = 0
    var duration: Double = 0

    var canGoNext: Bool = false
    var canGoPrevious: Bool = false

    var youtubeAccountLabel: String? {
        let cleanName = Self.sanitizeAccountCandidate(youtubeAccountName)
        let cleanHandle = Self.sanitizeAccountCandidate(youtubeAccountHandle)
        if let cleanName, let cleanHandle {
            if cleanName.lowercased().contains(cleanHandle.lowercased()) {
                return cleanName
            }
            return "\(cleanName) · \(cleanHandle)"
        }
        return cleanName ?? cleanHandle
    }

    var isHomeFeedPage: Bool {
        !isShortsPage && Self.isMainFeedURL(currentURL)
    }

    var hasResumeCandidate: Bool {
        guard let urlStr = UserDefaults.standard.string(forKey: Keys.resumeURL),
              !urlStr.isEmpty,
              savedResumeSeconds >= 5 else {
            return false
        }
        return true
    }

    var formattedPlaybackRate: String {
        if abs(playbackRate - Double(Int(playbackRate))) < 0.01 {
            return String(format: "%.0fx", playbackRate)
        }
        return String(format: "%.2gx", playbackRate)
    }

    fileprivate var userRequestedPause = false
    fileprivate var backgroundKeepAliveUntil: TimeInterval = 0
    fileprivate var didLastNavigationFail = false
    fileprivate var pendingRestoreSeekSeconds: Double? = nil
    fileprivate var webContentRetryTimestamps: [TimeInterval] = []
    fileprivate var sleepAtEndOfCurrentVideo = false

    private let lifecycleBag = YouTubeWebLifecycleBag()
    private let networkMonitor = NetworkMonitor()
    private var audioSessionConfigured = false
    private var activeArtwork: MPMediaItemArtwork?
    private var artworkVideoID: String = ""
    private var artworkTask: Task<Void, Never>?
    private var pipHintDismissTask: Task<Void, Never>?
    private var refreshTimeoutTask: Task<Void, Never>?
    private var sleepTimerTask: Task<Void, Never>?
    private var lastNowPlayingSync: TimeInterval = 0
    private var lastResumePersist: TimeInterval = 0
    private var webBackgroundedWithoutPiP = false
    private var didShowAutoPiPHintForURL = ""
    private var wasPlayingBeforeInterruption = false

    init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Keys.preferVietnamese) != nil {
            self.preferVietnameseYouTube = defaults.bool(forKey: Keys.preferVietnamese)
        } else {
            self.preferVietnameseYouTube = true
        }
        let savedRate = defaults.double(forKey: Keys.playbackRate)
        if Self.supportedPlaybackRates.contains(savedRate) {
            self.playbackRate = savedRate
        }
        self.youtubeAccountName = Self.sanitizeAccountCandidate(defaults.string(forKey: Keys.accountName))
        self.youtubeAccountHandle = Self.sanitizeAccountCandidate(defaults.string(forKey: Keys.accountHandle))
        self.youtubeAccountAvatarURL = Self.sanitizeAvatarURL(defaults.string(forKey: Keys.accountAvatar))
        if let savedTitle = defaults.string(forKey: Keys.resumeTitle), !savedTitle.isEmpty {
            self.savedResumeTitle = savedTitle
            self.savedResumeSeconds = defaults.double(forKey: Keys.resumeSeconds)
        }

        self.hidePlayables = defaults.object(forKey: Keys.hidePlayables) as? Bool ?? true
        self.hidePaidPromotion = defaults.object(forKey: Keys.hidePaidPromotion) as? Bool ?? true
        self.autoSkipAds = defaults.object(forKey: Keys.autoSkipAds) as? Bool ?? true

        VaultPlaybackManager.shared.activeYouTubeWebController = self
        installLifecycleObservers()
        networkMonitor.onChange = { [weak self] change, interface in
            self?.handleNetworkChange(change, interface: interface)
        }
        networkMonitor.start()
        refreshYouTubeAuthCookies()
    }

    // MARK: - Language & Account Sanitizers

    nonisolated static func sanitizeAccountCandidate(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.count <= 80 else { return nil }
        let lower = cleaned.lowercased()
        let forbiddenPrefixes = [
            "subscribe",
            "unsubscribe",
            "subscribed",
            "đăng ký",
            "đã đăng ký",
            "hủy đăng ký",
            "theo dõi",
            "đang theo dõi",
            "bỏ theo dõi",
        ]
        for prefix in forbiddenPrefixes where lower.hasPrefix(prefix) {
            return nil
        }
        if lower.contains("subscribe to ") || lower.contains("đăng ký kênh ") {
            return nil
        }
        return cleaned
    }

    nonisolated static func sanitizeAvatarURL(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        return trimmed
    }

    func applyVerifiedAccount(name: String?, handle: String?, avatarURL: String?) {
        let cleanName = Self.sanitizeAccountCandidate(name)
        let cleanHandle = Self.sanitizeAccountCandidate(handle)
        let cleanAvatar = Self.sanitizeAvatarURL(avatarURL)
        let defaults = UserDefaults.standard

        if let cleanName, cleanName != youtubeAccountName {
            youtubeAccountName = cleanName
            defaults.set(cleanName, forKey: Keys.accountName)
        }
        if let cleanHandle, cleanHandle != youtubeAccountHandle {
            youtubeAccountHandle = cleanHandle
            defaults.set(cleanHandle, forKey: Keys.accountHandle)
        }
        if let cleanAvatar, cleanAvatar != youtubeAccountAvatarURL {
            youtubeAccountAvatarURL = cleanAvatar
            defaults.set(cleanAvatar, forKey: Keys.accountAvatar)
        }
    }

    func localizedYouTubeURL(_ url: URL) -> URL {
        guard preferVietnameseYouTube,
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = comps.host?.lowercased(),
              host == "m.youtube.com" || host == "www.youtube.com" || host == "youtube.com" else {
            return url
        }
        var items = comps.queryItems ?? []
        if !items.contains(where: { $0.name == "hl" }) {
            items.append(URLQueryItem(name: "hl", value: "vi"))
            comps.queryItems = items
        }
        return comps.url ?? url
    }

    func setPreferVietnameseYouTube(_ enabled: Bool) {
        guard preferVietnameseYouTube != enabled else { return }
        preferVietnameseYouTube = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.preferVietnamese)

        guard let webView = mainWebView,
              let active = webView.url,
              var comps = URLComponents(url: active, resolvingAgainstBaseURL: false),
              let host = comps.host?.lowercased(),
              host == "m.youtube.com" || host == "www.youtube.com" || host == "youtube.com" else {
            return
        }
        var items = (comps.queryItems ?? []).filter { $0.name != "hl" }
        if enabled {
            items.append(URLQueryItem(name: "hl", value: "vi"))
        }
        comps.queryItems = items.isEmpty ? nil : items
        if let target = comps.url {
            load(url: target)
        }
    }

    // MARK: - Bộ lọc nội dung

    var contentOptionsScript: String {
        YouTubeSharedWebScripts.optionsScript(
            hidePlayables: hidePlayables,
            hidePaidPromotion: hidePaidPromotion,
            autoSkipAds: autoSkipAds
        )
    }

    func setHidePlayables(_ enabled: Bool) {
        hidePlayables = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.hidePlayables)
        applyContentOptions()
    }

    func setHidePaidPromotion(_ enabled: Bool) {
        hidePaidPromotion = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.hidePaidPromotion)
        applyContentOptions()
    }

    func setAutoSkipAds(_ enabled: Bool) {
        autoSkipAds = enabled
        UserDefaults.standard.set(enabled, forKey: Keys.autoSkipAds)
        applyContentOptions()
    }

    /// Áp dụng ngay cho trang đang mở và cho mọi trang tải sau đó, không cần tải lại.
    private func applyContentOptions() {
        guard let webView = mainWebView else { return }
        YouTubeWebViewRepresentable.installUserScripts(
            on: webView.configuration.userContentController,
            optionsScript: contentOptionsScript
        )
        webView.evaluateJavaScript(contentOptionsScript, completionHandler: nil)
    }

    private func handleNetworkChange(_ change: NetworkMonitor.Change, interface: String) {
        switch change {
        case .lost:
            DiagnosticLogger.shared.log("Mạng: mất kết nối")
            showPiPHint("Mất kết nối mạng. Ứng dụng sẽ tự thử lại khi có mạng.")
        case .restored:
            DiagnosticLogger.shared.log("Mạng: có lại qua \(interface)")
            if didLastNavigationFail {
                reloadCurrentPage()
            }
        case .switched:
            DiagnosticLogger.shared.log("Mạng: chuyển sang \(interface)")
            if didLastNavigationFail {
                reloadCurrentPage()
            }
        }
    }

    // MARK: - Navigation & Reload

    func load(url: URL, applyLanguage: Bool = true) {
        let finalURL = applyLanguage ? localizedYouTubeURL(url) : url
        loadErrorMessage = nil
        didLastNavigationFail = false
        if let scheme = finalURL.scheme?.lowercased(), scheme == "https" || scheme == "http" {
            lastValidURL = finalURL
            currentURL = finalURL
        }
        updateShortsRefreshMode(for: finalURL)
        mainWebView?.load(URLRequest(url: finalURL))
    }

    func goBack() {
        PineHaptics.light()
        loadErrorMessage = nil
        if mainWebView?.canGoBack == true {
            mainWebView?.goBack()
        } else if isShortsPage {
            load(url: Self.homeURL)
        }
    }

    func goForward() {
        PineHaptics.light()
        loadErrorMessage = nil
        mainWebView?.goForward()
    }

    func goHome() {
        PineHaptics.light()
        returnToHomeFeed()
    }

    /// Quay lại đúng mục Trang chủ trong lịch sử để giữ vị trí cuộn; chỉ tải mới khi không còn mục đó.
    private func returnToHomeFeed() {
        loadErrorMessage = nil
        guard !didLastNavigationFail, let webView = mainWebView, let liveURL = webView.url else {
            load(url: Self.homeURL)
            return
        }
        if liveURL.absoluteString != "about:blank" && Self.isYouTubeHomeURL(liveURL) {
            return
        }
        if let item = webView.backForwardList.backList.last(where: { Self.isYouTubeHomeURL($0.url) }) {
            webView.go(to: item)
            return
        }
        load(url: Self.homeURL)
    }

    nonisolated static func isYouTubeHomeURL(_ url: URL) -> Bool {
        url.host != nil && isMainFeedURL(url)
    }

    func openShorts() {
        PineHaptics.light()
        if Self.isShortsURL(mainWebView?.url ?? currentURL) {
            return
        }
        load(url: Self.shortsURL)
    }

    func openYouTubeSignInOrSwitcher() {
        PineHaptics.light()
        loadErrorMessage = nil
        load(url: isYouTubeSignedIn ? Self.accountSwitcherURL : Self.signInURL, applyLanguage: false)
    }

    func openYouTubePath(_ urlString: String) {
        guard let target = URL(string: urlString) else { return }
        PineHaptics.light()
        load(url: target)
    }

    func reloadCurrentPage(fromPullToRefresh: Bool = false) {
        guard let webView = mainWebView else { return }
        // Guard against SPA transitions into /shorts right before reloading.
        let liveURL = webView.url ?? currentURL
        if fromPullToRefresh && Self.isShortsURL(liveURL) {
            updateShortsRefreshMode(for: liveURL)
            finishRefreshing()
            return
        }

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
            webView.load(URLRequest(url: localizedYouTubeURL(lastValidURL)))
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
        if !Self.isShortsURL(activeURL) && Self.isMainFeedURL(activeURL) {
            mainWebView?.evaluateJavaScript("window.__pineYT && window.__pineYT.scrollToTop && window.__pineYT.scrollToTop();")
            mainWebView?.scrollView.setContentOffset(.zero, animated: true)
            reloadCurrentPage()
        } else {
            returnToHomeFeed()
        }
    }

    func updateShortsRefreshMode(for url: URL?) {
        let isShorts = Self.isShortsURL(url)
        if isShortsPage != isShorts {
            isShortsPage = isShorts
        }
        mainWebView?.evaluateJavaScript(
            "document.documentElement.classList.toggle('pine-shorts-page', \(isShorts ? "true" : "false"));",
            completionHandler: nil
        )
        guard let scrollView = mainWebView?.scrollView else { return }
        if isShorts {
            finishRefreshing()
            if scrollView.refreshControl != nil {
                scrollView.refreshControl = nil
            }
            scrollView.alwaysBounceVertical = false
            scrollView.bounces = false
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
        let path = url.path.lowercased()
        return path == "/shorts" || path.hasPrefix("/shorts/")
    }

    nonisolated static func isWatchURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        let path = url.path.lowercased()
        return path == "/watch" && (url.query?.lowercased().contains("v=") == true)
    }

    // MARK: - Playback Speed, Sleep Timer & Resume Watch

    func setPlaybackRate(_ rate: Double) {
        let clamped = Self.supportedPlaybackRates.contains(rate) ? rate : 1.0
        playbackRate = clamped
        UserDefaults.standard.set(clamped, forKey: Keys.playbackRate)
        mainWebView?.evaluateJavaScript(
            "window.__pineYT && window.__pineYT.setPlaybackRate && window.__pineYT.setPlaybackRate(\(clamped));",
            completionHandler: nil
        )
        PineHaptics.light()
        showPiPHint("Tốc độ phát: \(formattedPlaybackRate)")
        updateNowPlayingInfo(force: true)
    }

    func setSleepTimerMinutes(_ minutes: Int) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepAtEndOfCurrentVideo = false

        guard minutes > 0 else {
            sleepTimerLabel = nil
            showPiPHint("Đã tắt hẹn giờ ngủ")
            return
        }

        PineHaptics.light()
        sleepTimerLabel = "\(minutes)p"
        showPiPHint("Sẽ tạm dừng sau \(minutes) phút")
        sleepTimerTask = Task { @MainActor [weak self] in
            var remaining = minutes * 60
            while !Task.isCancelled && remaining > 0 {
                let step = min(15, remaining)
                try? await Task.sleep(nanoseconds: UInt64(step) * 1_000_000_000)
                if Task.isCancelled { return }
                remaining -= step
                if remaining > 0 {
                    let minsLeft = max(1, Int(ceil(Double(remaining) / 60.0)))
                    self?.sleepTimerLabel = "\(minsLeft)p"
                }
            }
            guard !Task.isCancelled, let self else { return }
            self.sleepTimerLabel = nil
            self.pause()
            self.showPiPHint("Đã tạm dừng theo hẹn giờ tắt ngủ.")
        }
    }

    func setSleepAtEndOfVideo() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepAtEndOfCurrentVideo = true
        sleepTimerLabel = "Hết video"
        PineHaptics.light()
        showPiPHint("Sẽ tạm dừng khi hết video hiện tại")
    }

    func cancelSleepTimer() {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        sleepAtEndOfCurrentVideo = false
        sleepTimerLabel = nil
    }

    fileprivate func persistResumePointIfNeeded(force: Bool = false) {
        guard Self.isWatchURL(currentURL), currentTime >= 5 else { return }
        if duration > 0 && currentTime >= duration - 10 {
            clearSavedResume()
            return
        }
        let now = Date().timeIntervalSinceReferenceDate
        if !force && now - lastResumePersist < 5.0 { return }
        lastResumePersist = now

        let defaults = UserDefaults.standard
        defaults.set(currentURL.absoluteString, forKey: Keys.resumeURL)
        let title = currentVideoTitle.isEmpty ? pageTitle : currentVideoTitle
        defaults.set(title, forKey: Keys.resumeTitle)
        defaults.set(currentTime, forKey: Keys.resumeSeconds)
        if savedResumeTitle != title { savedResumeTitle = title }
        savedResumeSeconds = currentTime
    }

    func resumeLastWatch() {
        guard let urlStr = UserDefaults.standard.string(forKey: Keys.resumeURL),
              let url = URL(string: urlStr) else {
            return
        }
        PineHaptics.light()
        pendingRestoreSeekSeconds = savedResumeSeconds >= 5 ? savedResumeSeconds : nil
        load(url: url)
    }

    func dismissResumeCandidate() {
        clearSavedResume()
    }

    private func clearSavedResume() {
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Keys.resumeURL)
        defaults.removeObject(forKey: Keys.resumeTitle)
        defaults.removeObject(forKey: Keys.resumeSeconds)
        savedResumeTitle = nil
        savedResumeSeconds = 0
    }

    fileprivate func handleVideoEnded() {
        persistResumePointIfNeeded(force: true)
        if sleepAtEndOfCurrentVideo {
            sleepAtEndOfCurrentVideo = false
            sleepTimerLabel = nil
            pause()
            showPiPHint("Đã tạm dừng khi kết thúc video.")
        }
    }

    fileprivate func applyPendingSeekAndRateIfNeeded() {
        mainWebView?.evaluateJavaScript(
            "window.__pineYT && window.__pineYT.setPlaybackRate && window.__pineYT.setPlaybackRate(\(playbackRate));",
            completionHandler: nil
        )
        if let seekSec = pendingRestoreSeekSeconds, seekSec >= 1 {
            pendingRestoreSeekSeconds = nil
            let clamped = max(0, seekSec)
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 650_000_000)
                self?.seekTo(clamped)
            }
        }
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
        persistResumePointIfNeeded(force: true)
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
            try? await Task.sleep(nanoseconds: 4_000_000_000)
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

    // MARK: - Auth Cookie Detection & Sign Out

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
                    self.youtubeAccountName = nil
                    self.youtubeAccountHandle = nil
                    self.youtubeAccountAvatarURL = nil
                    let defaults = UserDefaults.standard
                    defaults.removeObject(forKey: Keys.accountName)
                    defaults.removeObject(forKey: Keys.accountHandle)
                    defaults.removeObject(forKey: Keys.accountAvatar)
                }
            }
        }
    }

    func signOutYouTubeWeb() async {
        // Note: clears shared google.com / youtube.com web cookies inside WKWebsiteDataStore.default().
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
        youtubeAccountName = nil
        youtubeAccountHandle = nil
        youtubeAccountAvatarURL = nil
        let defaults = UserDefaults.standard
        defaults.removeObject(forKey: Keys.accountName)
        defaults.removeObject(forKey: Keys.accountHandle)
        defaults.removeObject(forKey: Keys.accountAvatar)
        load(url: Self.homeURL)
    }

    // MARK: - App Lifecycle, Interruption & Audio Route Handlers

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

        let routeToken = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                self?.handleAudioRouteChange(reasonRaw: reasonRaw)
            }
        }

        lifecycleBag.observers = [bgToken, fgToken, intToken, routeToken]
    }

    private func handleDidEnterBackground() {
        persistResumePointIfNeeded(force: true)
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

    private func handleAudioRouteChange(reasonRaw: UInt?) {
        guard let reasonRaw,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else {
            return
        }
        if reason == .oldDeviceUnavailable && isPlaying {
            pause()
            showPiPHint("Đã tạm dừng khi ngắt kết nối tai nghe.")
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
                let liveURL = self.webView?.url ?? ctrl.currentURL
                if YouTubeWebSessionController.isShortsURL(liveURL) || ctrl.isShortsPage {
                    ctrl.updateShortsRefreshMode(for: liveURL)
                    ctrl.finishRefreshing()
                    return
                }
                PineHaptics.light()
                ctrl.reloadCurrentPage(fromPullToRefresh: true)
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

                    let now = Date().timeIntervalSinceReferenceDate
                    if !playing && !ctrl.userRequestedPause && now < ctrl.backgroundKeepAliveUntil {
                        ctrl.activatePlaybackSession()
                        ctrl.mainWebView?.evaluateJavaScript(
                            "window.__pineYT && window.__pineYT.keepAlive && window.__pineYT.keepAlive();",
                            completionHandler: nil
                        )
                    } else if ctrl.isPlaying != playing {
                        ctrl.isPlaying = playing
                    }
                    if playing {
                        ctrl.activatePlaybackSession()
                    }
                    if cur.isFinite && cur >= 0 { ctrl.currentTime = cur }
                    if dur.isFinite && dur >= 0 { ctrl.duration = dur }
                    if rate.isFinite && rate > 0 && abs(ctrl.playbackRate - rate) > 0.01 {
                        if YouTubeWebSessionController.supportedPlaybackRates.contains(rate) {
                            ctrl.playbackRate = rate
                        }
                    }
                    if ctrl.isPiPActive != pipActive { ctrl.isPiPActive = pipActive }
                    if pipSupported && !ctrl.canStartPiP { ctrl.canStartPiP = true }
                    if !title.isEmpty && ctrl.currentVideoTitle != title { ctrl.currentVideoTitle = title }
                    if !channel.isEmpty && ctrl.currentChannelName != channel { ctrl.currentChannelName = channel }
                    ctrl.persistResumePointIfNeeded(force: false)
                    ctrl.updateNowPlayingInfo(force: false)

                case "videoEnded":
                    ctrl.handleVideoEnded()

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

                case "playbackDiag":
                    let kind = payload["kind"] as? String ?? "?"
                    let ready = (payload["readyState"] as? NSNumber)?.intValue ?? -1
                    let network = (payload["networkState"] as? NSNumber)?.intValue ?? -1
                    DiagnosticLogger.shared.log("Trình phát: \(kind) readyState=\(ready) networkState=\(network)")

                case "verifiedAccount":
                    let name = payload["name"] as? String
                    let handle = payload["handle"] as? String
                    let avatarURL = payload["avatarURL"] as? String
                    ctrl.applyVerifiedAccount(name: name, handle: handle, avatarURL: avatarURL)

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
                        ctrl.applyPendingSeekAndRateIfNeeded()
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

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard webView === self.webView else { return }
            Task { @MainActor [weak self] in
                guard let self, let ctrl = self.controller else { return }
                let now = Date().timeIntervalSinceReferenceDate
                ctrl.webContentRetryTimestamps.removeAll { now - $0 > 30.0 }
                DiagnosticLogger.shared.log("Tiến trình trang web bị hệ thống đóng")
                guard ctrl.webContentRetryTimestamps.isEmpty else {
                    ctrl.loadErrorMessage = "Trình phát vừa bị hệ thống tạm đóng. Chạm Tải lại để tiếp tục."
                    return
                }
                ctrl.webContentRetryTimestamps.append(now)
                if ctrl.currentTime >= 3 {
                    ctrl.pendingRestoreSeekSeconds = ctrl.currentTime
                }
                let recoveryURL = ctrl.lastValidURL
                ctrl.load(url: recoveryURL, applyLanguage: false)
            }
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
                DiagnosticLogger.shared.log("Tải trang lỗi: mã \(nsErr.code)")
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
            popup.backgroundColor = YouTubeSharedWebScripts.backgroundColor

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

    // Core OLED dark + native YouTube mobile chrome hiding + static ad removal + Shorts callout lock.
    // Injected idempotently atDocumentStart to reduce flashes and double-bar artifacts.
    private static let coreStartCSSScript = """
    (function () {
      try {
        var styleId = 'pine-yt-core-css';
        if (document.getElementById(styleId)) return;

        var css = [
          'html, body, ytm-app { background: #0F0F0F !important; color-scheme: dark !important; }',
          'ytm-mobile-topbar-renderer, ytm-pivot-bar-renderer,',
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
          '}',
          'html[data-pine-hide-playables="1"] ytm-rich-section-renderer:has(a[href*="/playables"]),',
          'html[data-pine-hide-playables="1"] ytm-rich-item-renderer:has(a[href*="/playables"]) {',
          '  display: none !important;',
          '}',
          'html[data-pine-hide-paid="1"] [data-pine-paid-label],',
          'html[data-pine-hide-paid="1"] .ytp-paid-content-overlay,',
          'html[data-pine-hide-paid="1"] ytm-paid-content-overlay-renderer {',
          '  display: none !important;',
          '}',
          'html:not(.pine-shorts-page) ytm-app { padding-bottom: 84px !important; }',
          'ytm-reel-player-header-renderer, ytm-reel-player-overlay-renderer,',
          '.reel-player-overlay-main-content, .reel-player-header-renderer,',
          '.ytmReelPlayerOverlayRendererTitle, .ytShortsVideoTitleViewHost {',
          '  user-select: none !important;',
          '  -webkit-user-select: none !important;',
          '  -webkit-touch-callout: none !important;',
          '}'
        ].join('\\n');

        var attach = function () {
          if (document.getElementById(styleId)) return;
          var s = document.createElement('style');
          s.id = styleId;
          s.textContent = css;
          (document.head || document.documentElement).appendChild(s);
        };
        attach();
        if (!document.head && document.addEventListener) {
          var orig = window.__pineOrigDocAddEventListener || document.addEventListener;
          orig.call(document, 'DOMContentLoaded', attach, { once: true });
        }
        var p = String(location.pathname || '').toLowerCase();
        if (p === '/shorts' || p.indexOf('/shorts/') === 0) {
          document.documentElement.classList.add('pine-shorts-page');
        }
      } catch (e) {}
    })();
    """

    private static let mediaAndAdBlockScript = """
    (function () {
      try {
        if (window.__pineYTWebInstalled) return;
        window.__pineYTWebInstalled = true;

        var origWinAdd = window.__pineOrigWinAddEventListener || window.addEventListener;
        var origDocAdd = window.__pineOrigDocAddEventListener || document.addEventListener;

        function notify(payload) {
          try {
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pineYTWeb) {
              window.webkit.messageHandlers.pineYTWeb.postMessage(payload);
            }
          } catch (e) {}
        }

        function isShortsPath(pathname) {
          var p = String(pathname || '').toLowerCase();
          return p === '/shorts' || p.indexOf('/shorts/') === 0;
        }

        function isValidAccountText(raw) {
          var t = String(raw || '').replace(/\\u00a0/g, ' ').replace(/\\s+/g, ' ').trim();
          if (!t || t.length > 80) return '';
          var low = t.toLowerCase();
          var bad = ['subscribe', 'unsubscribe', 'subscribed', 'đăng ký', 'đã đăng ký', 'hủy đăng ký', 'theo dõi', 'đang theo dõi', 'bỏ theo dõi'];
          for (var i = 0; i < bad.length; i++) {
            if (low.indexOf(bad[i]) === 0) return '';
          }
          if (low.indexOf('subscribe to ') !== -1 || low.indexOf('đăng ký kênh ') !== -1) return '';
          return t;
        }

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
        var pinePreferredRate = 1.0;
        var pineLastTimeEmit = 0;
        var pineAdTimer = null;
        var pineLastAcctKey = '';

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

        function readPlaybackMeta() {
          var titleEl = document.querySelector('h2.slim-video-information-title, .slim-video-information-title, ytm-slim-video-metadata-section-renderer h2, #title h1');
          var chanEl = document.querySelector('.slim-owner-channel-name, ytm-slim-owner-renderer .YtmSlimOwnerChannelName, #channel-name');
          var rawTitle = titleEl ? (titleEl.innerText || titleEl.textContent || '') : (document.title || '');
          rawTitle = rawTitle.replace(/\\s*-\\s*YouTube$/i, '').trim();
          var rawChan = chanEl ? (chanEl.innerText || chanEl.textContent || '').trim() : '';
          return { title: rawTitle, channel: rawChan };
        }

        function findActiveAccountHeaderInObject(root, depth, state) {
          if (!root || typeof root !== 'object' || depth > 8 || state.visited > 260) return null;
          state.visited += 1;
          if (root.activeAccountHeaderRenderer && typeof root.activeAccountHeaderRenderer === 'object') {
            return root.activeAccountHeaderRenderer;
          }
          var keys = Array.isArray(root) ? null : Object.keys(root);
          var len = keys ? keys.length : root.length;
          for (var i = 0; i < len && i < 40; i++) {
            var val = keys ? root[keys[i]] : root[i];
            if (val && typeof val === 'object') {
              var found = findActiveAccountHeaderInObject(val, depth + 1, state);
              if (found) return found;
            }
          }
          return null;
        }

        function textOfRun(node) {
          if (!node) return '';
          if (typeof node.simpleText === 'string') return node.simpleText;
          if (Array.isArray(node.runs) && node.runs.length && typeof node.runs[0].text === 'string') return node.runs[0].text;
          return '';
        }

        function emitVerifiedAccount(name, handle, avatarURL) {
          var cleanName = isValidAccountText(name);
          var cleanHandle = isValidAccountText(handle);
          var cleanAvatar = (avatarURL && /^https?:\\/\\//i.test(avatarURL)) ? avatarURL : '';
          if (!cleanName && !cleanHandle && !cleanAvatar) return;
          var key = cleanName + '|' + cleanHandle + '|' + cleanAvatar;
          if (key === pineLastAcctKey) return;
          pineLastAcctKey = key;
          notify({
            event: 'verifiedAccount',
            name: cleanName,
            handle: cleanHandle,
            avatarURL: cleanAvatar
          });
        }

        function extractSignedInAccount() {
          try {
            // 1. Verified account header from ytInitialData only (never Subscribe/owner nodes).
            if (window.ytInitialData && typeof window.ytInitialData === 'object') {
              var hdr = findActiveAccountHeaderInObject(window.ytInitialData, 0, { visited: 0 });
              if (hdr) {
                var thumbs = hdr.accountPhoto && Array.isArray(hdr.accountPhoto.thumbnails) ? hdr.accountPhoto.thumbnails : [];
                var bestThumb = thumbs.length ? (thumbs[thumbs.length - 1].url || '') : '';
                emitVerifiedAccount(textOfRun(hdr.accountName), textOfRun(hdr.channelHandle), bestThumb);
                return;
              }
            }

            // 2. Verified account-menu or /feed/you profile header containers only.
            var acctRoot = document.querySelector(
              'ytm-active-account-header-renderer, ytd-active-account-header-renderer, ytm-account-item-renderer[is-selected], ytm-profile-page-header-renderer'
            );
            if (!acctRoot) {
              var path = String(location.pathname || '').toLowerCase();
              if (path === '/feed/you' || path === '/feed/library') {
                acctRoot = document.querySelector('ytm-page-header-renderer, .page-header-view-model-wiz');
              }
            }
            if (!acctRoot) return;
            if (acctRoot.closest && acctRoot.closest('ytm-subscribe-button-renderer, ytm-reel-player-header-renderer, ytm-slim-owner-renderer')) {
              return;
            }
            var nameEl = acctRoot.querySelector('#account-name, .account-name, h1, .profile-title, [role="heading"]');
            var handleEl = acctRoot.querySelector('#channel-handle, .channel-handle, .account-handle, [href^="/@"]');
            var imgEl = acctRoot.querySelector('img[src*="yt3."], img[src*="googleusercontent.com"], img.profile-icon-img');
            var rawName = nameEl ? (nameEl.innerText || nameEl.textContent || '') : '';
            var rawHandle = handleEl ? (handleEl.innerText || handleEl.textContent || '') : '';
            var avatarSrc = imgEl ? (imgEl.getAttribute('src') || '') : '';
            emitVerifiedAccount(rawName, rawHandle, avatarSrc);
          } catch (e) {}
        }

        function stopAdTimer() {
          if (pineAdTimer) {
            clearInterval(pineAdTimer);
            pineAdTimer = null;
          }
        }

        function trySkipVideoAds() {
          try {
            var player = document.querySelector('.html5-video-player');
            var isAd = player && (player.classList.contains('ad-showing') || player.classList.contains('ad-interrupting'));
            var v = findActiveVideo();
            var skipOff = window.__pineOptions && window.__pineOptions.autoSkipAds === false;
            var bypassed = window.__pineAdBypassKey && window.__pineVideoKey && window.__pineAdBypassKey === window.__pineVideoKey();
            // Chỉ can thiệp khi chính trình phát báo đang có quảng cáo và video nằm trong trình phát đó.
            if (isAd && (skipOff || bypassed || (v && !player.contains(v)))) isAd = false;
            if (isAd) {
              var skipSelectors = [
                '.ytp-ad-skip-button',
                '.ytp-ad-skip-button-modern',
                '.ytp-skip-ad-button',
                '.ytp-ad-skip-button-container button'
              ];
              for (var s = 0; s < skipSelectors.length; s++) {
                var btn = document.querySelector(skipSelectors[s]);
                if (btn && typeof btn.click === 'function') {
                  btn.click();
                }
              }
              if (v && isFinite(v.duration) && v.duration > 0.3 && v.duration < 180 && v.readyState >= 2) {
                if (pineLastMutedState === null) pineLastMutedState = v.muted;
                v.muted = true;
                pineAdGuardMutedByUs = true;
                if (v.currentTime < v.duration - 0.2) {
                  v.currentTime = Math.max(0, v.duration - 0.12);
                }
              }
              if (!pineAdTimer) {
                pineAdTimer = setInterval(trySkipVideoAds, 450);
              }
            } else {
              if (pineAdGuardMutedByUs && v) {
                v.muted = Boolean(pineLastMutedState);
                pineAdGuardMutedByUs = false;
                pineLastMutedState = null;
              }
              stopAdTimer();
            }
          } catch (e) {
            stopAdTimer();
          }
        }

        function emitMediaState(v) {
          if (!v) return;
          var meta = readPlaybackMeta();
          notify({
            event: 'mediaState',
            playing: !v.paused && !v.ended,
            currentTime: Number(v.currentTime || 0),
            duration: isFinite(v.duration) ? Number(v.duration || 0) : 0,
            rate: Number(v.playbackRate || 1),
            pipActive: v.webkitPresentationMode === 'picture-in-picture',
            pipSupported: typeof v.webkitSetPresentationMode === 'function',
            title: meta.title,
            channel: meta.channel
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
              v.addEventListener('loadedmetadata', function () {
                if (pinePreferredRate && Math.abs(Number(v.playbackRate || 1) - pinePreferredRate) > 0.01) {
                  try { v.playbackRate = pinePreferredRate; } catch (e) {}
                }
                emitMediaState(v);
              }, false);
              ['play', 'pause', 'durationchange', 'ratechange'].forEach(function (evName) {
                v.addEventListener(evName, function () {
                  if (evName === 'play') trySkipVideoAds();
                  emitMediaState(v);
                }, false);
              });
              v.addEventListener('ended', function () {
                emitMediaState(v);
                notify({ event: 'videoEnded' });
              }, false);
              v.addEventListener('timeupdate', function () {
                var now = Date.now();
                if (now - pineLastTimeEmit < 750) return;
                pineLastTimeEmit = now;
                trySkipVideoAds();
                emitMediaState(v);
              }, false);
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
            trySkipVideoAds();
            emitMediaState(e.target);
          }
        }, true);

        // Scoped MutationObserver: inspects only addedNodes with ~200ms debounce and cleans up on pagehide.
        function hidePromoInsideNode(root) {
          if (!root || root.nodeType !== 1) return;
          var tag = (root.tagName || '').toLowerCase();
          if (tag === 'ytm-mealbar-promo-renderer' || tag === 'ytm-app-banner-renderer') {
            root.style.setProperty('display', 'none', 'important');
            return;
          }
          if (tag === 'ytm-active-account-header-renderer' || tag === 'ytd-active-account-header-renderer' || tag === 'ytm-profile-page-header-renderer') {
            extractSignedInAccount();
          }
          if (root.matches && root.matches('a, button')) {
            var selfTxt = (root.innerText || '').trim().toLowerCase();
            if (selfTxt === 'mở ứng dụng' || selfTxt === 'open app' || selfTxt === 'dùng ứng dụng' || selfTxt === 'mở trong youtube' || selfTxt === 'dùng thử miễn phí') {
              var boxSelf = root.closest('ytm-mealbar-promo-renderer, ytm-app-banner-renderer, [class*="banner"], [class*="promo"]') || root;
              boxSelf.style.setProperty('display', 'none', 'important');
            }
          }
          if (root.querySelectorAll) {
            var promos = root.querySelectorAll('ytm-mealbar-promo-renderer, ytm-app-banner-renderer');
            for (var p = 0; p < promos.length; p++) {
              promos[p].style.setProperty('display', 'none', 'important');
            }
          }
          if (tag === 'video') {
            hookVideo(root);
          } else if (root.querySelector) {
            var vid = root.querySelector('video');
            if (vid) hookVideo(vid);
          }
        }

        var pendingNodes = [];
        var flushTimer = null;
        var flushAddedNodes = function () {
          flushTimer = null;
          var batch = pendingNodes.splice(0, 60);
          for (var i = 0; i < batch.length; i++) {
            hidePromoInsideNode(batch[i]);
          }
          if (pendingNodes.length > 0) {
            flushTimer = setTimeout(flushAddedNodes, 200);
          }
        };

        var domObserver = null;
        var startObserver = function () {
          if (domObserver || typeof MutationObserver === 'undefined' || !document.documentElement) return;
          domObserver = new MutationObserver(function (mutations) {
            for (var m = 0; m < mutations.length; m++) {
              var added = mutations[m].addedNodes;
              if (!added || !added.length) continue;
              for (var n = 0; n < added.length; n++) {
                if (added[n] && added[n].nodeType === 1) {
                  pendingNodes.push(added[n]);
                }
              }
            }
            if (pendingNodes.length && !flushTimer) {
              flushTimer = setTimeout(flushAddedNodes, 200);
            }
          });
          domObserver.observe(document.documentElement, { childList: true, subtree: true });
        };
        startObserver();

        origWinAdd.call(window, 'pagehide', function () {
          stopAdTimer();
          if (flushTimer) {
            clearTimeout(flushTimer);
            flushTimer = null;
          }
          if (domObserver) {
            domObserver.disconnect();
            domObserver = null;
          }
        }, false);

        origWinAdd.call(window, 'pageshow', function (evt) {
          if (evt && evt.persisted) {
            startObserver();
            scanMedia();
          }
        }, false);

        origDocAdd.call(document, 'DOMContentLoaded', function () {
          startObserver();
          scanMedia();
          extractSignedInAccount();
        }, { once: true });

        if (!window.__pineHistoryPatched) {
          window.__pineHistoryPatched = true;
          var notifyUrlChange = function () {
            var shorts = isShortsPath(location.pathname);
            document.documentElement.classList.toggle('pine-shorts-page', shorts);
            notify({
              event: 'urlChange',
              url: String(location.href || ''),
              isShorts: shorts
            });
            setTimeout(extractSignedInAccount, 350);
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
            setTimeout(scanMedia, 250);
          }, false);
        }

        origWinAdd.call(window, 'message', function (evt) {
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
          setPlaybackRate: function (rate) {
            var num = Number(rate || 1);
            if (!isFinite(num) || num <= 0) return;
            pinePreferredRate = num;
            var v = findActiveVideo();
            if (v) {
              try { v.playbackRate = num; } catch (e) {}
            }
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
            stopAdTimer();
          }
        };
      } catch (e) {}
    })();
    """

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.controller = controller
        return coordinator
    }

    /// Đầu trang: nền tối và phần lõi. Cuối trang: dọn giao diện phụ.
    static func installUserScripts(on content: WKUserContentController, optionsScript: String) {
        content.removeAllUserScripts()
        let scripts: [(source: String, time: WKUserScriptInjectionTime, mainFrameOnly: Bool)] = [
            (YouTubeSharedWebScripts.backgroundAudioUnblockJS, .atDocumentStart, false),
            (optionsScript, .atDocumentStart, false),
            (coreStartCSSScript, .atDocumentStart, true),
            (YouTubeSharedWebScripts.playbackWatchdogJS, .atDocumentStart, false),
            (mediaAndAdBlockScript, .atDocumentStart, false),
            (YouTubeSharedWebScripts.feedCleanupJS, .atDocumentEnd, true),
        ]
        for script in scripts {
            content.addUserScript(
                WKUserScript(
                    source: script.source,
                    injectionTime: script.time,
                    forMainFrameOnly: script.mainFrameOnly
                )
            )
        }
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = WKWebsiteDataStore.default()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

        Self.installUserScripts(
            on: config.userContentController,
            optionsScript: controller.contentOptionsScript
        )
        config.userContentController.add(YouTubeWebWeakHandler(delegate: context.coordinator), name: "pineYTWeb")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.customUserAgent = YouTubeWebSessionController.mobileSafariUserAgent
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = YouTubeSharedWebScripts.backgroundColor
        webView.underPageBackgroundColor = YouTubeSharedWebScripts.backgroundColor
        webView.scrollView.backgroundColor = YouTubeSharedWebScripts.backgroundColor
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

        let initialURL = controller.localizedYouTubeURL(YouTubeWebSessionController.homeURL)
        let coordinator = context.coordinator
        let loadInitialPage: @MainActor () -> Void = { [weak webView] in
            guard !coordinator.hasLoadedInitialURL else { return }
            coordinator.hasLoadedInitialURL = true
            webView?.load(URLRequest(url: initialURL))
        }
        YouTubeSharedWebScripts.loadAdBlockRuleList { [weak webView] ruleList in
            if let ruleList {
                webView?.configuration.userContentController.add(ruleList)
            }
            loadInitialPage()
        }
        // Không để bộ luật giữ chân lần mở đầu tiên quá 1 giây.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            loadInitialPage()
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
    @Binding var showSearchOverlay: Bool
    @Binding var showSettingsSheet: Bool
    @Binding var showAssistantSheet: Bool

    var body: some View {
        ZStack(alignment: .top) {
            PineTheme.bg.ignoresSafeArea(edges: .bottom)

            VStack(spacing: 0) {
                if !webController.isShortsPage {
                    contextualTopBar
                    Divider().overlay(PineTheme.divider)
                }

                ZStack {
                    PineTheme.bg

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

            if webController.isShortsPage {
                shortsFloatingOverlayBar
            }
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

    @ViewBuilder
    private var contextualTopBar: some View {
        if webController.isHomeFeedPage {
            homeTopBar
        } else {
            subpageTopBar
        }
    }

    private var homeTopBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(PineTheme.crimson)
                Text("PinePlay")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                Button {
                    PineHaptics.light()
                    showSearchOverlay = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Tìm kiếm")

                Button {
                    PineHaptics.light()
                    showAssistantSheet = true
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Trợ lý")

                shieldQuickMenu
            }
            .fixedSize()
            .layoutPriority(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(PineTheme.bg)
    }

    private var subpageTopBar: some View {
        HStack(spacing: 6) {
            Button {
                webController.goBack()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 34)
            }
            .accessibilityLabel("Quay lại")

            Menu {
                contentFilterMenuSection
                playbackSpeedMenuSection
                sleepTimerMenuSection
                Divider()
                Button {
                    showSettingsSheet = true
                } label: {
                    Label("Chặn quảng cáo & Cài đặt", systemImage: "checkmark.shield")
                }
            } label: {
                HStack(spacing: 6) {
                    Text(webController.pageTitle.isEmpty ? "YouTube" : webController.pageTitle)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let sleep = webController.sleepTimerLabel {
                        Text(sleep)
                            .font(.caption2.bold())
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(PineTheme.lavenderButton, in: Capsule())
                    }
                    Spacer(minLength: 0)
                }
                .padding(.trailing, 8)
            }
            .layoutPriority(0)

            HStack(spacing: 2) {
                Button {
                    PineHaptics.light()
                    webController.togglePictureInPicture()
                } label: {
                    Image(systemName: webController.isPiPActive ? "pip.exit" : "pip.enter")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(webController.isPiPActive ? PineTheme.lavenderButton : .white)
                        .frame(width: 34, height: 34)
                }
                .accessibilityLabel("Cửa sổ nổi")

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
            .fixedSize()
            .layoutPriority(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(PineTheme.bg)
    }

    private var shortsFloatingOverlayBar: some View {
        HStack(spacing: 10) {
            Button {
                webController.goHome()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.black.opacity(0.45), in: Circle())
            }
            .accessibilityLabel("Thoát Shorts")

            Spacer()

            HStack(spacing: 8) {
                Button {
                    PineHaptics.light()
                    showSearchOverlay = true
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
                .accessibilityLabel("Tìm kiếm")

                Button {
                    PineHaptics.light()
                    webController.togglePictureInPicture()
                } label: {
                    Image(systemName: webController.isPiPActive ? "pip.exit" : "pip.enter")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(webController.isPiPActive ? PineTheme.lavenderButton : .white)
                        .frame(width: 36, height: 36)
                        .background(Color.black.opacity(0.45), in: Circle())
                }
                .accessibilityLabel("Cửa sổ nổi")
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
    }

    private var shieldQuickMenu: some View {
        Menu {
            Section("Chặn quảng cáo đang bật") {
                Button {
                    webController.reloadCurrentPage()
                } label: {
                    Label("Tải lại trang", systemImage: "arrow.clockwise")
                }

                Button {
                    webController.togglePictureInPicture()
                } label: {
                    Label("Cửa sổ nổi", systemImage: "pip.enter")
                }
            }

            contentFilterMenuSection

            if webController.hasResumeCandidate {
                Section("Xem tiếp") {
                    Button {
                        webController.resumeLastWatch()
                    } label: {
                        Label(
                            "Tiếp tục: \(webController.savedResumeTitle ?? "Video gần nhất")",
                            systemImage: "play.circle"
                        )
                    }
                    Button("Bỏ qua", role: .destructive) {
                        webController.dismissResumeCandidate()
                    }
                }
            }

            playbackSpeedMenuSection
            sleepTimerMenuSection

            Divider()

            Button {
                showSettingsSheet = true
            } label: {
                Label("Cài đặt chặn quảng cáo", systemImage: "shield.checkered")
            }
        } label: {
            Image(systemName: "checkmark.shield")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(PineTheme.emerald)
                .frame(width: 34, height: 34)
        }
        .accessibilityLabel("Chặn quảng cáo & Tiện ích")
    }

    private var contentFilterMenuSection: some View {
        Section("Bộ lọc nội dung") {
            Toggle("Ẩn mục Chơi game", isOn: Binding(
                get: { webController.hidePlayables },
                set: { webController.setHidePlayables($0) }
            ))
            Toggle("Ẩn nhãn quảng cáo trả phí", isOn: Binding(
                get: { webController.hidePaidPromotion },
                set: { webController.setHidePaidPromotion($0) }
            ))
            Toggle("Tự bỏ qua quảng cáo lọt lưới", isOn: Binding(
                get: { webController.autoSkipAds },
                set: { webController.setAutoSkipAds($0) }
            ))
        }
    }

    private var playbackSpeedMenuSection: some View {
        Menu {
            ForEach(YouTubeWebSessionController.supportedPlaybackRates, id: \.self) { rate in
                let label = rate == Double(Int(rate))
                    ? String(format: "%.0fx", rate)
                    : String(format: "%.2gx", rate)
                Button {
                    webController.setPlaybackRate(rate)
                } label: {
                    if abs(webController.playbackRate - rate) < 0.01 {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        } label: {
            Label("Tốc độ phát (\(webController.formattedPlaybackRate))", systemImage: "gauge.with.dots.needle.67percent")
        }
    }

    private var sleepTimerMenuSection: some View {
        Menu {
            Button("Tắt hẹn giờ") {
                webController.setSleepTimerMinutes(0)
            }
            Button("15 phút") {
                webController.setSleepTimerMinutes(15)
            }
            Button("30 phút") {
                webController.setSleepTimerMinutes(30)
            }
            Button("60 phút") {
                webController.setSleepTimerMinutes(60)
            }
            Button("Hết video hiện tại") {
                webController.setSleepAtEndOfVideo()
            }
        } label: {
            if let sleep = webController.sleepTimerLabel {
                Label("Hẹn giờ tắt ngủ (\(sleep))", systemImage: "moon.zzz.fill")
            } else {
                Label("Hẹn giờ tắt ngủ", systemImage: "moon.zzz")
            }
        }
    }
}
