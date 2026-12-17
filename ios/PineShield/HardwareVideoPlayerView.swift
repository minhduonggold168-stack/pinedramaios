import AVFoundation
import AVKit
import SwiftUI
import UIKit

struct HardwareAVPlayerController: UIViewControllerRepresentable {
    let player: AVPlayer
    var pauseOnDismantle: Bool = true
    var updatesNowPlaying: Bool = true
    var detachOnBackgroundForAudio: Bool = false
    var playbackRate: Float = 1.0

    final class Coordinator: NSObject, AVPlayerViewControllerDelegate {
        weak var controller: AVPlayerViewController?
        weak var player: AVPlayer?
        let pauseOnDismantle: Bool
        var detachOnBackgroundForAudio: Bool
        var playbackRate: Float
        private var isPiPActive = false
        private var didDetachForBackground = false
        private var observersRegistered = false

        init(
            player: AVPlayer,
            pauseOnDismantle: Bool,
            detachOnBackgroundForAudio: Bool,
            playbackRate: Float
        ) {
            self.player = player
            self.pauseOnDismantle = pauseOnDismantle
            self.detachOnBackgroundForAudio = detachOnBackgroundForAudio
            self.playbackRate = playbackRate
            super.init()
        }

        func registerLifecycleObservers() {
            guard !observersRegistered else { return }
            observersRegistered = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(appDidEnterBackground),
                name: UIApplication.didEnterBackgroundNotification,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(appWillEnterForeground),
                name: UIApplication.willEnterForegroundNotification,
                object: nil
            )
        }

        func cleanup() {
            if observersRegistered {
                NotificationCenter.default.removeObserver(self)
                observersRegistered = false
            }
        }

        @objc private func appDidEnterBackground() {
            guard detachOnBackgroundForAudio, !isPiPActive, let controller else { return }
            let targetPlayer = player ?? controller.player
            let wasPlaying = (targetPlayer?.timeControlStatus == .playing) || ((targetPlayer?.rate ?? 0) > 0)
            // Detaching the player layer in background lets AVAudioSession keep audio playing when screen locks (Apple QA1668).
            controller.player = nil
            didDetachForBackground = true
            if wasPlaying, let targetPlayer {
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .moviePlayback)
                try? session.setActive(true)
                targetPlayer.playImmediately(atRate: playbackRate)
            }
        }

        @objc private func appWillEnterForeground() {
            guard didDetachForBackground, let controller else { return }
            if controller.player !== player {
                controller.player = player
            }
            didDetachForBackground = false
        }

        func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            isPiPActive = true
        }

        func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            isPiPActive = false
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            player: player,
            pauseOnDismantle: pauseOnDismantle,
            detachOnBackgroundForAudio: detachOnBackgroundForAudio,
            playbackRate: playbackRate
        )
    }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.delegate = context.coordinator
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.updatesNowPlayingInfoCenter = updatesNowPlaying
        context.coordinator.controller = controller
        context.coordinator.player = player
        if detachOnBackgroundForAudio {
            context.coordinator.registerLifecycleObservers()
        }
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        context.coordinator.controller = uiViewController
        context.coordinator.player = player
        context.coordinator.detachOnBackgroundForAudio = detachOnBackgroundForAudio
        context.coordinator.playbackRate = playbackRate
        if detachOnBackgroundForAudio {
            context.coordinator.registerLifecycleObservers()
        }
        if UIApplication.shared.applicationState != .background && uiViewController.player !== player {
            uiViewController.player = player
        }
    }

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.cleanup()
        if coordinator.pauseOnDismantle {
            uiViewController.player?.pause()
        }
        uiViewController.player = nil
    }
}

struct VaultPlayerSheet: View {
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0

