import SwiftUI
import UIKit

struct YouTubeWatchOverlay: View {
    @Binding var activeVideo: YouTubeVideoItem?
    @Binding var isMinimized: Bool
    @ObservedObject var service: YouTubeService
    @ObservedObject var playerController: YouTubePlayerController
    var vault: VaultService? = nil
    let bottomDockClearance: CGFloat

    @State private var isFullscreen = false
    @State private var showControls = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0
    @State private var dragOffsetY: CGFloat = 0
    @State private var detailsRevealed = false
    @State private var isDescriptionExpanded = false
    @State private var showDetailsSheet = false
    @State private var sleepRemainingSeconds = 0
    @State private var sleepTask: Task<Void, Never>?
    @State private var videoToAddToPlaylist: YouTubeVideoItem?
    @State private var previousVideos: [YouTubeVideoItem] = []

    var body: some View {
        if let item = activeVideo {
            GeometryReader { geo in
                let w = max(geo.size.width, 320)
                let h = max(geo.size.height, 480)
                let expandedVideoH = w * 9.0 / 16.0
                let miniBarH: CGFloat = 68
                let miniW: CGFloat = 104
                let miniH: CGFloat = 58
                let miniY = max(0, h - bottomDockClearance - miniBarH + 5)
                let dragTravel = max(miniY, 180)

                let collapseProgress: CGFloat = {
                    if isFullscreen { return 0 }
                    if isMinimized {
                        if dragOffsetY < 0 {
                            return max(0, min(1, 1 + dragOffsetY / dragTravel))
                        }
                        return 1
                    } else {
                        if dragOffsetY > 0 {
                            return max(0, min(1, dragOffsetY / dragTravel))
                        }
                        return 0
                    }
                }()

                let videoW = isFullscreen ? w : (w + (miniW - w) * collapseProgress)
                let videoH = isFullscreen ? h : (expandedVideoH + (miniH - expandedVideoH) * collapseProgress)
                let videoX: CGFloat = isFullscreen ? 0 : (20.0 * collapseProgress)
                let videoY: CGFloat = isFullscreen ? 0 : (miniY * collapseProgress)
                let cornerRadius: CGFloat = isFullscreen ? 0 : (8.0 * collapseProgress)
                let backdropOpacity: Double = isFullscreen ? 1.0 : max(0, 1.0 - Double(collapseProgress) * 1.25)
                let detailsOpacity: Double = isFullscreen ? 0 : max(0, 1.0 - Double(collapseProgress) * 1.55)
                let miniBarOpacity: Double = isFullscreen ? 0 : max(0, min(1, (Double(collapseProgress) - 0.35) / 0.65))
                let controlsOpacity: Double = isFullscreen ? 1.0 : max(0, 1.0 - Double(collapseProgress) * 2.5)

                ZStack(alignment: .topLeading) {
                    if isFullscreen {
                        Color.black
                            .ignoresSafeArea()
                            .frame(width: w, height: h)
                    } else {
                        PineTheme.bg
                            .ignoresSafeArea()
                            .frame(width: w, height: h)
                            .opacity(backdropOpacity)
                            .allowsHitTesting(false)

                        if collapseProgress < 0.98 {
                            VStack(spacing: 0) {
                                Color.clear
                                    .frame(height: expandedVideoH)
                                watchDetailsScroll(for: item)
                                    .opacity(detailsRevealed ? detailsOpacity : 0)
                                    .offset(y: detailsRevealed ? 0 : 12)
                            }
                            .frame(width: w, height: h)
                            .allowsHitTesting(!isMinimized)
                        }

                        if miniBarOpacity > 0.01 {
                            VStack(spacing: 0) {
                                Spacer(minLength: 0)
                                minimizedBarBackground(for: item, height: miniBarH)
                                    .padding(.horizontal, 14)
                                    .padding(.bottom, bottomDockClearance)
                            }
                            .frame(width: w, height: h)
                            .opacity(miniBarOpacity)
                            .allowsHitTesting(isMinimized)
                            .gesture(miniPlayerDragGesture(travel: dragTravel))
                        }
                    }

                    // Single persistent media surface kept alive across Inline <-> Miniplayer <-> Fullscreen & PiP.
                    ZStack {
                        YouTubePlayerSurface(
                            videoID: item.id,
                            controller: playerController,
                            thumbnailURL: item.thumbnailURL
                        )
                        .allowsHitTesting(false)

                        if controlsOpacity > 0.02 {
                            unifiedPlayerControls(for: item, fullscreen: isFullscreen)
                                .opacity(controlsOpacity)
                        }
                    }
                    .frame(width: videoW, height: videoH)
                    .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
                    .offset(x: videoX, y: videoY)
                    .allowsHitTesting(!isMinimized)
                    .gesture(playerDismissDragGesture(travel: dragTravel), including: isFullscreen ? .none : .all)
                }
            }
            .ignoresSafeArea(edges: isFullscreen ? .all : [])
            .statusBarHidden(isFullscreen)
            .transition(.asymmetric(
                insertion: .move(edge: .bottom).combined(with: .opacity),
                removal: .move(edge: .bottom).combined(with: .opacity)
            ))
            .sheet(item: $videoToAddToPlaylist) { video in
                AddToPlaylistSheet(video: video, service: service)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .sheet(isPresented: $showDetailsSheet) {
                VideoDetailsSheet(item: item, service: service)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            }
            .onAppear {
                wireCallbacks(for: item)
                startOrSyncVideo(item)
                withAnimation(PineTheme.youtubeSpring) {
                    detailsRevealed = true
                }
                scheduleAutoHideControls()
            }
            .onChange(of: item.id) { _, _ in
                detailsRevealed = false
                isDescriptionExpanded = false
                showDetailsSheet = false
                showControls = true
                wireCallbacks(for: item)
                startOrSyncVideo(item)
                withAnimation(PineTheme.youtubeSpring) {
                    detailsRevealed = true
                }
                scheduleAutoHideControls()
            }
            .onChange(of: isFullscreen) { _, fullscreen in
                setPreferredOrientation(landscape: fullscreen)
                showControls = true
                if fullscreen {
                    scheduleAutoHideControls()
                } else {
                    scheduleAutoHideControls()
                }
            }
            .onDisappear {
                setSleepTimer(minutes: 0)
                hideControlsTask?.cancel()
                setPreferredOrientation(landscape: false)
                clearActiveController()
            }
        }
    }

    // MARK: - Interactive Drag Gestures

    private func playerDismissDragGesture(travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 16)
            .onChanged { value in
                guard !isMinimized, !isFullscreen else { return }
                if value.translation.height > 0 && abs(value.translation.height) >= abs(value.translation.width) * 0.85 {
                    dragOffsetY = value.translation.height
                }
            }
            .onEnded { value in
                guard !isMinimized, !isFullscreen else {
                    dragOffsetY = 0
                    return
                }
                let shouldMinimize = value.translation.height > min(96, travel * 0.24)
                    || value.predictedEndTranslation.height > 190
                withAnimation(PineTheme.youtubeSpring) {
                    if shouldMinimize {
                        PineHaptics.light()
                        isMinimized = true
                    }
                    dragOffsetY = 0
                }
            }
    }

