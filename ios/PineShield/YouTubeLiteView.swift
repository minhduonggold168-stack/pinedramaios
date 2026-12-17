import SwiftUI

enum PineTheme {
    static let bg = Color(red: 0.04, green: 0.04, blue: 0.05)
    static let surface = Color(red: 0.11, green: 0.11, blue: 0.13)
    static let pill = Color(red: 0.16, green: 0.16, blue: 0.18)
    static let crimson = Color(red: 1.0, green: 0.08, blue: 0.24)
    static let lavenderButton = Color(red: 0.78, green: 0.85, blue: 1.0)
    static let emerald = Color(red: 0.18, green: 0.84, blue: 0.45)
    static let subtleText = Color(white: 0.65)
    static let divider = Color.white.opacity(0.08)
}

struct ChannelAvatarView: View {
    let name: String
    var size: CGFloat = 38

    private static let palette: [(Color, Color)] = [
        (Color(red: 0.92, green: 0.25, blue: 0.35), Color(red: 0.65, green: 0.10, blue: 0.28)),
        (Color(red: 0.18, green: 0.52, blue: 0.96), Color(red: 0.10, green: 0.30, blue: 0.74)),
        (Color(red: 0.14, green: 0.74, blue: 0.52), Color(red: 0.05, green: 0.48, blue: 0.36)),
        (Color(red: 0.64, green: 0.34, blue: 0.95), Color(red: 0.42, green: 0.16, blue: 0.72)),
        (Color(red: 0.95, green: 0.52, blue: 0.16), Color(red: 0.74, green: 0.28, blue: 0.08)),
    ]

    private var colors: (Color, Color) {
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return Self.palette[sum % Self.palette.count]
    }

    private var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "P" }
        return String(first).uppercased()
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [colors.0, colors.1],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Text(initial)
                .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
    }
}

struct YouTubeFeedCard: View {
    let item: YouTubeVideoItem
    @ObservedObject var service: YouTubeService
    let onTap: () -> Void
    let onSaveToPlaylist: (YouTubeVideoItem) -> Void

    private var subtitleLine: String {
        var parts: [String] = [item.channelTitle]
        if let views = item.viewCountText, !views.isEmpty {
            parts.append(views)
        }
        let rel = YouTubeService.formatRelativeTime(item.publishedAt)
        if !rel.isEmpty {
            parts.append(rel)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                Rectangle()
                    .fill(PineTheme.surface)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay {
                        AsyncImage(url: URL(string: item.thumbnailURL)) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .scaledToFill()
                            default:
                                PineTheme.surface
                            }
                        }
                    }
                    .clipped()