    var body: some View {
        NavigationStack {
            Group {
                if let video = playback.currentVideo {
                    ScrollView {
                        VStack(spacing: 16) {
                            videoOrAudioHeader(for: video)
                            titleAndOfflineRow(for: video)
                            scrubberSection
                            transportControlsSection
                            featureControlsRow
                            queueSection
                        }
                        .padding(.bottom, 24)
                    }
                } else {
                    ContentUnavailableView(
                        "Chưa chọn video",
                        systemImage: "play.slash",
                        description: Text("Chọn một video trong Kho để bắt đầu phát.")
                    )
                }
            }
            .navigationTitle("PinePlay Audio & Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Dừng", role: .destructive) {
                        playback.stop()
                        dismiss()
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Thu nhỏ") {
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func videoOrAudioHeader(for video: VaultVideoItem) -> some View {
        if playback.audioOnlyMode {
            VStack(spacing: 12) {
                Image(systemName: "waveform.circle.fill")
                    .font(.system(size: 64))
                    .foregroundStyle(.green)

                Text(video.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                Label("Chế độ chỉ nghe Audio · Tắt màn hình vẫn phát", systemImage: "moon.stars.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Color.green.opacity(0.18))
                    .clipShape(Capsule())

                Button("Bật lại hình ảnh Video") {
                    playback.setAudioOnlyMode(false)
                }
                .font(.caption.bold())
                .buttonStyle(.bordered)
                .tint(.white)
            }
            .padding(24)
            .frame(maxWidth: .infinity)
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.08, green: 0.14, blue: 0.24), Color.black],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        } else {
            HardwareAVPlayerController(
                player: playback.player,
                pauseOnDismantle: false,
                updatesNowPlaying: false,
                detachOnBackgroundForAudio: true,
                playbackRate: playback.playbackRate
            )
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .background(Color.black)
        }
    }

    private func titleAndOfflineRow(for video: VaultVideoItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(video.title)
                .font(.title3.bold())
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                if playback.isCurrentOffline {
                    Label("Đang phát từ bộ nhớ Offline", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.green)
                } else {
                    Label("Phát luồng Cloud · 0% QC", systemImage: "icloud.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.blue)
                }
                Spacer()
                Text(VaultService.formatBytes(video.size))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                if offlineStore.isDownloading(video) {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Đang tải lưu Offline...")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } else if offlineStore.isDownloaded(video) {
                    Button(role: .destructive) {
                        offlineStore.removeOffline(videoKey: video.key)
                    } label: {
                        Label("Xóa bản Offline", systemImage: "trash")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                } else if let remoteURL = playback.currentEntry?.remoteURL {
                    Button {
                        Task {
                            await offlineStore.download(video: video, from: remoteURL)
                        }
                    } label: {
                        Label("Tải xem Offline (Không cần mạng)", systemImage: "arrow.down.circle")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                }

                Spacer()
            }

            if let offlineError = offlineStore.lastError {
                Text(offlineError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal)
    }

    private var scrubberSection: some View {
        let maxDuration = max(playback.duration, 1.0)
        let displayedTime = isScrubbing ? scrubValue : min(playback.currentTime, maxDuration)

        return VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { displayedTime },
                    set: { newValue in
                        scrubValue = newValue
                    }
                ),
                in: 0...maxDuration,
                onEditingChanged: { editing in
                    if editing {
                        scrubValue = playback.currentTime
                        isScrubbing = true
                    } else {
                        isScrubbing = false
                        playback.seek(to: scrubValue)
                    }
                }
            )
            .tint(.green)

            HStack {
                Text(VaultPlaybackManager.formatTime(displayedTime))
                Spacer()
                Text(VaultPlaybackManager.formatTime(playback.duration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal)
    }

    private var transportControlsSection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 24) {
                Button {
                    playback.previousTrack()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.title2)
                }
                .disabled(!playback.hasPrevious)
                .accessibilityLabel("Bài trước")

                Button {
                    playback.skip(by: -15)
                } label: {
                    Image(systemName: "gobackward.15")
                        .font(.title2)
                }
                .accessibilityLabel("Tua lùi 15 giây")

                Button {
                    playback.togglePlayPause()
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 58))
                        .foregroundStyle(.primary)
                }
                .accessibilityLabel(playback.isPlaying ? "Tạm dừng" : "Phát")

                Button {
                    playback.skip(by: 15)
                } label: {
                    Image(systemName: "goforward.15")
                        .font(.title2)
                }
                .accessibilityLabel("Tua tới 15 giây")

                Button {
                    playback.nextTrack()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.title2)
                }
                .disabled(!playback.hasNext)
                .accessibilityLabel("Bài tiếp theo")
            }

            Text("Hỗ trợ tắt màn hình nghe nền như Spotify, điều khiển Màn hình khóa & tai nghe AirPods.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
        }
    }