    private func miniPlayerDragGesture(travel: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .onChanged { value in
                guard isMinimized, !isFullscreen else { return }
                if value.translation.height < 0 {
                    dragOffsetY = value.translation.height
                }
            }
            .onEnded { value in
                guard isMinimized, !isFullscreen else {
                    dragOffsetY = 0
                    return
                }
                let shouldExpand = value.translation.height < -60
                    || value.predictedEndTranslation.height < -130
                withAnimation(PineTheme.youtubeSpring) {
                    if shouldExpand {
                        PineHaptics.light()
                        isMinimized = false
                    }
                    dragOffsetY = 0
                }
            }
    }

    // MARK: - Single Unified Clean Control Overlay

    @ViewBuilder
    private func unifiedPlayerControls(for item: YouTubeVideoItem, fullscreen: Bool) -> some View {
        let maxDur = max(playerController.duration, 1.0)
        let displayedTime = isScrubbing ? scrubValue : min(playerController.currentTime, maxDur)
        let progressRatio = maxDur > 0 ? min(max(displayedTime / maxDur, 0), 1) : 0

        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(PineTheme.youtubeSpring) {
                        showControls.toggle()
                    }
                    if showControls {
                        scheduleAutoHideControls()
                    } else {
                        hideControlsTask?.cancel()
                    }
                }

