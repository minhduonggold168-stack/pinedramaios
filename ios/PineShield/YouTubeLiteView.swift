import SwiftUI

private enum YouTubeTabSection: String, CaseIterable, Identifiable {
    case search = "Tìm"
    case queue = "Hàng đợi"
    case playlists = "Playlist"
    case favorites = "Thích"
    case history = "Lịch sử"

    var id: String { rawValue }
}

struct YouTubeLiteView: View {
    @StateObject private var service = YouTubeService()
    @StateObject private var playerController = YouTubePlayerController()

    @State private var queryText = ""
    @State private var selectedTab: YouTubeTabSection = .search
    @State private var activeVideo: YouTubeVideoItem?
    @State private var showSettingsSheet = false

    @State private var videoToAddToPlaylist: YouTubeVideoItem?
    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistName = ""
    @State private var selectedPlaylistID: String?

    @State private var sleepRemainingSeconds = 0
    @State private var sleepTask: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let current = activeVideo {
                    playerHeader(for: current)
                }

                List {
                    searchBoxSection
                    resultsListSection
                }
            }
            .navigationTitle("YouTube Lite")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "key.fill")
                    }
                    .accessibilityLabel("Cài đặt YouTube API Key")
                }
            }
            .onAppear {
                playerController.onVideoEnded = { [weak service] in
                    guard let service, let nextItem = service.popNextFromQueue() else { return }
                    openVideo(nextItem)
                }
            }
            .onDisappear {
                setSleepTimer(minutes: 0)
            }
            .sheet(isPresented: $showSettingsSheet) {
                YouTubeAPISettingsSheet(service: service)
            }
            .sheet(item: $videoToAddToPlaylist) { item in
                AddToPlaylistSheet(video: item, service: service)
            }
            .alert("Tạo Playlist mới", isPresented: $showNewPlaylistAlert) {
                TextField("Tên playlist (vd: Nhạc Chill)", text: $newPlaylistName)
                Button("Hủy", role: .cancel) {
                    newPlaylistName = ""
                }
                Button("Tạo") {
                    if let created = service.createPlaylist(name: newPlaylistName) {
                        selectedPlaylistID = created.id
                    }
                    newPlaylistName = ""
                }
            }
        }
    }

    private func playerHeader(for item: YouTubeVideoItem) -> some View {
        VStack(spacing: 0) {
            YouTubeEmbedWebView(videoID: item.id, controller: playerController)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .background(Color.black)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.subheadline.bold())
                            .lineLimit(1)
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

                    Button {
                        setSleepTimer(minutes: 0)
                        activeVideo = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Đóng trình phát để giải phóng RAM")
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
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
                            Image(systemName: playerController.isPlaying ? "pause.fill" : "play.fill")
                                .font(.caption.bold())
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
                                    openVideo(next)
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
                }

                Text("Nhúng youtube-nocookie.com · Tắt màn hình YouTube tự dừng (muốn nghe nền như Spotify hãy dùng Tab Kho Video).")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemBackground))
        }
    }

    private var searchBoxSection: some View {
        Section {
            HStack {
                TextField("Tìm hoặc dán link youtube.com / youtu.be", text: $queryText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit {
                        triggerSearchOrOpen()
                    }
                Button("Mở") {
                    triggerSearchOrOpen()
                }
                .buttonStyle(.borderedProminent)
                .disabled(service.isSearching)
            }

            if service.isSearching {
                HStack {
                    ProgressView()
                    Text("Đang tìm video...")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let errorMessage = service.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var resultsListSection: some View {
        Section {
            Picker("Danh sách", selection: $selectedTab) {
                ForEach(YouTubeTabSection.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            switch selectedTab {
            case .search:
                videoListContent(service.searchResults, emptyText: emptyMessage)
            case .queue:
                queueTabContent
            case .playlists:
                playlistsTabContent
            case .favorites:
                videoListContent(service.favorites, emptyText: emptyMessage)
            case .history:
                videoListContent(service.history, emptyText: emptyMessage)
                if !service.history.isEmpty {
                    Button("Xóa lịch sử xem", role: .destructive) {
                        service.clearHistory()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func videoListContent(_ items: [YouTubeVideoItem], emptyText: String) -> some View {
        if items.isEmpty {
            Text(emptyText)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            ForEach(items) { item in
                videoRow(item)
            }
        }
    }

    @ViewBuilder
    private var queueTabContent: some View {
        if service.watchQueue.isEmpty {
            Text("Chưa có video nào trong Hàng đợi. Vuốt sang phải hoặc giữ vào video bất kỳ để thêm.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            ForEach(Array(service.watchQueue.enumerated()), id: \.element.id) { index, item in
                videoRow(item) {
                    if service.watchQueue.indices.contains(index) {
                        service.removeFromQueue(at: IndexSet(integer: index))
                    }
                    openVideo(item)
                }
            }
            .onDelete { offsets in
                service.removeFromQueue(at: offsets)
            }

            Button("Xóa toàn bộ Hàng đợi", role: .destructive) {
                service.clearQueue()
            }
        }
    }

    @ViewBuilder
    private var playlistsTabContent: some View {
        if let playlistID = selectedPlaylistID,
           let playlist = service.playlists.first(where: { $0.id == playlistID }) {
            HStack {
                Button {
                    selectedPlaylistID = nil
                } label: {
                    Label("Tất cả Playlist", systemImage: "chevron.left")
                        .font(.caption.bold())
                }
                .buttonStyle(.bordered)

                Spacer()

                if !playlist.items.isEmpty {
                    Button {
                        if let first = service.loadPlaylistIntoQueue(playlist) {
                            openVideo(first)
                        }
                    } label: {
                        Label("Phát cả Playlist", systemImage: "play.fill")
                            .font(.caption.bold())
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            Text("\(playlist.name) (\(playlist.items.count) video)")
                .font(.headline)

            if playlist.items.isEmpty {
                Text("Playlist này đang trống. Hãy chọn \"Lưu vào Playlist\" ở video bất kỳ.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(playlist.items) { item in
                    videoRow(item)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                service.remove(videoID: item.id, fromPlaylist: playlist.id)
                            } label: {
                                Label("Xóa", systemImage: "trash")
                            }
                        }
                }
            }
        } else {
            Button {
                showNewPlaylistAlert = true
            } label: {
                Label("Tạo Playlist mới", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
            }

            if service.playlists.isEmpty {
                Text("Bạn chưa có Playlist nào. Tạo Playlist để gom nhạc, bài giảng hoặc video yêu thích.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(service.playlists) { playlist in
                    HStack {
                        Button {
                            selectedPlaylistID = playlist.id
                        } label: {
                            HStack {
                                Image(systemName: "music.note.list")
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(playlist.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("\(playlist.items.count) video")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            service.deletePlaylist(id: playlist.id)
                        } label: {
                            Label("Xóa Playlist", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private func videoRow(_ item: YouTubeVideoItem, onTap: (() -> Void)? = nil) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: URL(string: item.thumbnailURL)) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                default:
                    Color.gray.opacity(0.25)
                }
            }
            .frame(width: 96, height: 54)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(activeVideo?.id == item.id ? .blue : .primary)
                    .lineLimit(2)
                Text(item.channelTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if let onTap {
                onTap()
            } else {
                openVideo(item)
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                service.playNextInQueue(item)
            } label: {
                Label("Phát tiếp", systemImage: "text.insert")
            }
            .tint(.indigo)

            Button {
                service.enqueue(item)
            } label: {
                Label("Hàng đợi", systemImage: "text.badge.plus")
            }
            .tint(.blue)
        }
        .contextMenu {
            Button {
                service.playNextInQueue(item)
            } label: {
                Label("Phát tiếp theo", systemImage: "text.insert")
            }

            Button {
                service.enqueue(item)
            } label: {
                Label("Thêm vào Hàng đợi", systemImage: "text.badge.plus")
            }

            Button {
                videoToAddToPlaylist = item
            } label: {
                Label("Lưu vào Playlist", systemImage: "folder.badge.plus")
            }

            Button {
                service.toggleFavorite(item)
            } label: {
                Label(
                    service.isFavorite(item) ? "Bỏ yêu thích" : "Thêm vào Yêu thích",
                    systemImage: service.isFavorite(item) ? "heart.slash" : "heart"
                )
            }
        }
    }

    private var emptyMessage: String {
        switch selectedTab {
        case .search:
            return "Dán bất kỳ link YouTube nào (youtube.com / youtu.be / Shorts) để phát ngay không cần API Key, hoặc nhập API Key ở góc trên để tìm kiếm."
        case .queue:
            return "Hàng đợi đang trống."
        case .playlists:
            return "Chưa có Playlist nào."
        case .favorites:
            return "Chưa có video yêu thích nào."
        case .history:
            return "Chưa có lịch sử xem."
        }
    }

    private func openVideo(_ item: YouTubeVideoItem) {
        VaultPlaybackManager.shared.pause()
        activeVideo = item
        service.recordPlay(item)
    }

    private func triggerSearchOrOpen() {
        if let direct = service.resolveDirectLink(queryText) {
            openVideo(direct)
            return
        }
        selectedTab = .search
        Task {
            await service.search(query: queryText)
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

private struct AddToPlaylistSheet: View {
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

private struct YouTubeAPISettingsSheet: View {
    @ObservedObject var service: YouTubeService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("YouTube Data API v3 Key (Miễn phí)") {
                    SecureField("AIzaSy...", text: $service.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text(
                        "Không bắt buộc nếu bạn chỉ dán link YouTube trực tiếp. " +
                        "Nếu muốn tìm kiếm bằng từ khóa ngay trong app mà không mở web youtube.com nặng nề, hãy tạo API Key miễn phí (10.000 đơn vị/ngày) trên Google Cloud Console."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                Section("Tối ưu pin & phạm vi chính thống") {
                    Text(
                        "• Giao diện tìm kiếm, Playlist, Hàng đợi và lịch sử viết 100% bằng SwiftUI native để giảm tải CPU/RAM.\n" +
                        "• Trình phát dùng khung nhúng chính thống youtube-nocookie.com + YouTube IFrame Player API kết hợp WKContentRuleListStore và giải phóng WebView ngay khi đóng hoặc hết giờ hẹn tắt.\n" +
                        "• Không giả mạo ứng dụng để vượt quyền lợi YouTube Premium."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Cài đặt YouTube Lite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") {
                        dismiss()
                    }
                }
            }
        }
    }
}