    private var featureControlsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Button {
                    playback.setAudioOnlyMode(!playback.audioOnlyMode)
                } label: {
                    Label(
                        playback.audioOnlyMode ? "Đang bật Chỉ Audio" : "Chỉ nghe Audio",
                        systemImage: playback.audioOnlyMode ? "headphones.circle.fill" : "headphones"
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(playback.audioOnlyMode ? .green : .secondary)

                Menu {
                    ForEach(VaultPlaybackManager.supportedRates, id: \.self) { rate in
                        Button {
                            playback.setPlaybackRate(rate)
                        } label: {
                            HStack {
                                Text(formatRate(rate))
                                if abs(playback.playbackRate - rate) < 0.01 {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label("Tốc độ \(formatRate(playback.playbackRate))", systemImage: "gauge.with.dots.needle.67percent")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)

                Button {
                    playback.cycleRepeatMode()
                } label: {
                    Label(playback.repeatMode.title, systemImage: playback.repeatMode.systemImage)
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(playback.repeatMode == .off ? .secondary : .green)

                Menu {
                    Button("Tắt hẹn giờ") {
                        playback.setSleepTimer(minutes: 0)
                    }
                    ForEach([15, 30, 45, 60], id: \.self) { mins in
                        Button("\(mins) phút") {
                            playback.setSleepTimer(minutes: mins)
                        }
                    }
                } label: {
                    Label(
                        playback.sleepRemainingSeconds > 0
                            ? "Ngủ: \(VaultPlaybackManager.formatTime(Double(playback.sleepRemainingSeconds)))"
                            : "Hẹn giờ tắt",
                        systemImage: playback.sleepRemainingSeconds > 0 ? "timer" : "moon"
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(playback.sleepRemainingSeconds > 0 ? .orange : .secondary)
            }
            .padding(.horizontal)
        }
    }

    private var queueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Danh sách phát tiếp (\(playback.queue.count))")
                    .font(.headline)
                Spacer()
                if playback.queue.count > 1 {
                    Button("Chỉ giữ bài đang phát") {
                        playback.clearUpcomingQueue()
                    }
                    .font(.caption)
                }
            }
            .padding(.horizontal)

            ForEach(Array(playback.queue.enumerated()), id: \.element.id) { index, entry in
                let isCurrent = playback.currentIndex == index
                HStack(spacing: 10) {
                    Button {
                        playback.playItem(at: index, presentSheet: true)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isCurrent ? "waveform" : "play.circle")
                                .foregroundStyle(isCurrent ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.video.title)
                                    .font(.subheadline.weight(isCurrent ? .bold : .regular))
                                    .foregroundStyle(isCurrent ? .green : .primary)
                                    .lineLimit(1)
                                Text(
                                    (offlineStore.isDownloaded(entry.video) ? "Offline · " : "") +
                                    VaultService.formatBytes(entry.video.size)
                                )
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.plain)

                    if playback.queue.count > 1 {
                        Button {
                            playback.removeFromQueue(at: IndexSet(integer: index))
                        } label: {
                            Image(systemName: "minus.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Xóa khỏi hàng đợi")
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
                .background(isCurrent ? Color.green.opacity(0.08) : Color.clear)
            }
        }
        .padding(.top, 6)
    }

    private func formatRate(_ rate: Float) -> String {
        if abs(rate - Float(Int(rate))) < 0.01 {
            return String(format: "%.0fx", rate)
        }
        return String(format: "%.2gx", rate)
    }
}

struct VaultMiniPlayerBar: View {
    @ObservedObject private var playback = VaultPlaybackManager.shared

    var body: some View {
        if let video = playback.currentVideo {
            HStack(spacing: 10) {
                Button {
                    playback.isSheetPresented = true
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.green.opacity(0.2))
                                .frame(width: 36, height: 36)
                            Image(systemName: playback.audioOnlyMode ? "headphones" : "waveform")
                                .foregroundStyle(.green)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(video.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)

                            HStack(spacing: 6) {
                                Text(playback.isCurrentOffline ? "Offline" : "Phát nền")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.green)

                                if playback.sleepRemainingSeconds > 0 {
                                    Text("· Ngủ \(VaultPlaybackManager.formatTime(Double(playback.sleepRemainingSeconds)))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.orange)
                                } else {
                                    Text("· \(VaultPlaybackManager.formatTime(playback.currentTime))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }

                        Spacer(minLength: 4)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    playback.togglePlayPause()
                } label: {
                    Image(systemName: playback.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(playback.isPlaying ? "Tạm dừng" : "Tiếp tục phát")

                if playback.hasNext {
                    Button {
                        playback.nextTrack()
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.subheadline)
                            .frame(width: 30, height: 34)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Bài tiếp theo")
                }

                Button {
                    playback.stop()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.bold())
                        .foregroundStyle(.white.opacity(0.7))
                        .frame(width: 28, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Tắt trình phát thu nhỏ")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(red: 0.13, green: 0.13, blue: 0.16).opacity(0.95), in: RoundedRectangle(cornerRadius: 16))
            .overlay(
                RoundedRectangle(cornerRadius: 16)
                    .stroke(Color.white.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.45), radius: 10, y: 4)
            .padding(.horizontal, 14)
        }
    }
}

extension View {
    func vaultMiniPlayerInset() -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            VaultMiniPlayerBar()
                .padding(.bottom, 6)
        }
    }
}

struct VerticalVaultFeedView: View {
    let videos: [VaultVideoItem]
    let streamURLResolver: (VaultVideoItem) -> URL?
    @Environment(\.dismiss) private var dismiss
    @State private var activeVideoID: String?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(videos) { video in
                        VerticalFeedPage(
                            video: video,
                            streamURL: streamURLResolver(video),
                            isActive: activeVideoID == video.id
                        )
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(video.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $activeVideoID)
            .ignoresSafeArea()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white.opacity(0.9), .black.opacity(0.55))
                    .padding()
            }
            .accessibilityLabel("Đóng chế độ lướt dọc")
        }
        .onAppear {
            VaultPlaybackManager.shared.pause()
            if activeVideoID == nil {
                activeVideoID = videos.first?.id
            }
        }
    }
}

private struct VerticalFeedPage: View {
    let video: VaultVideoItem
    let streamURL: URL?
    let isActive: Bool
    @State private var player: AVPlayer?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if isActive, let player {
                HardwareAVPlayerController(
                    player: player,
                    pauseOnDismantle: true,
                    updatesNowPlaying: true,
                    detachOnBackgroundForAudio: false
                )
            } else {
                Color.black
                ProgressView()
                    .tint(.white)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(video.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .shadow(radius: 4)
                Text("PineVault · \(VaultService.formatBytes(video.size)) · 0% QC")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                    .shadow(radius: 4)
            }
            .padding()
            .padding(.bottom, 56)
            .allowsHitTesting(false)
        }
        .onChange(of: isActive, initial: true) { _, nowActive in
            if nowActive {
                guard let streamURL else { return }
                let newPlayer = AVPlayer(url: streamURL)
                self.player = newPlayer
                newPlayer.play()
            } else {
                player?.pause()
                player = nil
            }
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}
