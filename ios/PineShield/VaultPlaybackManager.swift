import AVFoundation
import Foundation
import MediaPlayer
import SwiftUI

enum VaultRepeatMode: String, CaseIterable, Identifiable, Sendable {
    case off
    case one
    case all

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off:
            return "Không lặp"
        case .one:
            return "Lặp 1 bài"
        case .all:
            return "Lặp tất cả"
        }
    }

    var systemImage: String {
        switch self {
        case .off:
            return "repeat"
        case .one:
            return "repeat.1"
        case .all:
            return "repeat"
        }
    }
}

struct VaultQueueEntry: Identifiable, Equatable, Sendable {
    let video: VaultVideoItem
    let remoteURL: URL?

    var id: String { video.id }
}

@MainActor
final class VaultPlaybackManager: ObservableObject {
    static let shared = VaultPlaybackManager()
    static let supportedRates: [Float] = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0]

    let player: AVPlayer

    @Published var queue: [VaultQueueEntry] = []
    @Published var currentIndex: Int?
    @Published var isPlaying: Bool = false
    @Published var isSheetPresented: Bool = false
    @Published var playbackRate: Float = 1.0
    @Published var repeatMode: VaultRepeatMode = .off
    @Published var audioOnlyMode: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var sleepRemainingSeconds: Int = 0

    weak var activeYouTubeController: YouTubePlayerController?
    weak var activeYouTubeWebController: YouTubeWebSessionController?

    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var sleepTimerTask: Task<Void, Never>?

    init() {
        let avPlayer = AVPlayer()
        avPlayer.automaticallyWaitsToMinimizeStalling = true
        self.player = avPlayer
        setupTimeObserver()
        setupSessionObservers()
        setupRemoteCommands()
    }

    var currentEntry: VaultQueueEntry? {
        guard let idx = currentIndex, queue.indices.contains(idx) else { return nil }
        return queue[idx]
    }

    var currentVideo: VaultVideoItem? {
        currentEntry?.video
    }

    var isCurrentOffline: Bool {
        guard let key = currentVideo?.key else { return false }
        return OfflineVideoStore.shared.localURL(for: key) != nil
    }

    var hasNext: Bool {
        guard let idx = currentIndex, !queue.isEmpty else { return false }
        if repeatMode == .all {
            return queue.count > 1 || idx == 0
        }
        return idx + 1 < queue.count
    }

    var hasPrevious: Bool {
        guard let idx = currentIndex, !queue.isEmpty else { return false }
        if currentTime > 3 { return true }
        if repeatMode == .all {
            return queue.count > 1 || idx == 0
        }
        return idx > 0
    }

    func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
    }

    func play(
        video: VaultVideoItem,
        remoteURL: URL?,
        inList list: [VaultQueueEntry]? = nil,
        presentSheet: Bool = true
    ) {
        if let list, !list.isEmpty {
            queue = deduplicateEntries(list)
            if let existingIndex = queue.firstIndex(where: { $0.id == video.id }) {
                playItem(at: existingIndex, presentSheet: presentSheet)
                return
            }
            let entry = VaultQueueEntry(video: video, remoteURL: remoteURL)
            queue.insert(entry, at: 0)
            playItem(at: 0, presentSheet: presentSheet)
            return
        }

        if let existingIndex = queue.firstIndex(where: { $0.id == video.id }) {
            let refreshed = VaultQueueEntry(video: video, remoteURL: remoteURL ?? queue[existingIndex].remoteURL)
            queue[existingIndex] = refreshed
            playItem(at: existingIndex, presentSheet: presentSheet)
            return
        }

        let entry = VaultQueueEntry(video: video, remoteURL: remoteURL)
        queue.append(entry)
        playItem(at: queue.count - 1, presentSheet: presentSheet)
    }

    func playItem(at index: Int, presentSheet: Bool = false) {
        guard queue.indices.contains(index) else { return }
        let entry = queue[index]
        guard let resolvedURL = resolvePlaybackURL(for: entry) else { return }

        currentIndex = index
        currentTime = 0
        duration = 0

        removeEndObserver()
        let item = AVPlayerItem(url: resolvedURL)
        player.replaceCurrentItem(with: item)
        installEndObserver(for: item)

        activateAudioSession()
        applyAudioOnlyTrackState(on: item)
        player.playImmediately(atRate: playbackRate)
        isPlaying = true
        if presentSheet {
            isSheetPresented = true
        }
        updateNowPlayingInfo()
    }

    func enqueue(video: VaultVideoItem, remoteURL: URL?) {
        if currentEntry == nil {
            play(video: video, remoteURL: remoteURL, inList: nil, presentSheet: false)
            return
        }
        if let idx = queue.firstIndex(where: { $0.id == video.id }) {
            if let remoteURL, queue[idx].remoteURL == nil {
                queue[idx] = VaultQueueEntry(video: video, remoteURL: remoteURL)
            }
            return
        }
        queue.append(VaultQueueEntry(video: video, remoteURL: remoteURL))
        updateNowPlayingInfo()
    }

    func playNext(video: VaultVideoItem, remoteURL: URL?) {
        guard let activeIdx = currentIndex, currentEntry != nil else {
            play(video: video, remoteURL: remoteURL, inList: nil, presentSheet: false)
            return
        }
        if queue[activeIdx].id == video.id {
            return
        }

        var updatedIdx = activeIdx
        if let existingIdx = queue.firstIndex(where: { $0.id == video.id }) {
            queue.remove(at: existingIdx)
            if existingIdx < updatedIdx {
                updatedIdx -= 1
            }
        }

        let insertPos = min(updatedIdx + 1, queue.count)
        queue.insert(VaultQueueEntry(video: video, remoteURL: remoteURL), at: insertPos)
        currentIndex = updatedIdx
        updateNowPlayingInfo()
    }

    func removeFromQueue(at offsets: IndexSet) {
        let oldIndex = currentIndex
        let removedCurrent = oldIndex.map { offsets.contains($0) } ?? false

        for idx in offsets.sorted(by: >) {
            if queue.indices.contains(idx) {
                queue.remove(at: idx)
            }
        }

        if let oldIndex {
            if removedCurrent {
                if queue.isEmpty {
                    stop()
                } else {
                    let fallback = min(oldIndex, queue.count - 1)
                    playItem(at: fallback, presentSheet: isSheetPresented)
                }
            } else {
                let removedBefore = offsets.filter { $0 < oldIndex }.count
                currentIndex = oldIndex - removedBefore
                updateNowPlayingInfo()
            }
        }
    }

    func clearUpcomingQueue() {
        guard let current = currentEntry else {
            queue.removeAll()
            return
        }
        queue = [current]
        currentIndex = 0
        updateNowPlayingInfo()
    }

    func play() {
        guard currentEntry != nil else { return }
        activateAudioSession()
        player.playImmediately(atRate: playbackRate)
        isPlaying = true
        updateNowPlayingInfo()
    }

    func pause() {
        player.pause()
        isPlaying = false
        if currentEntry != nil {
            updateNowPlayingInfo()
        }
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func stop() {
        player.pause()
        player.replaceCurrentItem(with: nil)
        removeEndObserver()
        queue.removeAll()
        currentIndex = nil
        isPlaying = false
        isSheetPresented = false
        currentTime = 0
        duration = 0
        setSleepTimer(minutes: 0)
        if activeYouTubeController == nil || (activeYouTubeController?.currentVideoID.isEmpty ?? true) {
            if let ytWeb = activeYouTubeWebController, !ytWeb.currentVideoTitle.isEmpty || ytWeb.isPlaying {
                ytWeb.updateNowPlayingInfo(force: true)
            } else {
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            }
        } else {
            activeYouTubeController?.updateNowPlayingInfo(force: true)
        }
    }

    func nextTrack() {
        guard let idx = currentIndex, !queue.isEmpty else { return }
        if idx + 1 < queue.count {
            playItem(at: idx + 1, presentSheet: isSheetPresented)
        } else if repeatMode == .all {
            playItem(at: 0, presentSheet: isSheetPresented)
        }
    }

    func previousTrack() {
        guard let idx = currentIndex, !queue.isEmpty else { return }
        if currentTime > 3 {
            seek(to: 0)
            return
        }
        if idx > 0 {
            playItem(at: idx - 1, presentSheet: isSheetPresented)
        } else if repeatMode == .all {
            playItem(at: queue.count - 1, presentSheet: isSheetPresented)
        } else {
            seek(to: 0)
        }
    }

    func skip(by seconds: Double) {
        let target = currentTime + seconds
        seek(to: target)
    }

    func seek(to seconds: Double) {
        guard currentEntry != nil else { return }
        let maxTime = duration > 0 ? duration : max(seconds, 0)
        let clamped = max(0, min(seconds, maxTime))
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        currentTime = clamped
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.updateNowPlayingInfo()
            }
        }
    }

    func setPlaybackRate(_ rate: Float) {
        playbackRate = rate
        if isPlaying {
            player.rate = rate
        }
        updateNowPlayingInfo()
    }

    func cycleRepeatMode() {
        switch repeatMode {
        case .off:
            repeatMode = .all
        case .all:
            repeatMode = .one
        case .one:
            repeatMode = .off
        }
        updateNowPlayingInfo()
    }

    func setAudioOnlyMode(_ enabled: Bool) {
        audioOnlyMode = enabled
        applyAudioOnlyTrackState(on: player.currentItem)
    }

    func setSleepTimer(minutes: Int) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        if minutes <= 0 {
            sleepRemainingSeconds = 0
            return
        }
        sleepRemainingSeconds = minutes * 60
        sleepTimerTask = Task { @MainActor [weak self] in
            while let self, !Task.isCancelled, self.sleepRemainingSeconds > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                if self.sleepRemainingSeconds > 0 {
                    self.sleepRemainingSeconds -= 1
                }
                if self.sleepRemainingSeconds == 0 {
                    self.pause()
                    break
                }
            }
        }
    }

    static func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite, !seconds.isNaN, seconds >= 0 else {
            return "0:00"
        }
        let total = Int(seconds.rounded(.down))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    private func resolvePlaybackURL(for entry: VaultQueueEntry) -> URL? {
        if let local = OfflineVideoStore.shared.localURL(for: entry.video.key) {
            return local
        }
        return entry.remoteURL
    }

    private func deduplicateEntries(_ items: [VaultQueueEntry]) -> [VaultQueueEntry] {
        var seen: Set<String> = []
        var result: [VaultQueueEntry] = []
        for item in items where seen.insert(item.id).inserted {
            result.append(item)
        }
        return result
    }

    private func applyAudioOnlyTrackState(on item: AVPlayerItem?) {
        guard let item else { return }
        for track in item.tracks {
            if track.assetTrack?.mediaType == .video {
                let targetEnabled = !audioOnlyMode
                if track.isEnabled != targetEnabled {
                    track.isEnabled = targetEnabled
                }
            }
        }
    }

    private func setupTimeObserver() {
        let interval = CMTime(seconds: 0.5, preferredTimescale: 4)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let secs = time.seconds
            Task { @MainActor [weak self] in
                self?.handleTimeTick(elapsedSeconds: secs)
            }
        }
    }

    private func handleTimeTick(elapsedSeconds: Double) {
        if elapsedSeconds.isFinite, !elapsedSeconds.isNaN {
            currentTime = max(0, elapsedSeconds)
        }
        if let item = player.currentItem {
            let itemDur = item.duration.seconds
            if itemDur.isFinite, !itemDur.isNaN, itemDur > 0 {
                duration = itemDur
            }
            applyAudioOnlyTrackState(on: item)
        }
        let playingNow = (player.timeControlStatus == .playing || player.rate > 0)
        if isPlaying != playingNow {
            isPlaying = playingNow
        }
        if currentEntry != nil {
            updateNowPlayingInfo()
        }
    }

    private func installEndObserver(for item: AVPlayerItem) {
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleItemDidEnd()
            }
        }
    }

    private func removeEndObserver() {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
    }

    private func handleItemDidEnd() {
        guard let idx = currentIndex, !queue.isEmpty else {
            pause()
            return
        }
        switch repeatMode {
        case .one:
            seek(to: 0)
            play()
        case .all:
            let nextIdx = (idx + 1) % queue.count
            playItem(at: nextIdx, presentSheet: isSheetPresented)
        case .off:
            if idx + 1 < queue.count {
                playItem(at: idx + 1, presentSheet: isSheetPresented)
            } else {
                isPlaying = false
                updateNowPlayingInfo()
            }
        }
    }

    private func setupSessionObservers() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                guard let self, let typeRaw,
                      let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
                    return
                }
                switch type {
                case .began:
                    self.isPlaying = false
                    self.updateNowPlayingInfo()
                case .ended:
                    let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
                    if options.contains(.shouldResume) {
                        self.play()
                    }
                @unknown default:
                    break
                }
            }
        }

        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, let reasonRaw,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else {
                    return
                }
                if reason == .oldDeviceUnavailable {
                    self.pause()
                }
            }
        }
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.currentEntry != nil {
                    self.play()
                } else if let yt = self.activeYouTubeController, !yt.currentVideoID.isEmpty {
                    yt.play()
                } else {
                    self.activeYouTubeWebController?.play()
                }
            }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.currentEntry != nil {
                    self.pause()
                } else if let yt = self.activeYouTubeController, !yt.currentVideoID.isEmpty {
                    yt.pause()
                } else {
                    self.activeYouTubeWebController?.pause()
                }
            }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.currentEntry != nil {
                    self.togglePlayPause()
                } else if let yt = self.activeYouTubeController, !yt.currentVideoID.isEmpty {
                    yt.togglePlayPause()
                } else {
                    self.activeYouTubeWebController?.togglePlayPause()
                }
            }
            return .success
        }

        center.nextTrackCommand.isEnabled = false
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.currentEntry != nil {
                    self.nextTrack()
                } else if let yt = self.activeYouTubeController, !yt.currentVideoID.isEmpty {
                    yt.onNextTrack?()
                }
            }
            return .success
        }

        center.previousTrackCommand.isEnabled = false
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.currentEntry != nil {
                    self.previousTrack()
                } else if let yt = self.activeYouTubeController, !yt.currentVideoID.isEmpty {
                    yt.onPreviousTrack?()
                }
            }
            return .success
        }

        center.skipForwardCommand.isEnabled = true
        center.skipForwardCommand.preferredIntervals = [10, 15]
        center.skipForwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 10
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.currentEntry != nil {
                    self.skip(by: interval)
                } else if let yt = self.activeYouTubeController, !yt.currentVideoID.isEmpty {
                    yt.seekBy(interval)
                } else {
                    self.activeYouTubeWebController?.seekBy(interval)
                }
            }
            return .success
        }

        center.skipBackwardCommand.isEnabled = true
        center.skipBackwardCommand.preferredIntervals = [10, 15]
        center.skipBackwardCommand.addTarget { [weak self] event in
            let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 10
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.currentEntry != nil {
                    self.skip(by: -interval)
                } else if let yt = self.activeYouTubeController, !yt.currentVideoID.isEmpty {
                    yt.seekBy(-interval)
                } else {
                    self.activeYouTubeWebController?.seekBy(-interval)
                }
            }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            let position = posEvent.positionTime
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.currentEntry != nil {
                    self.seek(to: position)
                } else if let yt = self.activeYouTubeController, !yt.currentVideoID.isEmpty {
                    yt.seekTo(position)
                } else {
                    self.activeYouTubeWebController?.seekTo(position)
                }
            }
            return .success
        }
    }

    private func updateNowPlayingInfo() {
        let remoteCenter = MPRemoteCommandCenter.shared()
        if currentEntry != nil {
            remoteCenter.nextTrackCommand.isEnabled = hasNext
            remoteCenter.previousTrackCommand.isEnabled = true
        } else if let yt = activeYouTubeController, !yt.currentVideoID.isEmpty {
            remoteCenter.nextTrackCommand.isEnabled = yt.canGoNext
            remoteCenter.previousTrackCommand.isEnabled = yt.canGoPrevious
        } else {
            remoteCenter.nextTrackCommand.isEnabled = activeYouTubeWebController?.canGoNext ?? false
            remoteCenter.previousTrackCommand.isEnabled = activeYouTubeWebController?.canGoPrevious ?? false
        }

        guard let video = currentVideo else {
            if let yt = activeYouTubeController, !yt.currentVideoID.isEmpty {
                yt.updateNowPlayingInfo(force: true)
            } else if let ytWeb = activeYouTubeWebController, !ytWeb.currentVideoTitle.isEmpty || ytWeb.isPlaying {
                ytWeb.updateNowPlayingInfo(force: true)
            } else {
                MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            }
            return
        }

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: video.title,
            MPMediaItemPropertyArtist: isCurrentOffline ? "PineVault ngoại tuyến · Không quảng cáo" : "PineVault đám mây · Không quảng cáo",
            MPMediaItemPropertyAlbumTitle: "PinePlay âm thanh",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime.isFinite ? currentTime : 0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(playbackRate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(playbackRate)
        ]
        if duration.isFinite, duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }
}
