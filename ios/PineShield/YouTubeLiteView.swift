import SwiftUI

struct YouTubePlayerSheet: View {
    @Binding var activeVideo: YouTubeVideoItem?
    @ObservedObject var service: YouTubeService
    @ObservedObject var playerController: YouTubePlayerController
    @Environment(\.dismiss) private var dismiss

    @State private var sleepRemainingSeconds = 0
    @State private var sleepTask: Task<Void, Never>?
    @State private var videoToAddToPlaylist: YouTubeVideoItem?

    var body: some View {
        NavigationStack {
            Group {
                if let item = activeVideo {
                    VStack(spacing: 0) {
                        YouTubeEmbedWebView(videoID: item.id, controller: playerController)
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                            .background(Color.black)

                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                headerInfo(for: item)
                                controlsStrip
                                policyNote
                                queueSection
                            }
                            .padding(.vertical, 12)
                        }
                    }
                } else {
                    ContentUnavailableView(
                        "Chưa chọn video",
                        systemImage: "play.rectangle",
                        description: Text("Chọn video hoặc dán link YouTube để bắt đầu phát.")
                    )
                }
            }
            .navigationTitle("Trình phát YouTube Lite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Đóng") {
                        setSleepTimer(minutes: 0)
                        activeVideo = nil
                        dismiss()
                    }
                }
            }
            .sheet(item: $videoToAddToPlaylist) { video in
                AddToPlaylistSheet(video: video, service: service)
            }
            .onAppear {
                playerController.onVideoEnded = {
                    guard let nextItem = service.popNextFromQueue() else { return }
                    VaultPlaybackManager.shared.pause()
                    service.recordPlay(nextItem)
                    activeVideo = nextItem
                }
            }
            .onDisappear {
                setSleepTimer(minutes: 0)
            }
        }
    }

    private func headerInfo(for item: YouTubeVideoItem) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.headline)
                    .lineLimit(2)
                Text(item.channelTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()

            Button {
                videoToAddToPlaylist = item
            } label: {
                Image(systemName: "text.badge.plus")
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Lưu vào Playlist")

            Button {
                service.toggleFavorite(item)
            } label: {
                Image(systemName: service.isFavorite(item) ? "heart.fill" : "heart")
                    .foregroundStyle(service.isFavorite(item) ? .red : .secondary)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Yêu thích")
        }
        .padding(.horizontal)
    }

    private var controlsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Button {
                    playerController.seekBy(-10)
                } label: {
                    Label("-10s", systemImage: "gobackward.10")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)

                Button {
                    playerController.togglePlayPause()
                } label: {
                    Label(
                        playerController.isPlaying ? "Tạm dừng" : "Phát",
                        systemImage: playerController.isPlaying ? "pause.fill" : "play.fill"
                    )
                    .font(.caption.weight(.bold))
                }
                .buttonStyle(.borderedProminent)

                Button {
                    playerController.seekBy(10)
                } label: {
                    Label("+10s", systemImage: "goforward.10")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)

                if !service.watchQueue.isEmpty {
                    Button {
                        if let next = service.popNextFromQueue() {
                            VaultPlaybackManager.shared.pause()
                            service.recordPlay(next)
                            activeVideo = next
                        }
                    } label: {
                        Label("Tiếp (\(service.watchQueue.count))", systemImage: "forward.end.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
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
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)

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
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(sleepRemainingSeconds > 0 ? .orange : .secondary)
            }
            .padding(.horizontal)
        }
    }

    private var policyNote: some View {
        Text("Nhúng youtube-nocookie.com · Tắt màn hình YouTube tự dừng (muốn nghe nền như Spotify hãy phát video trong Kho 10 GB).")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal)
    }

    private var queueSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Hàng đợi xem tiếp (\(service.watchQueue.count))")
                    .font(.subheadline.bold())
                Spacer()
                if !service.watchQueue.isEmpty {
                    Button("Xóa tất cả", role: .destructive) {
                        service.clearQueue()
                    }
                    .font(.caption)
                }
            }
            .padding(.horizontal)

            if service.watchQueue.isEmpty {
                Text("Chưa có video nào trong Hàng đợi.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal)
            } else {
                ForEach(Array(service.watchQueue.enumerated()), id: \.element.id) { index, queued in
                    HStack(spacing: 10) {
                        Button {
                            if service.watchQueue.indices.contains(index) {
                                service.removeFromQueue(at: IndexSet(integer: index))
                            }
                            VaultPlaybackManager.shared.pause()
                            service.recordPlay(queued)
                            activeVideo = queued
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "play.circle")
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(queued.title)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(queued.channelTitle)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.plain)

                        Button {
                            service.removeFromQueue(at: IndexSet(integer: index))
                        } label: {
                            Image(systemName: "minus.circle")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 4)
                }
            }
        }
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
    }
}

struct YouTubeLiteView: View {
    @StateObject private var service = YouTubeService()
    @StateObject private var playerController = YouTubePlayerController()
    @State private var queryText = ""
    @State private var activeVideo: YouTubeVideoItem?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        TextField("Tìm hoặc dán link youtube.com / youtu.be", text: $queryText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .onSubmit {
                                openOrSearch()
                            }
                        Button("Mở") {
                            openOrSearch()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                Section("Lịch sử xem gần đây") {
                    ForEach(service.history) { item in
                        Button(item.title) {
                            VaultPlaybackManager.shared.pause()
                            service.recordPlay(item)
                            activeVideo = item
                        }
                    }
                }
            }
            .navigationTitle("YouTube Lite")
            .sheet(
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
        }
    }

    private func openOrSearch() {
        if let direct = service.resolveDirectLink(queryText) {
            VaultPlaybackManager.shared.pause()
            service.recordPlay(direct)
            activeVideo = direct
            return
        }
        Task {
            await service.search(query: queryText)
        }
    }
}
