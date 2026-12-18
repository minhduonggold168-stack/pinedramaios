import AVFoundation
import AVKit
import Foundation
import MediaPlayer
import SwiftUI
import UIKit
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

enum YouTubePlaybackEngine: String, Equatable, Sendable {
    case resolving
    case nativeAVPlayer
    case webViewFallback
}

private final class PlayerLifecycleBag: @unchecked Sendable {
    var observers: [NSObjectProtocol] = []
    weak var avPlayer: AVPlayer?
    var timeObserverToken: Any?

    deinit {
        for token in observers {
            NotificationCenter.default.removeObserver(token)
        }
        observers.removeAll()
        if let timeObserverToken, let avPlayer {
            avPlayer.removeTimeObserver(timeObserverToken)
        }
        timeObserverToken = nil
    }
}

@MainActor
final class YouTubePlayerController: ObservableObject {
    static let supportedRates: [Double] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    let avPlayer: AVPlayer
    weak var playerLayer: AVPlayerLayer?
    weak var pipController: AVPictureInPictureController?
    weak var webView: WKWebView?

    @Published var engine: YouTubePlaybackEngine = .resolving
    @Published var currentVideoID: String = ""
    @Published var isPlayerReady: Bool = false
    @Published var isPlaying: Bool = false
    @Published var isBuffering: Bool = false
    @Published var isMuted: Bool = false
    @Published var isPiPActive: Bool = false
    @Published var canStartPiP: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var playbackRate: Double = 1.0
    @Published var isSeeking: Bool = false
    @Published var playerErrorMessage: String?
    @Published var pipHintMessage: String? = nil
    @Published var streamSourceLabel: String = ""

    var onVideoEnded: (() -> Void)?
    var onNextTrack: (() -> Void)?
    var onPreviousTrack: (() -> Void)?
    var onRestoreFromPiP: (() -> Void)?
    var canGoNext: Bool = false
    var canGoPrevious: Bool = false

    fileprivate var userRequestedPause = false
    fileprivate var backgroundKeepAliveUntil: TimeInterval = 0
    fileprivate var seekGuardUntil: TimeInterval = 0
    fileprivate var resumeSecondsForWebFallback: Double = 0
    fileprivate var deferredDetachTask: Task<Void, Never>?

    private let lifecycleBag = PlayerLifecycleBag()
    private var audioSessionConfigured = false
    private var activeVideoTitle: String = ""
    private var activeChannelTitle: String = ""
    private var activeArtwork: MPMediaItemArtwork?
    private var artworkTask: Task<Void, Never>?
    private var resolveTask: Task<Void, Never>?
    private var pipHintDismissTask: Task<Void, Never>?
    private var webBackgroundedWithoutPiP = false
    private var didShowAutoPiPHintForVideoID = ""
    private var activeVaultOrigin: URL?
    private var loadGeneration: Int = 0
    private var lastNowPlayingSync: TimeInterval = 0
    private var itemStatusObserver: NSKeyValueObservation?
    private var timeControlObserver: NSKeyValueObservation?
    private var itemEndObserver: NSObjectProtocol?
    private var itemFailedObserver: NSObjectProtocol?
    private var didDetachLayerForBackground = false
    private var wasPlayingBeforeInterruption = false

    init() {
        let player = AVPlayer()
        player.allowsExternalPlayback = true
        player.preventsDisplaySleepDuringVideoPlayback = true
        player.automaticallyWaitsToMinimizeStalling = true
        self.avPlayer = player
        self.lifecycleBag.avPlayer = player
        _ = VaultPlaybackManager.shared
        installPeriodicTimeObserver()
        installAppLifecycleObservers()
    }

