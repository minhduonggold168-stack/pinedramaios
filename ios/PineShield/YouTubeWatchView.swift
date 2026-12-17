import SwiftUI

struct YouTubeWatchOverlay: View {
    @Binding var activeVideo: YouTubeVideoItem?
    @Binding var isMinimized: Bool
    @ObservedObject var service: YouTubeService
    @ObservedObject var playerController: YouTubePlayerController
    let bottomDockClearance: CGFloat

    @State private var isFullscreen = false
    @State private var showFullscreenControls = true
    @State private var hideControlsTask: Task<Void, Never>?
    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0
    @State private var isDescriptionExpanded = false
    @State private var sleepRemainingSeconds = 0
    @State private var sleepTask: Task<Void, Never>?
    @State private var videoToAddToPlaylist: YouTubeVideoItem?

    var body: some View {
        if let item = activeVideo {
            GeometryReader { geo in
                let w = max(geo.size.width, 320)
                let h = max(geo.size.height, 480)
                let expandedVideoH = w * 9.0 / 16.0
                let topBarH: CGFloat = 44
                let miniBarH: CGFloat = 68
                let miniW: CGFloat = 104
                let miniH: CGFloat = 58

                let videoW = isMinimized ? miniW : w
                let videoH = isFullscreen ? h : (isMinimized ? miniH : expandedVideoH)
                let videoX: CGFloat = isMinimized ? 20 : 0
                let videoY: CGFloat = isFullscreen
                    ? 0
                    : (isMinimized ? max(0, h - bottomDockClearance - miniBarH + 5) : topBarH)

                ZStack(alignment: .topLeading) {
                    if !isMinimized && !isFullscreen {
                        PineTheme.bg
                            .ignoresSafeArea()
                            .frame(width: w, height: h)

                        VStack(spacing: 0) {
                            watchTopBar
                                .frame(height: topBarH)
                            Color.black
                                .frame(height: expandedVideoH)
                            nativeTransportBar
                            watchDetailsScroll(for: item)
                        }
                        .frame(width: w, height: h)
                        .gesture(
                            DragGesture(minimumDistance: 24)
                                .onEnded { value in
                                    if value.translation.height > 90 && abs(value.translation.width) < 80 {
                                        withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                                            isMinimized = true
                                        }
                                    }
                                }
                        )
                    } else if isFullscreen {
                        Color.black
                            .ignoresSafeArea()
                            .frame(width: w, height: h)
                    } else {
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            minimizedBarBackground(for: item, height: miniBarH)
                                .padding(.horizontal, 14)
                                .padding(.bottom, bottomDockClearance)
                        }
                        .frame(width: w, height: h)
                    }

                    // Single persistent WKWebView kept alive across Expanded <-> Mini <-> Fullscreen.
                    // Hit-testing disabled so users interact cleanly via native SwiftUI controls without
                    // triggering YouTube's corner logo, share links, or suggested pause overlays.
                    YouTubeEmbedWebView(videoID: item.id, controller: playerController)
                        .frame(width: videoW, height: videoH)
                        .clipShape(RoundedRectangle(cornerRadius: isMinimized ? 8 : 0))
                        .allowsHitTesting(false)
                        .offset(x: videoX, y: videoY)

                    if !isMinimized && !isFullscreen {
                        expandedVideoTouchAndStatusLayer(width: videoW, height: videoH)
                            .offset(x: videoX, y: videoY)
                    }

                    if isFullscreen {
                        fullscreenOverlayControls(for: item, width: w, height: h)
                    }
                }
            }
            .sheet(item: $videoToAddToPlaylist) { video in
                AddToPlaylistSheet(video: video, service: service)
            }
            .onAppear {
                wireOnEnded()
                syncActiveController(for: item)
            }
            .onChange(of: item.id) { _, _ in
                isDescriptionExpanded = false
                syncActiveController(for: item)
            }
            .onChange(of: isFullscreen) { _, fullscreen in
                if fullscreen {
                    showFullscreenControls = true
                    scheduleAutoHideFullscreenControls()
                } else {
                    hideControlsTask?.cancel()
                }
            }
            .onDisappear {
                setSleepTimer(minutes: 0)
                hideControlsTask?.cancel()
                clearActiveController()
            }
        }
    }

    private var watchTopBar: some View {
        HStack {
            Button {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                    isMinimized = true
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 16, weight: .bold))
                    Text("Thu nhỏ")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.vertical, 6)
            }
            .accessibilityLabel("Thu nhỏ xuống trình phát nổi")

            Spacer()

            if sleepRemainingSeconds > 0 {
                Label(
                    VaultPlaybackManager.formatTime(Double(sleepRemainingSeconds)),
                    systemImage: "timer"
                )
                .font(.caption.bold().monospacedDigit())
                .foregroundStyle(.orange)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(PineTheme.pill)
                .clipShape(Capsule())
            }

            Button {
                closePlayer()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(PineTheme.subtleText)
                    .frame(width: 32, height: 32)
            }
            .accessibilityLabel("Đóng trình phát YouTube")
        }
        .padding(.horizontal, 14)
        .background(Color.black)
    }

    private var nativeTransportBar: some View {
        let maxDur = max(playerController.duration, 1.0)
        let displayedTime = isScrubbing ? scrubValue : min(playerController.currentTime, maxDur)

        return VStack(spacing: 6) {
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
                    } else {
                        isScrubbing = false
                        playerController.seekTo(scrubValue)
                    }
                }
            )
            .tint(PineTheme.crimson)

            HStack(spacing: 14) {
                Text("\(VaultPlaybackManager.formatTime(displayedTime)) / \(VaultPlaybackManager.formatTime(playerController.duration))")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(PineTheme.subtleText)

                Spacer()

                Button {
                    playerController.seekBy(-10)
                } label: {
                    Image(systemName: "gobackward.10")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Tua lùi 10 giây")

                Button {
                    playerController.togglePlayPause()
                } label: {
                    Image(systemName: playerController.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                }
                .accessibilityLabel(playerController.isPlaying ? "Tạm dừng" : "Phát")

                Button {
                    playerController.seekBy(10)
                } label: {
                    Image(systemName: "goforward.10")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Tua tới 10 giây")

                Button {
                    playerController.toggleMute()
                } label: {
                    Image(systemName: playerController.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(playerController.isMuted ? PineTheme.crimson : .white)
                }
                .accessibilityLabel(playerController.isMuted ? "Bật tiếng" : "Tắt tiếng")

                Button {
                    playerController.requestPictureInPicture()
                } label: {
                    Image(systemName: "pip.enter")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Hình trong hình")

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isFullscreen = true
                    }
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                }
                .accessibilityLabel("Toàn màn hình")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(red: 0.06, green: 0.06, blue: 0.08))
    }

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
            .padding(.top, 12)
            .padding(.bottom, 28)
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
            withAnimation(.easeInOut(duration: 0.2)) {
                isDescriptionExpanded.toggle()
            }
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
                withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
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
        .background(Color(red: 0.11, green: 0.11, blue: 0.14).opacity(0.96), in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.5), radius: 12, y: 4)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.88)) {
                isMinimized = false
            }
        }
    }

    @ViewBuilder
    private func expandedVideoTouchAndStatusLayer(width: CGFloat, height: CGFloat) -> some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    if playerController.playerErrorMessage == nil {
                        playerController.togglePlayPause()
                    }
                }

            if let errorMessage = playerController.playerErrorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Button("Thử lại") {
                        playerController.reloadCurrentVideo()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PineTheme.lavenderButton)
                    .foregroundStyle(.black)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.84))
            } else if playerController.isBuffering && !playerController.isPlaying {
                ProgressView()
                    .tint(.white)
                    .padding(12)
                    .background(Color.black.opacity(0.55), in: Circle())
                    .allowsHitTesting(false)
            }
        }
        .frame(width: width, height: height)
    }

    private func fullscreenOverlayControls(for item: YouTubeVideoItem, width: CGFloat, height: CGFloat) -> some View {
        let maxDur = max(playerController.duration, 1.0)
        let displayedTime = isScrubbing ? scrubValue : min(playerController.currentTime, maxDur)

        return ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showFullscreenControls.toggle()
                    }
                    if showFullscreenControls {
                        scheduleAutoHideFullscreenControls()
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
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    HStack(spacing: 12) {
                        Button("Thử lại") {
                            playerController.reloadCurrentVideo()
                        }
                        .buttonStyle(.borderedProminent)
                        Button("Thoát toàn màn hình") {
                            isFullscreen = false
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black.opacity(0.85))
            } else if showFullscreenControls {
                VStack(spacing: 0) {
                    // Top bar
                    HStack(spacing: 12) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Spacer()

                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                isFullscreen = false
                            }
                        } label: {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(10)
                                .background(Color.black.opacity(0.65))
                                .clipShape(Circle())
                        }
                        .accessibilityLabel("Thoát toàn màn hình")
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 10)
                    .background(
                        LinearGradient(
                            colors: [Color.black.opacity(0.78), Color.clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    Spacer()

                    // Center transport controls (never overlaps bottom YouTube watermark/shelf)
                    HStack(spacing: 34) {
                        Button {
                            playerController.seekBy(-10)
                            scheduleAutoHideFullscreenControls()
                        } label: {
                            Image(systemName: "gobackward.10")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(12)
                                .background(Color.black.opacity(0.5))
                                .clipShape(Circle())
                        }

                        Button {
                            playerController.togglePlayPause()
                            scheduleAutoHideFullscreenControls()
                        } label: {
                            Image(systemName: playerController.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                                .font(.system(size: 56))
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.65), radius: 8)
                        }

                        Button {
                            playerController.seekBy(10)
                            scheduleAutoHideFullscreenControls()
                        } label: {
                            Image(systemName: "goforward.10")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(12)
                                .background(Color.black.opacity(0.5))
                                .clipShape(Circle())
                        }
                    }

                    Spacer()

                    // Dedicated opaque bottom dock for scrubber, time, mute, speed, PiP
                    VStack(spacing: 6) {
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
                                    hideControlsTask?.cancel()
                                } else {
                                    isScrubbing = false
                                    playerController.seekTo(scrubValue)
                                    scheduleAutoHideFullscreenControls()
                                }
                            }
                        )
                        .tint(PineTheme.crimson)

                        HStack(spacing: 16) {
                            Text("\(VaultPlaybackManager.formatTime(displayedTime)) / \(VaultPlaybackManager.formatTime(playerController.duration))")
                                .font(.system(size: 12, weight: .medium).monospacedDigit())
                                .foregroundStyle(.white.opacity(0.9))

                            Spacer()

                            Menu {
                                ForEach(YouTubePlayerController.supportedRates, id: \.self) { rate in
                                    Button {
                                        playerController.setPlaybackRate(rate)
                                        scheduleAutoHideFullscreenControls()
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
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(Color.white.opacity(0.16))
                                    .clipShape(Capsule())
                            }

                            Button {
                                playerController.toggleMute()
                                scheduleAutoHideFullscreenControls()
                            } label: {
                                Image(systemName: playerController.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(playerController.isMuted ? PineTheme.crimson : .white)
                            }

                            Button {
                                playerController.requestPictureInPicture()
                            } label: {
                                Image(systemName: "pip.enter")
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 16)
                    .background(Color.black.opacity(0.88))
                }
            }
        }
        .frame(width: width, height: height)
    }

    private func syncActiveController(for item: YouTubeVideoItem) {
        VaultPlaybackManager.shared.activeYouTubeController = playerController
        playerController.setActiveMetadata(title: item.title, channel: item.channelTitle)
    }

    private func clearActiveController() {
        if VaultPlaybackManager.shared.activeYouTubeController === playerController {
            VaultPlaybackManager.shared.activeYouTubeController = nil
        }
        playerController.clearNowPlaying()
    }

    private func scheduleAutoHideFullscreenControls() {
        hideControlsTask?.cancel()
        hideControlsTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if !Task.isCancelled && isFullscreen && playerController.isPlaying && !isScrubbing {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showFullscreenControls = false
                }
            }
        }
    }

    private func wireOnEnded() {
        playerController.onVideoEnded = {
            guard let nextItem = service.popNextFromQueue() else { return }
            playNextInsideWatch(nextItem)
        }
    }

    private func playNextInsideWatch(_ nextItem: YouTubeVideoItem) {
        VaultPlaybackManager.shared.pause()
        service.recordPlay(nextItem)
        isDescriptionExpanded = false
        activeVideo = nextItem
    }

    private func closePlayer() {
        setSleepTimer(minutes: 0)
        hideControlsTask?.cancel()
        playerController.pause()
        clearActiveController()
        isFullscreen = false
        isMinimized = false
        activeVideo = nil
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