            if let errorMessage = playerController.playerErrorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)
                    HStack(spacing: 12) {
                        Button("Thử lại") {
                            playerController.reloadCurrentVideo()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(PineTheme.lavenderButton)
                        .foregroundStyle(.black)

                        if fullscreen {
                            Button("Thoát toàn màn hình") {
                                withAnimation(PineTheme.youtubeSpring) {
                                    isFullscreen = false
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.86))
            } else if showControls {
                VStack(spacing: 0) {
                    // Subtle scrim top bar
                    HStack(spacing: 8) {
                        if fullscreen {
                            Button {
                                PineHaptics.light()
                                withAnimation(PineTheme.youtubeSpring) {
                                    isFullscreen = false
                                }
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 16, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 32, height: 32)
                                    .background(Color.black.opacity(0.42), in: Circle())
                            }
                            .accessibilityLabel("Thoát toàn màn hình")

                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.trailing, 8)
                                .layoutPriority(0)
                        } else {
                            Button {
                                PineHaptics.light()
                                withAnimation(PineTheme.youtubeSpring) {
                                    isMinimized = true
                                }
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(.white)
                                    .frame(width: 32, height: 32)
                                    .background(Color.black.opacity(0.42), in: Circle())
                            }
                            .accessibilityLabel("Thu nhỏ xuống trình phát nổi")
                        }

                        if sleepRemainingSeconds > 0 {
                            Label(
                                VaultPlaybackManager.formatTime(Double(sleepRemainingSeconds)),
                                systemImage: "timer"
                            )
                            .font(.caption2.bold().monospacedDigit())
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.55), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                        }

                        if !fullscreen {
                            Spacer(minLength: 8)
                        }

                        HStack(spacing: 8) {
                            // PiP toggle
                            Button {
                                PineHaptics.light()
                                playerController.togglePictureInPicture()
                                scheduleAutoHideControls()
                            } label: {
                                Image(systemName: playerController.isPiPActive ? "pip.exit" : "pip.enter")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(playerController.isPiPActive ? PineTheme.lavenderButton : .white)
                                    .frame(width: 32, height: 32)
                                    .background(Color.black.opacity(0.42), in: Circle())
                            }
                            .accessibilityLabel("Cửa sổ nổi PiP")

                            // Mute toggle
                            Button {
                                playerController.toggleMute()
                                scheduleAutoHideControls()
                            } label: {
                                Image(systemName: playerController.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(.system(size: 14, weight: .semibold))
                                    .foregroundStyle(playerController.isMuted ? PineTheme.crimson : .white)
                                    .frame(width: 32, height: 32)
                                    .background(Color.black.opacity(0.42), in: Circle())
                            }
                            .accessibilityLabel(playerController.isMuted ? "Bật tiếng" : "Tắt tiếng")

                            // Playback rate menu
                            Menu {
                                ForEach(YouTubePlayerController.supportedRates, id: \.self) { rate in
                                    Button {
                                        playerController.setPlaybackRate(rate)
                                        scheduleAutoHideControls()
                                    } label: {
                                        HStack {
                                            Text(formatRate(rate))
                                            if abs(playerController.playbackRate - rate) < 0.01 {
                                                Image(systemName: "checkmark")
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Text(formatRate(playerController.playbackRate))
                                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 8)
                                    .frame(height: 30)
                                    .background(Color.black.opacity(0.48), in: Capsule())
                            }

                            if !fullscreen {
                                Button {
                                    closePlayer()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 13, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 32, height: 32)
                                        .background(Color.black.opacity(0.42), in: Circle())
                                }
                                .accessibilityLabel("Đóng trình phát")
                            }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                    }
                    .padding(.horizontal, fullscreen ? 20 : 12)
                    .padding(.top, fullscreen ? 14 : 10)
                    .padding(.bottom, 12)
                    .background(
                        LinearGradient(
                            colors: [Color.black.opacity(0.72), Color.clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Spacer()

                    // Single center transport cluster
                    HStack(spacing: fullscreen ? 42 : 30) {
                        Button {
                            playerController.seekBy(-10)
                            scheduleAutoHideControls()
                        } label: {
                            Image(systemName: "gobackward.10")
                                .font(.system(size: fullscreen ? 28 : 22, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 46, height: 46)
                                .background(Color.black.opacity(0.45), in: Circle())
                        }
                        .accessibilityLabel("Tua lùi 10 giây")

                        Button {
                            PineHaptics.light()
                            playerController.togglePlayPause()
                            scheduleAutoHideControls()
                        } label: {
                            ZStack {
                                Circle()
                                    .fill(Color.black.opacity(0.55))
                                    .frame(width: fullscreen ? 66 : 54, height: fullscreen ? 66 : 54)

                                if playerController.isBuffering && !playerController.isPlaying {
                                    ProgressView()
                                        .tint(.white)
                                } else {
                                    Image(systemName: playerController.isPlaying ? "pause.fill" : "play.fill")
                                        .font(.system(size: fullscreen ? 28 : 24, weight: .bold))
                                        .foregroundStyle(.white)
                                        .offset(x: playerController.isPlaying ? 0 : 1.5)
                                }
                            }
                        }
                        .accessibilityLabel(playerController.isPlaying ? "Tạm dừng" : "Phát")

                        Button {
                            playerController.seekBy(10)
                            scheduleAutoHideControls()
                        } label: {
                            Image(systemName: "goforward.10")
                                .font(.system(size: fullscreen ? 28 : 22, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 46, height: 46)
                                .background(Color.black.opacity(0.45), in: Circle())
                        }
                        .accessibilityLabel("Tua tới 10 giây")
                    }

                    Spacer()

                    // Single bottom scrubber + time + fullscreen toggle
                    VStack(spacing: 4) {
                        Slider(
                            value: Binding(
                                get: { displayedTime },
                                set: { scrubValue = $0 }
                            ),
                            in: 0...maxDur,
                            onEditingChanged: { editing in
                                if editing {
                                    scrubValue = playerController.currentTime
                                    isScrubbing = true
                                    playerController.beginSeeking()
                                    hideControlsTask?.cancel()
                                } else {
                                    isScrubbing = false
                                    playerController.endSeeking(at: scrubValue)
                                    scheduleAutoHideControls()
                                }
                            }
                        )
                        .tint(PineTheme.crimson)

                        HStack(spacing: 12) {
                            Text("\(VaultPlaybackManager.formatTime(displayedTime)) / \(VaultPlaybackManager.formatTime(playerController.duration))")
                                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.92))

                            Spacer()

                            Button {
                                PineHaptics.light()
                                withAnimation(PineTheme.youtubeSpring) {
                                    isFullscreen.toggle()
                                }
                            } label: {
                                Image(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 30, height: 28)
                            }
                            .accessibilityLabel(fullscreen ? "Thoát toàn màn hình" : "Toàn màn hình")
                        }
                    }
                    .padding(.horizontal, fullscreen ? 20 : 12)
                    .padding(.top, 14)
                    .padding(.bottom, fullscreen ? 18 : 8)
                    .background(
                        LinearGradient(
                            colors: [Color.clear, Color.black.opacity(0.78)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                }
                .transition(.opacity)
            } else {
                VStack {
                    Spacer()
                    ZStack(alignment: .leading) {
                        Rectangle()
                            .fill(Color.white.opacity(0.22))
                            .frame(height: 2.5)
                        GeometryReader { barGeo in
                            Rectangle()
                                .fill(PineTheme.crimson)
                                .frame(width: barGeo.size.width * progressRatio, height: 2.5)
                        }
                        .frame(height: 2.5)
                    }
                }
                .allowsHitTesting(false)
            }

            if !showControls && playerController.isBuffering && !playerController.isPlaying && playerController.playerErrorMessage == nil {
                ProgressView()
                    .tint(.white)
                    .padding(12)
                    .background(Color.black.opacity(0.55), in: Circle())
                    .allowsHitTesting(false)
            }

            if let pipHint = playerController.pipHintMessage, !pipHint.isEmpty {
                VStack {
                    Spacer()
                    Text(pipHint)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.black.opacity(0.78), in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(0.18), lineWidth: 0.7)
                        )
                        .padding(.horizontal, 16)
                        .padding(.bottom, showControls ? 64 : 16)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
    }

    // MARK: - Video Details & Actions

    private func watchDetailsScroll(for item: YouTubeVideoItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                videoTitleBlock(for: item)
                channelRow(for: item)
                actionPillsRow(for: item)
                if !service.watchQueue.isEmpty {
                    queueCard
                }
                collapsibleDescriptionCard(for: item)
                recommendedSection(for: item)
            }
            .padding(.top, 14)
            .padding(.bottom, 32)
        }
        .background(PineTheme.bg)
    }

    private func videoTitleBlock(for item: YouTubeVideoItem) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.title)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(3)

            let metaParts = [
                item.viewCountText,
                YouTubeService.formatRelativeTime(item.publishedAt),
                item.category,
            ].compactMap { $0 }.filter { !$0.isEmpty }

            if !metaParts.isEmpty {
                Text(metaParts.joined(separator: " · "))
                    .font(.system(size: 12.5))
                    .foregroundStyle(PineTheme.subtleText)
            }
        }
        .padding(.horizontal, 16)
    }

    private func channelRow(for item: YouTubeVideoItem) -> some View {
        HStack(spacing: 10) {
            ChannelAvatarView(
                name: item.channelTitle,
                size: 38,
                imageURL: service.avatarURL(for: item.channelId) ?? item.channelAvatarURL
            )

            Text(item.channelTitle)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)

            Spacer()

            if let cid = item.channelId, !cid.isEmpty {
                let subscribed = service.isSubscribed(channelId: cid)
                Button {
                    PineHaptics.light()
                    service.toggleSubscription(channelId: cid, name: item.channelTitle)
                } label: {
                    Text(subscribed ? "Đã đăng ký" : "Đăng ký")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(subscribed ? .white : .black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(subscribed ? PineTheme.pill : Color.white)
                        .clipShape(Capsule())
                }
            }
        }
        .padding(.horizontal, 16)
    }

    private func actionPillsRow(for item: YouTubeVideoItem) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    PineHaptics.light()
                    service.toggleFavorite(item)
                } label: {
                    Label(
                        "Thích",
                        systemImage: service.isFavorite(item) ? "hand.thumbsup.fill" : "hand.thumbsup"
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(service.isFavorite(item) ? PineTheme.lavenderButton : .white)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(PineTheme.pill)
                    .clipShape(Capsule())
                }

                Button {
                    PineHaptics.light()
                    videoToAddToPlaylist = item
                } label: {
                    Label("Lưu", systemImage: "bookmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(PineTheme.pill)
                        .clipShape(Capsule())
                }

                Button {
                    PineHaptics.light()
                    service.enqueue(item)
                } label: {
                    Label("Xem sau", systemImage: "clock")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(PineTheme.pill)
                        .clipShape(Capsule())
                }

                Button {
                    PineHaptics.light()
                    playerController.togglePictureInPicture()
                } label: {
                    Label(
                        playerController.isPiPActive ? "Thoát Cửa sổ nổi" : "Cửa sổ nổi",
                        systemImage: playerController.isPiPActive ? "pip.exit" : "pip.enter"
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(playerController.isPiPActive ? PineTheme.lavenderButton : .white)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(PineTheme.pill)
                    .clipShape(Capsule())
                }

                Menu {
                    Button("Tắt hẹn giờ") {
                        setSleepTimer(minutes: 0)
                    }
                    ForEach([15, 30, 45, 60], id: \.self) { mins in
                        Button("\(mins) phút") {
                            setSleepTimer(minutes: mins)
                        }
                    }
                } label: {
                    Label(
                        sleepRemainingSeconds > 0
                            ? VaultPlaybackManager.formatTime(Double(sleepRemainingSeconds))
                            : "Hẹn tắt",
                        systemImage: sleepRemainingSeconds > 0 ? "timer" : "moon"
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(sleepRemainingSeconds > 0 ? .orange : .white)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(PineTheme.pill)
                    .clipShape(Capsule())
                }

                Menu {
                    ForEach(YouTubePlayerController.supportedRates, id: \.self) { rate in
                        Button {
                            playerController.setPlaybackRate(rate)
                        } label: {
                            HStack {
                                Text(formatRate(rate))
                                if abs(playerController.playbackRate - rate) < 0.01 {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Label(
                        abs(playerController.playbackRate - 1.0) < 0.01
                            ? "Tốc độ"
                            : formatRate(playerController.playbackRate),
                        systemImage: "speedometer"
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(PineTheme.pill)
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func collapsibleDescriptionCard(for item: YouTubeVideoItem) -> some View {
        let rawDesc = item.descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let displayDesc = rawDesc.isEmpty ? "Chưa có mô tả chi tiết cho video này." : rawDesc

        return Button {
            PineHaptics.light()
            showDetailsSheet = true
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Mô tả video")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(isDescriptionExpanded ? "Thu gọn" : "Xem thêm")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PineTheme.lavenderButton)
                }

                Text(displayDesc)
                    .font(.system(size: 13))
                    .foregroundStyle(PineTheme.subtleText)
                    .lineLimit(isDescriptionExpanded ? nil : 2)
                    .multilineTextAlignment(.leading)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PineTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
    }

    private var queueCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Hàng đợi Xem sau (\(service.watchQueue.count))")
                    .font(.subheadline.bold())
                    .foregroundStyle(.white)
                Spacer()
                Button("Xóa") {
                    service.clearQueue()
                }
                .font(.caption.bold())
                .foregroundStyle(PineTheme.lavenderButton)
            }

            ForEach(Array(service.watchQueue.prefix(5).enumerated()), id: \.element.id) { index, queued in
                HStack(spacing: 10) {
                    Button {
                        if service.watchQueue.indices.contains(index) {
                            service.removeFromQueue(at: IndexSet(integer: index))
                        }
                        playNextInsideWatch(queued)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "play.fill")
                                .font(.caption)
                                .foregroundStyle(.white)
                            Text(queued.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Spacer()
                        }
                    }
                    Button {
                        service.removeFromQueue(at: IndexSet(integer: index))
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(PineTheme.subtleText)
                    }
                }
            }
        }
        .padding(12)
        .background(PineTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func recommendedSection(for item: YouTubeVideoItem) -> some View {
        let upNext = Array(service.recommendedNext(excluding: item.id).prefix(10))
        if !upNext.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Divider()
                    .overlay(PineTheme.divider)
                    .padding(.vertical, 2)

                Text("Đề xuất tiếp theo")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)

                LazyVStack(spacing: 18) {
                    ForEach(upNext) { rec in
                        YouTubeFeedCard(
                            item: rec,
                            service: service,
                            onTap: {
                                playNextInsideWatch(rec)
                            },
                            onSaveToPlaylist: { chosen in
                                videoToAddToPlaylist = chosen
                            }
                        )
                    }
                }
            }
        }
    }

    private func minimizedBarBackground(for item: YouTubeVideoItem, height: CGFloat) -> some View {
        HStack(spacing: 10) {
            Color.clear
                .frame(width: 104, height: 58)

            Button {
                PineHaptics.light()
                withAnimation(PineTheme.youtubeSpring) {
                    isMinimized = false
                }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(item.channelTitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(PineTheme.subtleText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                PineHaptics.light()
                playerController.togglePlayPause()
            } label: {
                Image(systemName: playerController.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playerController.isPlaying ? "Tạm dừng" : "Tiếp tục phát")

            Button {
                closePlayer()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(PineTheme.subtleText)
                    .frame(width: 30, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Đóng trình phát nổi")
        }
        .padding(.horizontal, 6)
        .frame(height: height)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .background(Color(red: 0.10, green: 0.10, blue: 0.12).opacity(0.86), in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.white.opacity(0.15), lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.55), radius: 12, y: 4)
        .contentShape(Rectangle())
        .onTapGesture {
            PineHaptics.light()
            withAnimation(PineTheme.youtubeSpring) {
                isMinimized = false
            }
        }
    }

    // MARK: - Player Lifecycle & Remote Track Routing

    private func startOrSyncVideo(_ item: YouTubeVideoItem) {
        VaultPlaybackManager.shared.activeYouTubeController = playerController
        playerController.canGoNext = !service.watchQueue.isEmpty || !service.recommendedNext(excluding: item.id).isEmpty
        playerController.canGoPrevious = !previousVideos.isEmpty

        if playerController.currentVideoID != item.id {
            playerController.loadVideo(
                id: item.id,
                title: item.title,
                channel: item.channelTitle,
                thumbnailURL: item.thumbnailURL,
                vaultOrigin: vault?.normalizedOriginURL()
            )
        } else {
            playerController.setActiveMetadata(
                title: item.title,
                channel: item.channelTitle,
                thumbnailURL: item.thumbnailURL
            )
        }
    }

    private func clearActiveController() {
        if VaultPlaybackManager.shared.activeYouTubeController === playerController {
            VaultPlaybackManager.shared.activeYouTubeController = nil
        }
        playerController.clearNowPlaying()
    }

    private func scheduleAutoHideControls() {
        hideControlsTask?.cancel()
        hideControlsTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            if !Task.isCancelled && playerController.isPlaying && !isScrubbing {
                withAnimation(PineTheme.youtubeSpring) {
                    showControls = false
                }
            }
        }
    }

    private func wireCallbacks(for item: YouTubeVideoItem) {
        playerController.onVideoEnded = {
            if let nextQueued = service.popNextFromQueue() {
                playNextInsideWatch(nextQueued)
            } else if let upNext = service.recommendedNext(excluding: item.id).first {
                playNextInsideWatch(upNext)
            }
        }

        playerController.onNextTrack = {
            if let nextQueued = service.popNextFromQueue() {
                playNextInsideWatch(nextQueued)
            } else if let upNext = service.recommendedNext(excluding: item.id).first {
                playNextInsideWatch(upNext)
            }
        }

        playerController.onPreviousTrack = {
            playPreviousInsideWatch()
        }

        playerController.onRestoreFromPiP = {
            withAnimation(PineTheme.youtubeSpring) {
                isMinimized = false
            }
        }
    }

    private func playNextInsideWatch(_ nextItem: YouTubeVideoItem) {
        if let current = activeVideo, current.id != nextItem.id {
            previousVideos.append(current)
            if previousVideos.count > 20 {
                previousVideos.removeFirst(previousVideos.count - 20)
            }
        }
        VaultPlaybackManager.shared.pause()
        service.recordPlay(nextItem)
        isDescriptionExpanded = false
        showDetailsSheet = false
        withAnimation(PineTheme.youtubeSpring) {
            isMinimized = false
            activeVideo = nextItem
        }
    }

    private func playPreviousInsideWatch() {
        guard let prev = previousVideos.popLast() else {
            playerController.seekTo(0)
            return
        }
        VaultPlaybackManager.shared.pause()
        service.recordPlay(prev)
        isDescriptionExpanded = false
        showDetailsSheet = false
        withAnimation(PineTheme.youtubeSpring) {
            isMinimized = false
            activeVideo = prev
        }
    }

    private func closePlayer() {
        setSleepTimer(minutes: 0)
        hideControlsTask?.cancel()
        setPreferredOrientation(landscape: false)
        playerController.stopAndReset()
        clearActiveController()
        withAnimation(PineTheme.youtubeSpring) {
            isFullscreen = false
            isMinimized = false
            activeVideo = nil
        }
    }

    private func setPreferredOrientation(landscape: Bool) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            return
        }
        let prefs = UIWindowScene.GeometryPreferences.iOS(
            interfaceOrientations: landscape ? .landscape : .portrait
        )
        scene.requestGeometryUpdate(prefs) { _ in }
    }

    private func setSleepTimer(minutes: Int) {
        sleepTask?.cancel()
        sleepTask = nil
        if minutes <= 0 {
            sleepRemainingSeconds = 0
            return
        }
        sleepRemainingSeconds = minutes * 60
        sleepTask = Task { @MainActor in
            while !Task.isCancelled && sleepRemainingSeconds > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                if sleepRemainingSeconds > 0 {
                    sleepRemainingSeconds -= 1
                }
                if sleepRemainingSeconds == 0 {
                    closePlayer()
                    break
                }
            }
        }
    }

    private func formatRate(_ rate: Double) -> String {
        if abs(rate - Double(Int(rate))) < 0.01 {
            return String(format: "%.0fx", rate)
        }
        return String(format: "%.2gx", rate)
    }
}

private struct VideoDetailsSheet: View {
    let item: YouTubeVideoItem
    @ObservedObject var service: YouTubeService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.title)
                        .font(.title3.bold())
                        .foregroundStyle(.white)

                    HStack(spacing: 10) {
                        ChannelAvatarView(
                            name: item.channelTitle,
                            size: 36,
                            imageURL: service.avatarURL(for: item.channelId) ?? item.channelAvatarURL
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.channelTitle)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            let rel = YouTubeService.formatRelativeTime(item.publishedAt)
                            if let views = item.viewCountText, !views.isEmpty {
                                Text(rel.isEmpty ? views : "\(views) · \(rel)")
                                    .font(.caption)
                                    .foregroundStyle(PineTheme.subtleText)
                            } else if !rel.isEmpty {
                                Text(rel)
                                    .font(.caption)
                                    .foregroundStyle(PineTheme.subtleText)
                            }
                        }
                    }

                    Divider().overlay(PineTheme.divider)

                    let rawDesc = item.descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    Text(rawDesc.isEmpty ? "Video không có mô tả thêm." : rawDesc)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.9))
                        .textSelection(.enabled)
                }
                .padding()
            }
            .background(PineTheme.bg)
            .navigationTitle("Chi tiết video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") {
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}