    func setActiveMetadata(title: String, channel: String, thumbnailURL: String? = nil) {
        activeVideoTitle = title
        activeChannelTitle = channel
        updateNowPlayingInfo(force: true)

        artworkTask?.cancel()
        activeArtwork = nil
        guard let thumbnailURL,
              let url = URL(string: thumbnailURL),
              url.scheme?.lowercased() == "https" else {
            return
        }
        artworkTask = Task { [weak self] in
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                guard !Task.isCancelled, let self, let image = UIImage(data: data) else { return }
                let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                self.activeArtwork = artwork
                self.updateNowPlayingInfo(force: true)
            } catch {
                // Keep text metadata cleanly without failing playback.
            }
        }
    }

    func clearNowPlaying() {
        activeVideoTitle = ""
        activeChannelTitle = ""
        activeArtwork = nil
        artworkTask?.cancel()
        if VaultPlaybackManager.shared.currentVideo == nil {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            let center = MPRemoteCommandCenter.shared()
            center.nextTrackCommand.isEnabled = false
            center.previousTrackCommand.isEnabled = false
        }
    }

    func loadVideo(
        id: String,
        title: String,
        channel: String,
        thumbnailURL: String,
        vaultOrigin: URL?,
        forceWebFallback: Bool = false
    ) {
        guard YouTubeService.isValidVideoID(id) else { return }

        loadGeneration += 1
        let generation = loadGeneration

        resolveTask?.cancel()
        deferredDetachTask?.cancel()
        pipHintDismissTask?.cancel()
        tearDownCurrentAVPlayerItem()
        if engine == .webViewFallback {
            webView?.evaluateJavaScript("window.pineYTPause && window.pineYTPause();")
        }

        currentVideoID = id
        activeVaultOrigin = vaultOrigin
        VaultPlaybackManager.shared.activeYouTubeController = self
        userRequestedPause = false
        backgroundKeepAliveUntil = 0
        seekGuardUntil = 0
        resumeSecondsForWebFallback = 0
        webBackgroundedWithoutPiP = false
        isSeeking = false
        playerErrorMessage = nil
        pipHintMessage = nil
        streamSourceLabel = ""
        isPlaying = false
        isPlayerReady = false
        isBuffering = true
        currentTime = 0
        duration = 0

        activatePlaybackSession()
        setActiveMetadata(title: title, channel: channel, thumbnailURL: thumbnailURL)

        if forceWebFallback {
            switchToWebViewFallback(generation: generation)
            return
        }

        engine = .resolving
        resolveTask = Task { [weak self] in
            let resolved = await YouTubeStreamExtractor.resolveStream(videoID: id, vaultOrigin: vaultOrigin)
            guard let self, !Task.isCancelled, self.loadGeneration == generation else { return }
            if let resolved {
                self.startNativeAVPlayer(stream: resolved, generation: generation)
            } else {
                self.switchToWebViewFallback(generation: generation)
            }
        }
    }

    private func startNativeAVPlayer(stream: ResolvedYouTubeStream, generation: Int) {
        guard loadGeneration == generation else { return }

        engine = .nativeAVPlayer
        streamSourceLabel = stream.sourceLabel
        if let hint = stream.durationHint, hint > 0 {
            duration = hint
        }

        let item = AVPlayerItem(url: stream.url)
        item.preferredForwardBufferDuration = 12
        avPlayer.replaceCurrentItem(with: item)
        avPlayer.isMuted = isMuted

        if let playerLayer, UIApplication.shared.applicationState != .background {
            playerLayer.player = avPlayer
        }

        observeAVPlayerItem(item, generation: generation)
        activatePlaybackSession()
        avPlayer.playImmediately(atRate: Float(playbackRate))
        isPlaying = true
        isPlayerReady = true
        updateNowPlayingInfo(force: true)
    }

    fileprivate func switchToWebViewFallback(generation: Int? = nil, startSeconds: Double? = nil) {
        if let generation, loadGeneration != generation {
            return
        }
        let preservedTime = startSeconds ?? (currentTime > 1.5 ? currentTime : 0)
        resumeSecondsForWebFallback = max(0, preservedTime)
        tearDownCurrentAVPlayerItem()
        if isPiPActive {
            pipController?.stopPictureInPicture()
        }
        isPiPActive = false
        canStartPiP = false
        streamSourceLabel = "WebView Nền"
        playerErrorMessage = nil
        isBuffering = true
        engine = .webViewFallback
        updateNowPlayingInfo(force: true)
    }

    func stopAndReset() {
        loadGeneration += 1
        resolveTask?.cancel()
        deferredDetachTask?.cancel()
        pipHintDismissTask?.cancel()
        artworkTask?.cancel()
        userRequestedPause = true
        tearDownCurrentAVPlayerItem()
        if isPiPActive {
            pipController?.stopPictureInPicture()
        }
        webView?.evaluateJavaScript("window.pineYTPause && window.pineYTPause();")
        isPlaying = false
        isBuffering = false
        isPiPActive = false
        canStartPiP = false
        webBackgroundedWithoutPiP = false
        playerErrorMessage = nil
        pipHintMessage = nil
        currentTime = 0
        duration = 0
        currentVideoID = ""
        engine = .resolving
        clearNowPlaying()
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
        guard !activeVideoTitle.isEmpty,
              VaultPlaybackManager.shared.currentVideo == nil else {
            return
        }
        let now = Date().timeIntervalSinceReferenceDate
        if !force && now - lastNowPlayingSync < 0.8 {
            return
        }
        lastNowPlayingSync = now

        let remoteCenter = MPRemoteCommandCenter.shared()
        remoteCenter.nextTrackCommand.isEnabled = canGoNext
        remoteCenter.previousTrackCommand.isEnabled = canGoPrevious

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
        if let activeArtwork {
            info[MPMediaItemPropertyArtwork] = activeArtwork
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    func play() {
        userRequestedPause = false
        activatePlaybackSession()
        switch engine {
        case .nativeAVPlayer:
            avPlayer.playImmediately(atRate: Float(playbackRate))
            isPlaying = true
            isBuffering = false
        case .webViewFallback:
            webView?.evaluateJavaScript("window.pineYTPlay && window.pineYTPlay();")
        case .resolving:
            break
        }
        updateNowPlayingInfo(force: true)
    }

    func pause() {
        userRequestedPause = true
        switch engine {
        case .nativeAVPlayer:
            avPlayer.pause()
            isPlaying = false
            isBuffering = false
        case .webViewFallback:
            webView?.evaluateJavaScript("window.pineYTPause && window.pineYTPause();")
            isPlaying = false
        case .resolving:
            isPlaying = false
        }
        updateNowPlayingInfo(force: true)
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func beginSeeking() {
        isSeeking = true
    }

    func endSeeking(at seconds: Double) {
        seekGuardUntil = Date().timeIntervalSinceReferenceDate + 0.9
        isSeeking = false
        seekTo(seconds)
    }

    func seekTo(_ seconds: Double) {
        let clamped = max(0.0, seconds)
        seekGuardUntil = Date().timeIntervalSinceReferenceDate + 0.9
        currentTime = clamped
        switch engine {
        case .nativeAVPlayer:
            let target = CMTime(seconds: clamped, preferredTimescale: 600)
            avPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        case .webViewFallback:
            webView?.evaluateJavaScript("window.pineYTSeekTo && window.pineYTSeekTo(\(clamped));")
        case .resolving:
            break
        }
        updateNowPlayingInfo(force: true)
    }

    func seekBy(_ seconds: Double) {
        let clampedDelta = max(-300.0, min(300.0, seconds))
        let target = max(0.0, currentTime + clampedDelta)
        seekGuardUntil = Date().timeIntervalSinceReferenceDate + 0.9
        currentTime = target
        switch engine {
        case .nativeAVPlayer:
            let cmTarget = CMTime(seconds: target, preferredTimescale: 600)
            avPlayer.seek(to: cmTarget, toleranceBefore: .zero, toleranceAfter: .zero)
        case .webViewFallback:
            webView?.evaluateJavaScript("window.pineYTSeekBy && window.pineYTSeekBy(\(clampedDelta));")
        case .resolving:
            break
        }
        updateNowPlayingInfo(force: true)
    }

    func setPlaybackRate(_ rate: Double) {
        let clamped = max(0.25, min(2.0, rate))
        playbackRate = clamped
        switch engine {
        case .nativeAVPlayer:
            if isPlaying || avPlayer.timeControlStatus == .playing {
                avPlayer.rate = Float(clamped)
            }
        case .webViewFallback:
            webView?.evaluateJavaScript("window.pineYTSetRate && window.pineYTSetRate(\(clamped));")
        case .resolving:
            break
        }
        updateNowPlayingInfo(force: true)
    }

    func toggleMute() {
        let nextMuted = !isMuted
        isMuted = nextMuted
        avPlayer.isMuted = nextMuted
        if engine == .webViewFallback {
            webView?.evaluateJavaScript("window.pineYTSetMuted && window.pineYTSetMuted(\(nextMuted ? "true" : "false"));")
        }
    }

    func togglePictureInPicture() {
        switch engine {
        case .nativeAVPlayer:
            guard let pip = pipController else {
                showPiPHint("Đang chuẩn bị Cửa sổ nổi, thử lại sau 1 giây.")
                return
            }
            if pip.isPictureInPictureActive {
                pip.stopPictureInPicture()
            } else if pip.isPictureInPicturePossible {
                deferredDetachTask?.cancel()
                activatePlaybackSession()
                if let playerLayer, playerLayer.player !== avPlayer {
                    playerLayer.player = avPlayer
                }
                pip.startPictureInPicture()
            } else {
                showPiPHint("Đang chuẩn bị Cửa sổ nổi, hãy đợi video chạy rồi thử lại.")
            }
        case .webViewFallback:
            activatePlaybackSession()
            webView?.evaluateJavaScript("window.pineYTRequestPiP && window.pineYTRequestPiP();")
        case .resolving:
            showPiPHint("Đang tải video, vui lòng đợi giây lát rồi bấm Cửa sổ nổi.")
        }
    }

    func requestPictureInPicture() {
        togglePictureInPicture()
    }

    func reloadCurrentVideo() {
        guard !currentVideoID.isEmpty else { return }
        let vid = currentVideoID
        let title = activeVideoTitle
        let channel = activeChannelTitle
        playerErrorMessage = nil
        isBuffering = true
        Task { [weak self] in
            await YouTubeStreamExtractor.invalidateCache(for: vid)
            guard let self else { return }
            self.loadVideo(
                id: vid,
                title: title,
                channel: channel,
                thumbnailURL: "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg",
                vaultOrigin: self.activeVaultOrigin,
                forceWebFallback: false
            )
        }
    }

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

    private func installPeriodicTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 4)
        let token = avPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let elapsed = time.seconds
            Task { @MainActor [weak self] in
                guard let self, self.engine == .nativeAVPlayer else { return }
                let now = Date().timeIntervalSinceReferenceDate
                if !self.isSeeking && now >= self.seekGuardUntil {
                    if elapsed.isFinite, !elapsed.isNaN, elapsed >= 0 {
                        self.currentTime = elapsed
                    }
                }
                if let itemDur = self.avPlayer.currentItem?.duration.seconds,
                   itemDur.isFinite, !itemDur.isNaN, itemDur > 0 {
                    self.duration = itemDur
                }
                self.updateNowPlayingInfo(force: false)
            }
        }
        lifecycleBag.timeObserverToken = token

        timeControlObserver = avPlayer.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] playerObj, _ in
            let status = playerObj.timeControlStatus
            let rate = playerObj.rate
            Task { @MainActor [weak self] in
                guard let self, self.engine == .nativeAVPlayer else { return }
                switch status {
                case .playing:
                    self.isPlaying = true
                    self.isBuffering = false
                    self.playerErrorMessage = nil
                case .waitingToPlayAtSpecifiedRate:
                    self.isBuffering = true
                    self.isPlaying = rate > 0
                case .paused:
                    self.isPlaying = false
                    self.isBuffering = false
                @unknown default:
                    break
                }
                self.updateNowPlayingInfo(force: true)
            }
        }
    }

    private func observeAVPlayerItem(_ item: AVPlayerItem, generation: Int) {
        itemStatusObserver?.invalidate()
        itemStatusObserver = item.observe(\.status, options: [.initial, .new]) { [weak self] observedItem, _ in
            let itemStatus = observedItem.status
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation, self.engine == .nativeAVPlayer else { return }
                switch itemStatus {
                case .readyToPlay:
                    self.isPlayerReady = true
                    self.isBuffering = false
                    let dur = self.avPlayer.currentItem?.duration.seconds ?? 0
                    if dur.isFinite, dur > 0 {
                        self.duration = dur
                    }
                    self.updateNowPlayingInfo(force: true)
                case .failed:
                    await YouTubeStreamExtractor.invalidateCache(for: self.currentVideoID)
                    self.switchToWebViewFallback(generation: generation)
                case .unknown:
                    break
                @unknown default:
                    break
                }
            }
        }

        if let itemEndObserver {
            NotificationCenter.default.removeObserver(itemEndObserver)
            self.itemEndObserver = nil
        }
        itemEndObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation, self.engine == .nativeAVPlayer else { return }
                self.isPlaying = false
                self.isBuffering = false
                self.updateNowPlayingInfo(force: true)
                self.onVideoEnded?()
            }
        }

        if let itemFailedObserver {
            NotificationCenter.default.removeObserver(itemFailedObserver)
            self.itemFailedObserver = nil
        }
        itemFailedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.loadGeneration == generation, self.engine == .nativeAVPlayer else { return }
                self.switchToWebViewFallback(generation: generation)
            }
        }
    }

    private func tearDownCurrentAVPlayerItem() {
        itemStatusObserver?.invalidate()
        itemStatusObserver = nil
        if let itemEndObserver {
            NotificationCenter.default.removeObserver(itemEndObserver)
            self.itemEndObserver = nil
        }
        if let itemFailedObserver {
            NotificationCenter.default.removeObserver(itemFailedObserver)
            self.itemFailedObserver = nil
        }
        avPlayer.pause()
        avPlayer.replaceCurrentItem(with: nil)
    }

    private func installAppLifecycleObservers() {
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
        switch engine {
        case .nativeAVPlayer:
            let wasPlaying = isPlaying || avPlayer.timeControlStatus == .playing || avPlayer.rate > 0
            deferredDetachTask?.cancel()
            if wasPlaying && !userRequestedPause {
                activatePlaybackSession()
                avPlayer.playImmediately(atRate: Float(playbackRate))
                updateNowPlayingInfo(force: true)
            }
            // Defer layer detach slightly so iOS has time to start auto-PiP before layer teardown.
            if !isPiPActive, let layer = playerLayer {
                let generation = loadGeneration
                let shouldWaitForAutoPiP = (pipController?.canStartPictureInPictureAutomaticallyFromInline == true)
                    && (canStartPiP || pipController?.isPictureInPicturePossible == true)
                if shouldWaitForAutoPiP {
                    deferredDetachTask = Task { @MainActor [weak self, weak layer] in
                        try? await Task.sleep(nanoseconds: 450_000_000)
                        guard let self,
                              !Task.isCancelled,
                              self.loadGeneration == generation,
                              self.engine == .nativeAVPlayer,
                              !self.isPiPActive,
                              UIApplication.shared.applicationState == .background,
                              let layer else { return }
                        layer.player = nil
                        self.didDetachLayerForBackground = true
                    }
                } else {
                    layer.player = nil
                    didDetachLayerForBackground = true
                }
            }
        case .webViewFallback:
            guard isPlaying && !userRequestedPause else { return }
            if !isPiPActive {
                webBackgroundedWithoutPiP = true
            }
            backgroundKeepAliveUntil = Date().timeIntervalSinceReferenceDate + 2.5
            activatePlaybackSession()
            webView?.evaluateJavaScript("window.pineYTKeepAlive && window.pineYTKeepAlive();")
            let generation = loadGeneration
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, self.loadGeneration == generation, !self.userRequestedPause else { return }
                if UIApplication.shared.applicationState != .active {
                    self.activatePlaybackSession()
                    self.webView?.evaluateJavaScript("window.pineYTKeepAlive && window.pineYTKeepAlive();", completionHandler: nil)
                }
            }
        case .resolving:
            break
        }
    }

    private func handleWillEnterForeground() {
        deferredDetachTask?.cancel()
        deferredDetachTask = nil
        backgroundKeepAliveUntil = 0
        if didDetachLayerForBackground && engine == .nativeAVPlayer {
            if let layer = playerLayer, layer.player !== avPlayer {
                layer.player = avPlayer
            }
            didDetachLayerForBackground = false
        }
        if engine == .webViewFallback && webBackgroundedWithoutPiP {
            webBackgroundedWithoutPiP = false
            if !isPiPActive && didShowAutoPiPHintForVideoID != currentVideoID {
                didShowAutoPiPHintForVideoID = currentVideoID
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
                if engine == .nativeAVPlayer {
                    avPlayer.pause()
                } else {
                    webView?.evaluateJavaScript("window.pineYTPause && window.pineYTPause();")
                }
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

final class PlayerLayerHostView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer {
        layer as! AVPlayerLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

struct YouTubeNativeAVPlayerView: UIViewRepresentable {
    // Intentionally NOT @ObservedObject so 2Hz currentTime updates do not rebuild UIViewRepresentable.
    let controller: YouTubePlayerController

    final class Coordinator: NSObject, AVPictureInPictureControllerDelegate {
        weak var controller: YouTubePlayerController?
        var pipController: AVPictureInPictureController?
        private var pipPossibleObserver: NSKeyValueObservation?

        func observePiPPossibility(_ pip: AVPictureInPictureController) {
            pipPossibleObserver?.invalidate()
            pipPossibleObserver = pip.observe(\.isPictureInPicturePossible, options: [.initial, .new]) { [weak self] pipObj, _ in
                let possible = pipObj.isPictureInPicturePossible
                Task { @MainActor [weak self] in
                    self?.controller?.canStartPiP = possible
                }
            }
        }

        deinit {
            pipPossibleObserver?.invalidate()
            pipPossibleObserver = nil
        }

        func pictureInPictureControllerWillStartPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
            Task { @MainActor [weak self] in
                self?.controller?.deferredDetachTask?.cancel()
                self?.controller?.isPiPActive = true
                self?.controller?.pipHintMessage = nil
            }
        }

        func pictureInPictureControllerDidStopPictureInPicture(_ pictureInPictureController: AVPictureInPictureController) {
            Task { @MainActor [weak self] in
                self?.controller?.isPiPActive = false
            }
        }

        func pictureInPictureController(
            _ pictureInPictureController: AVPictureInPictureController,
            failedToStartPictureInPictureWithError error: Error
        ) {
            Task { @MainActor [weak self] in
                self?.controller?.isPiPActive = false
                self?.controller?.showPiPHint("Chưa bật được Cửa sổ nổi, hãy đợi video chạy rồi thử lại.")
            }
        }

        func pictureInPictureController(
            _ pictureInPictureController: AVPictureInPictureController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            let ctrl = controller
            Task { @MainActor [weak ctrl] in
                ctrl?.onRestoreFromPiP?()
            }
            completionHandler(true)
        }
    }

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        coordinator.controller = controller
        return coordinator
    }

    func makeUIView(context: Context) -> PlayerLayerHostView {
        controller.activatePlaybackSession()
        let hostView = PlayerLayerHostView()
        hostView.playerLayer.player = controller.avPlayer
        controller.playerLayer = hostView.playerLayer

        if AVPictureInPictureController.isPictureInPictureSupported(),
           let pip = AVPictureInPictureController(playerLayer: hostView.playerLayer) {
            pip.canStartPictureInPictureAutomaticallyFromInline = true
            pip.delegate = context.coordinator
            context.coordinator.pipController = pip
            controller.pipController = pip
            context.coordinator.observePiPPossibility(pip)
        }
        return hostView
    }

    func updateUIView(_ uiView: PlayerLayerHostView, context: Context) {
        context.coordinator.controller = controller
        if controller.playerLayer !== uiView.playerLayer {
            controller.playerLayer = uiView.playerLayer
        }
        if UIApplication.shared.applicationState != .background && uiView.playerLayer.player !== controller.avPlayer {
            uiView.playerLayer.player = controller.avPlayer
        }
        if let pip = context.coordinator.pipController {
            pip.canStartPictureInPictureAutomaticallyFromInline = true
            if controller.pipController !== pip {
                controller.pipController = pip
            }
        }
    }

    static func dismantleUIView(_ uiView: PlayerLayerHostView, coordinator: Coordinator) {
        let ctrl = coordinator.controller
        let oldLayerID = ObjectIdentifier(uiView.playerLayer)
        uiView.playerLayer.player = nil
        Task { @MainActor [weak ctrl] in
            guard let ctrl else { return }
            if let current = ctrl.playerLayer, ObjectIdentifier(current) == oldLayerID {
                ctrl.playerLayer = nil
                ctrl.pipController = nil
            }
            ctrl.isPiPActive = false
            ctrl.canStartPiP = false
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
                guard let self,
                      let controller = self.controller,
                      controller.engine == .webViewFallback else {
                    return
                }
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
                    let now = Date().timeIntervalSinceReferenceDate
                    let allowTimeSync = !controller.isSeeking && now >= controller.seekGuardUntil
                    if allowTimeSync, let cur, cur.isFinite, cur >= 0 {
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
                        } else if stateCode == 2 && controller.isPlaying && allowTimeSync {
                            if !controller.userRequestedPause &&
                                now < controller.backgroundKeepAliveUntil {
                                controller.webView?.evaluateJavaScript("window.pineYTKeepAlive && window.pineYTKeepAlive();", completionHandler: nil)
                            } else {
                                controller.isPlaying = false
                                controller.isBuffering = false
                            }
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
                        if !controller.userRequestedPause &&
                            Date().timeIntervalSinceReferenceDate < controller.backgroundKeepAliveUntil {
                            controller.activatePlaybackSession()
                            controller.webView?.evaluateJavaScript("window.pineYTKeepAlive && window.pineYTKeepAlive();", completionHandler: nil)
                        } else {
                            controller.isPlaying = false
                            controller.isBuffering = false
                            controller.updateNowPlayingInfo(force: true)
                        }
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
                case "pipState":
                    let active = (payload["active"] as? NSNumber)?.boolValue ?? false
                    let supported = (payload["supported"] as? NSNumber)?.boolValue ?? false
                    controller.isPiPActive = active
                    if supported {
                        controller.canStartPiP = true
                    }
                    if active {
                        controller.pipHintMessage = nil
                    }
                case "pipError":
                    controller.isPiPActive = false
                    controller.showPiPHint("Video đang tải hoặc chưa sẵn sàng Cửa sổ nổi. Hãy để video chạy rồi bấm lại.")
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
            return "Trình phát gặp sự cố với video này (mã 5). Bấm Thử lại để tải lại."
        case 100:
            return "Video không tồn tại hoặc đang đặt ở chế độ Riêng tư (mã 100)."
        case 101, 150:
            return "Chủ sở hữu video không cho phép phát nhúng ngoài ứng dụng YouTube (mã \(code))."
        default:
            return "Không thể phát video (mã lỗi: \(code))."
        }
    }

    private static let backgroundAudioUnblockScript = """
    (function () {
      try {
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
        var blocked = { visibilitychange: true, webkitvisibilitychange: true, pagehide: true, blur: true };
        var origWinAdd = window.addEventListener;
        var origDocAdd = document.addEventListener;
        window.addEventListener = function (type, listener, options) {
          if (blocked[String(type || '').toLowerCase()]) return;
          return origWinAdd.apply(this, arguments);
        };
        document.addEventListener = function (type, listener, options) {
          if (blocked[String(type || '').toLowerCase()]) return;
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
      } catch (e) {}
    })();
    """

    private static let hideEmbedChromeScript = """
    (function () {
      try {
        var styleId = 'pineplay-hide-yt-chrome';
        if (document.getElementById(styleId)) return;
        var style = document.createElement('style');
        style.id = styleId;
        style.textContent = [
          '.ytp-chrome-top, .ytp-chrome-bottom, .ytp-watermark,',
          '.ytp-pause-overlay, .ytp-ce-element, .ytp-large-play-button,',
          '.ytp-youtube-button, .ytp-ad-overlay-container, .ytp-ad-module,',
          '.ytp-paid-content-overlay, .ytp-endscreen-content {',
          '  display: none !important;',
          '  opacity: 0 !important;',
          '  pointer-events: none !important;',
          '}'
        ].join(' ');
        (document.head || document.documentElement).appendChild(style);
      } catch (e) {}
    })();
    """

    private static let iframePiPBridgeScript = """
    (function () {
      try {
        if (window.__pineIframePiPInstalled) return;
        window.__pineIframePiPInstalled = true;

        function notifyNative(payload) {
          try {
            if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.pineYT) {
              window.webkit.messageHandlers.pineYT.postMessage(payload);
            }
          } catch (e) {}
        }

        function findVideo() {
          return document.querySelector('video');
        }

        function prepareVideo(v) {
          if (!v) return null;
          try {
            v.setAttribute('playsinline', '');
            v.setAttribute('webkit-playsinline', '');
            v.playsInline = true;
            if ('disablePictureInPicture' in v) {
              v.disablePictureInPicture = false;
            }
            if (!v.__pinePiPBound) {
              v.__pinePiPBound = true;
              v.addEventListener('webkitpresentationmodechanged', function () {
                notifyNative({
                  event: 'pipState',
                  active: v.webkitPresentationMode === 'picture-in-picture',
                  supported: typeof v.webkitSetPresentationMode === 'function'
                });
              }, false);
            }
            notifyNative({
              event: 'pipState',
              active: v.webkitPresentationMode === 'picture-in-picture',
              supported: typeof v.webkitSetPresentationMode === 'function'
            });
          } catch (err) {}
          return v;
        }

        var scanTimer = null;
        function scheduleScan() {
          if (scanTimer) return;
          scanTimer = setTimeout(function () {
            scanTimer = null;
            var v = findVideo();
            if (v) prepareVideo(v);
          }, 180);
        }

        document.addEventListener('play', function () { scheduleScan(); }, true);
        document.addEventListener('loadedmetadata', function () { scheduleScan(); }, true);
        if (typeof MutationObserver !== 'undefined') {
          var obs = new MutationObserver(function () { scheduleScan(); });
          obs.observe(document.documentElement || document, { childList: true, subtree: true });
        }

        window.addEventListener('message', function (evt) {
          var data = evt && evt.data;
          if (!data || typeof data !== 'object') return;
          var v = prepareVideo(findVideo());
          if (data.type === 'pineYT:togglePiP') {
            if (!v || typeof v.webkitSetPresentationMode !== 'function') {
              notifyNative({ event: 'pipError', reason: 'unsupported' });
              return;
            }
            try {
              var nextMode = v.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture';
              v.webkitSetPresentationMode(nextMode);
            } catch (err) {
              notifyNative({ event: 'pipError', reason: 'rejected' });
            }
          } else if (data.type === 'pineYT:keepAlive') {
            if (v && v.paused) {
              try { v.play().catch(function () {}); } catch (err) {}
            }
          }
        }, false);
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
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []

        let bgScript = WKUserScript(
            source: Self.backgroundAudioUnblockScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        let iframePiPScript = WKUserScript(
            source: Self.iframePiPBridgeScript,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: false
        )
        let hideChromeScript = WKUserScript(
            source: Self.hideEmbedChromeScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        config.userContentController.addUserScript(bgScript)
        config.userContentController.addUserScript(iframePiPScript)
        config.userContentController.addUserScript(hideChromeScript)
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
                uiView.evaluateJavaScript("window.pineYTLoadVideo && window.pineYTLoadVideo('\(videoID)', \(initialRate), \(Int(floor(controller.resumeSecondsForWebFallback))));")
            } else {
                Self.loadEmbedHTML(
                    in: uiView,
                    videoID: videoID,
                    initialRate: initialRate,
                    startSeconds: Int(floor(controller.resumeSecondsForWebFallback)),
                    coordinator: context.coordinator
                )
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
                        startSeconds: Int(floor(controller.resumeSecondsForWebFallback)),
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
        }
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "pineYT")
        uiView.stopLoading()
        uiView.loadHTMLString("", baseURL: nil)
    }

    private static func loadEmbedHTML(
        in webView: WKWebView,
        videoID: String,
        initialRate: Double,
        startSeconds: Int = 0,
        coordinator: Coordinator
    ) {
        guard YouTubeService.isValidVideoID(videoID) else { return }
        coordinator.loadedVideoID = videoID
        coordinator.playerReady = false

        let safeRate = max(0.25, min(2.0, initialRate))
        let safeStart = max(0, startSeconds)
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
            var pinePendingStart = \(safeStart);
            var pineTickTimer = null;
            var pineSeekGuardUntil = 0;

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
                if (Date.now() < pineSeekGuardUntil) return;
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
                  start: pinePendingStart,
                  enablejsapi: 1,
                  origin: 'https://minhduonggold168-stack.github.io'
                },
                events: {
                  onReady: function (e) {
                    if (pinePendingRate && pinePendingRate !== 1) {
                      try { e.target.setPlaybackRate(pinePendingRate); } catch (err) {}
                    }
                    try {
                      var st = e.target.getPlayerState ? e.target.getPlayerState() : -1;
                      if (st === -1 || st === 5) {
                        e.target.playVideo();
                      }
                    } catch (err) {}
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
              pineSeekGuardUntil = Date.now() + 900;
              if (pinePlayer && pinePlayer.seekTo) pinePlayer.seekTo(Math.max(0, Number(sec || 0)), true);
            };
            window.pineYTSeekBy = function (delta) {
              pineSeekGuardUntil = Date.now() + 900;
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
                var sent = false;
                var iframe = document.querySelector('#player iframe') || document.querySelector('iframe');
                if (iframe && iframe.contentWindow) {
                  iframe.contentWindow.postMessage({ type: 'pineYT:togglePiP' }, '*');
                  sent = true;
                }
                var localVideo = document.querySelector('video');
                if (localVideo && localVideo.webkitSetPresentationMode) {
                  localVideo.webkitSetPresentationMode(
                    localVideo.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture'
                  );
                  sent = true;
                }
                if (!sent) {
                  pineNotify({ event: 'pipError', reason: 'not_ready' });
                }
              } catch (err) {
                pineNotify({ event: 'pipError', reason: 'exception' });
              }
            };
            window.pineYTKeepAlive = function () {
              try {
                if (pinePlayer && pinePlayer.getPlayerState && pinePlayer.getPlayerState() === 2 && pinePlayer.playVideo) {
                  pinePlayer.playVideo();
                }
                var iframe = document.querySelector('#player iframe') || document.querySelector('iframe');
                if (iframe && iframe.contentWindow) {
                  iframe.contentWindow.postMessage({ type: 'pineYT:keepAlive' }, '*');
                }
                var video = document.querySelector('video');
                if (video && video.paused) {
                  video.play().catch(function () {});
                }
              } catch (err) {}
            };
            window.pineYTLoadVideo = function (vid, rate, startSec) {
              pinePendingVideoId = vid;
              pineSeekGuardUntil = Date.now() + 900;
              if (rate) pinePendingRate = Number(rate);
              if (pinePlayer && pinePlayer.loadVideoById) {
                pinePlayer.loadVideoById({ videoId: vid, startSeconds: Math.max(0, Number(startSec || 0)) });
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

struct YouTubePlayerSurface: View {
    let videoID: String
    @ObservedObject var controller: YouTubePlayerController
    var thumbnailURL: String = ""

    var body: some View {
        ZStack {
            Color.black

            switch controller.engine {
            case .resolving:
                AsyncImage(url: URL(string: thumbnailURL)) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        Color.black
                    }
                }
                .overlay(Color.black.opacity(0.35))
            case .nativeAVPlayer:
                YouTubeNativeAVPlayerView(controller: controller)
            case .webViewFallback:
                YouTubeEmbedWebView(videoID: videoID, controller: controller)
            }
        }
        .clipped()
    }
}