                if let dur = item.durationText, !dur.isEmpty {
                    Text(dur)
                        .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.82))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .padding(8)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)

            HStack(alignment: .top, spacing: 12) {
                ChannelAvatarView(name: item.channelTitle, size: 38)
                    .onTapGesture(perform: onTap)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(subtitleLine)
                        .font(.system(size: 12.5))
                        .foregroundStyle(PineTheme.subtleText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)

                Menu {
                    Button {
                        service.playNextInQueue(item)
                    } label: {
                        Label("Phát tiếp theo", systemImage: "text.insert")
                    }

                    Button {
                        service.enqueue(item)
                    } label: {
                        Label("Thêm vào Xem sau", systemImage: "clock")
                    }

                    Button {
                        onSaveToPlaylist(item)
                    } label: {
                        Label("Lưu vào Playlist", systemImage: "folder.badge.plus")
                    }

                    Button {
                        service.toggleFavorite(item)
                    } label: {
                        Label(
                            service.isFavorite(item) ? "Bỏ video đã thích" : "Thích video",
                            systemImage: service.isFavorite(item) ? "heart.slash" : "heart"
                        )
                    }

                    if let cid = item.channelId, !cid.isEmpty {
                        Button {
                            service.toggleSubscription(channelId: cid, name: item.channelTitle)
                        } label: {
                            Label(
                                service.isSubscribed(channelId: cid) ? "Hủy đăng ký kênh" : "Đăng ký kênh",
                                systemImage: service.isSubscribed(channelId: cid) ? "bell.slash" : "bell"
                            )
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(PineTheme.subtleText)
                        .rotationEffect(.degrees(90))
                        .frame(width: 30, height: 32)
                        .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
        .background(PineTheme.bg)
    }
}

struct YouTubePlayerSheet: View {
    @Binding var activeVideo: YouTubeVideoItem?
    @ObservedObject var service: YouTubeService
    @ObservedObject var playerController: YouTubePlayerController
    @Environment(\.dismiss) private var dismiss

    @State private var sleepRemainingSeconds = 0
    @State private var sleepTask: Task<Void, Never>?
    @State private var videoToAddToPlaylist: YouTubeVideoItem?

    var body: some View {
        VStack(spacing: 0) {
            if let item = activeVideo {
                topWatchBar
                YouTubeEmbedWebView(videoID: item.id, controller: playerController)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .background(Color.black)

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        videoHeader(for: item)
                        channelRow(for: item)
                        actionPillsRow(for: item)
                        if !service.watchQueue.isEmpty {
                            queueCard
                        }
                        policyFootnote
                        recommendedSection(for: item)
                    }
                    .padding(.vertical, 12)
                }
                .background(PineTheme.bg)
            } else {
                ContentUnavailableView(
                    "Chưa chọn video",
                    systemImage: "play.rectangle",
                    description: Text("Chọn video trên Trang chủ để bắt đầu xem.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(PineTheme.bg)
            }
        }
        .background(PineTheme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .sheet(item: $videoToAddToPlaylist) { video in
            AddToPlaylistSheet(video: video, service: service)
        }
        .onAppear {
            playerController.onVideoEnded = {
                guard let nextItem = service.popNextFromQueue() else { return }
                playInsideWatchScreen(nextItem)
            }
        }
        .onDisappear {
            setSleepTimer(minutes: 0)
        }
    }

    private var topWatchBar: some View {
        HStack {
            Button {
                setSleepTimer(minutes: 0)
                activeVideo = nil
                dismiss()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 16, weight: .bold))
                    Text("Thu gọn")
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.vertical, 6)
            }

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
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.black)
    }

    private func videoHeader(for item: YouTubeVideoItem) -> some View {
        VStack(alignment: .leading, spacing: 5) {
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
        .padding(.horizontal, 14)
    }

    private func channelRow(for item: YouTubeVideoItem) -> some View {
        HStack(spacing: 10) {
            ChannelAvatarView(name: item.channelTitle, size: 36)

            VStack(alignment: .leading, spacing: 1) {
                Text(item.channelTitle)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("youtube-nocookie.com")
                    .font(.system(size: 11.5))
                    .foregroundStyle(PineTheme.subtleText)
            }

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
        .padding(.horizontal, 14)
    }

    private func actionPillsRow(for item: YouTubeVideoItem) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    service.toggleFavorite(item)
                } label: {
                    Label(
                        service.isFavorite(item) ? "Đã thích" : "Thích",
                        systemImage: service.isFavorite(item) ? "hand.thumbsup.fill" : "hand.thumbsup"
                    )
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(service.isFavorite(item) ? PineTheme.lavenderButton : .white)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(PineTheme.pill)
                    .clipShape(Capsule())
                }

                Button {
                    videoToAddToPlaylist = item
                } label: {
                    Label("Lưu Playlist", systemImage: "bookmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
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
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(PineTheme.pill)
                        .clipShape(Capsule())
                }

                Button {
                    playerController.seekBy(-10)
                } label: {
                    Label("-10s", systemImage: "gobackward.10")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(PineTheme.pill)
                        .clipShape(Capsule())
                }

                Button {
                    playerController.togglePlayPause()
                } label: {
                    Image(systemName: playerController.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.white)
                        .clipShape(Capsule())
                }

                Button {
                    playerController.seekBy(10)
                } label: {
                    Label("+10s", systemImage: "goforward.10")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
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
                    Label(formatRate(playerController.playbackRate), systemImage: "speedometer")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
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
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(PineTheme.pill)
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 14)
        }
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
                        playInsideWatchScreen(queued)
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
        .padding(.horizontal, 14)
    }

    private var policyFootnote: some View {
        Text("Tắt màn hình YouTube sẽ tự tạm dừng theo chính sách YouTube · Để nghe nền tắt màn hình như Spotify, hãy phát video cá nhân trong Kho 10 GB.")
            .font(.caption2)
            .foregroundStyle(PineTheme.subtleText)
            .padding(.horizontal, 14)
    }

    @ViewBuilder
    private func recommendedSection(for item: YouTubeVideoItem) -> some View {
        let upNext = Array(service.recommendedNext(excluding: item.id).prefix(10))
        if !upNext.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Divider()
                    .overlay(PineTheme.divider)
                    .padding(.vertical, 4)

                Text("Đề xuất tiếp theo")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)

                LazyVStack(spacing: 18) {
                    ForEach(upNext) { rec in
                        YouTubeFeedCard(
                            item: rec,
                            service: service,
                            onTap: {
                                playInsideWatchScreen(rec)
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

    private func playInsideWatchScreen(_ nextItem: YouTubeVideoItem) {
        VaultPlaybackManager.shared.pause()
        service.recordPlay(nextItem)
        activeVideo = nextItem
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
                    activeVideo = nil
                    dismiss()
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

struct AddToPlaylistSheet: View {
    let video: YouTubeVideoItem
    @ObservedObject var service: YouTubeService
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Tạo nhanh Playlist mới") {
                    HStack {
                        TextField("Tên playlist...", text: $newName)
                        Button("Tạo & Thêm") {
                            if let created = service.createPlaylist(name: newName) {
                                service.add(video, toPlaylist: created.id)
                                newName = ""
                                dismiss()
                            }
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section("Chọn Playlist có sẵn") {
                    if service.playlists.isEmpty {
                        Text("Chưa có Playlist nào.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(service.playlists) { playlist in
                            Button {
                                service.add(video, toPlaylist: playlist.id)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(playlist.name)
                                    Spacer()
                                    if playlist.items.contains(where: { $0.id == video.id }) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                    } else {
                                        Text("\(playlist.items.count) video")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Lưu vào Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Đóng") {
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct YouTubeLiteView: View {
    @StateObject private var service = YouTubeService()
    @StateObject private var playerController = YouTubePlayerController()
    @State private var activeVideo: YouTubeVideoItem?
    @State private var videoToSave: YouTubeVideoItem?

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: 18) {
                    ForEach(service.homeFeed) { item in
                        YouTubeFeedCard(
                            item: item,
                            service: service,
                            onTap: {
                                VaultPlaybackManager.shared.pause()
                                service.recordPlay(item)
                                activeVideo = item
                            },
                            onSaveToPlaylist: { videoToSave = $0 }
                        )
                    }
                }
            }
            .background(PineTheme.bg)
            .navigationTitle("YouTube Lite")
            .fullScreenCover(
                isPresented: Binding(
                    get: { activeVideo != nil },
                    set: { if !$0 { activeVideo = nil } }
                )
            ) {
                YouTubePlayerSheet(
                    activeVideo: $activeVideo,
                    service: service,
                    playerController: playerController
                )
            }
            .sheet(item: $videoToSave) { video in
                AddToPlaylistSheet(video: video, service: service)
            }
            .task {
                await service.loadHomeFeed()
            }
        }
        .preferredColorScheme(.dark)
    }
}
