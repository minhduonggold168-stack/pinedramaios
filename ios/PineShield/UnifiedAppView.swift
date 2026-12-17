import SwiftUI
import UIKit

enum UnifiedTab: Hashable {
    case home
    case library
    case settings
}

enum UnifiedLibraryFilter: String, CaseIterable, Identifiable {
    case vault = "Kho 10GB"
    case offline = "Offline"
    case playlists = "Playlist"
    case queue = "Hàng đợi"
    case favorites = "Yêu thích"
    case history = "Lịch sử"

    var id: String { rawValue }
}

struct UnifiedAppRootView: View {
    @StateObject private var vault = VaultService()
    @StateObject private var youtube = YouTubeService()
    @StateObject private var ytPlayer = YouTubePlayerController()
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    @State private var selectedTab: UnifiedTab = .home
    @State private var libraryFilter: UnifiedLibraryFilter = .vault
    @State private var activeYouTubeVideo: YouTubeVideoItem?
    @State private var showUploadSheet = false
    @State private var showAccountSheet = false
    @State private var showVerticalFeed = false
    @State private var videoToAddToPlaylist: YouTubeVideoItem?

    var body: some View {
        TabView(selection: $selectedTab) {
            UnifiedHomeView(
                vault: vault,
                youtube: youtube,
                selectedTab: $selectedTab,
                libraryFilter: $libraryFilter,
                showUploadSheet: $showUploadSheet,
                showAccountSheet: $showAccountSheet,
                showVerticalFeed: $showVerticalFeed,
                videoToAddToPlaylist: $videoToAddToPlaylist,
                onOpenYouTube: openYouTube
            )
            .vaultMiniPlayerInset()
            .tabItem {
                Label("Trang chủ", systemImage: "house.fill")
            }
            .tag(UnifiedTab.home)

            UnifiedLibraryView(
                vault: vault,
                youtube: youtube,
                libraryFilter: $libraryFilter,
                showUploadSheet: $showUploadSheet,
                showAccountSheet: $showAccountSheet,
                videoToAddToPlaylist: $videoToAddToPlaylist,
                onOpenYouTube: openYouTube
            )
            .vaultMiniPlayerInset()
            .tabItem {
                Label("Thư viện", systemImage: "square.stack.fill")
            }
            .tag(UnifiedTab.library)

            UnifiedSettingsView(
                vault: vault,
                youtube: youtube,
                showAccountSheet: $showAccountSheet,
                showUploadSheet: $showUploadSheet
            )
            .vaultMiniPlayerInset()
            .tabItem {
                Label("Cài đặt", systemImage: "gearshape.fill")
            }
            .tag(UnifiedTab.settings)
        }
        .sheet(isPresented: $playback.isSheetPresented) {
            VaultPlayerSheet()
        }
        .sheet(
            isPresented: Binding(
                get: { activeYouTubeVideo != nil },
                set: { if !$0 { activeYouTubeVideo = nil } }
            )
        ) {
            YouTubePlayerSheet(
                activeVideo: $activeYouTubeVideo,
                service: youtube,
                playerController: ytPlayer
            )
        }
        .sheet(isPresented: $showUploadSheet) {
            QuickUploadSheet(vault: vault) {
                showUploadSheet = false
                showAccountSheet = true
            }
        }
        .sheet(isPresented: $showAccountSheet) {
            AccountSetupSheet(vault: vault)
        }
        .sheet(item: $videoToAddToPlaylist) { item in
            AddToPlaylistSheet(video: item, service: youtube)
        }
        .fullScreenCover(isPresented: $showVerticalFeed) {
            VerticalVaultFeedView(videos: vault.videos) { video in
                offlineStore.localURL(for: video.key) ?? vault.streamURL(for: video)
            }
        }
        .task {
            if vault.isConfigured {
                await vault.connectAndSync()
            }
        }
    }

    private func openYouTube(_ item: YouTubeVideoItem) {
        VaultPlaybackManager.shared.pause()
        youtube.recordPlay(item)
        activeYouTubeVideo = item
    }
}

struct UnifiedHomeView: View {
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    @Binding var selectedTab: UnifiedTab
    @Binding var libraryFilter: UnifiedLibraryFilter
    @Binding var showUploadSheet: Bool
    @Binding var showAccountSheet: Bool
    @Binding var showVerticalFeed: Bool
    @Binding var videoToAddToPlaylist: YouTubeVideoItem?
    let onOpenYouTube: (YouTubeVideoItem) -> Void

    @State private var queryText = ""
    @State private var copiedVideoID: String?

    private var trimmedQuery: String {
        queryText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var combinedVaultVideos: [VaultVideoItem] {
        var seen: Set<String> = []
        var list: [VaultVideoItem] = []
        for item in offlineStore.offlineVideos + vault.videos where seen.insert(item.id).inserted {
            list.append(item)
        }
        return list
    }

    private var matchingVaultVideos: [VaultVideoItem] {
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return [] }
        return combinedVaultVideos.filter {
            $0.title.lowercased().contains(q) || $0.filename.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                smartSearchSection
                quickActionsSection

                if !trimmedQuery.isEmpty {
                    searchResultsSections
                } else {
                    if !vault.isSignedIn {
                        connectVaultBanner
                    }

                    if !offlineStore.offlineVideos.isEmpty {
                        offlineHighlightsSection
                    }

                    if !vault.videos.isEmpty {
                        recentVaultSection
                    }

                    recentYouTubeSection
                }
            }
            .navigationTitle("PinePlay")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 14) {
                        if !vault.videos.isEmpty {
                            Button {
                                showVerticalFeed = true
                            } label: {
                                Image(systemName: "rectangle.portrait.on.rectangle.portrait.angled")
                            }
                            .accessibilityLabel("Xem dạng lướt dọc")
                        }

                        Button {
                            showUploadSheet = true
                        } label: {
                            Image(systemName: "plus.circle.fill")
                        }
                        .accessibilityLabel("Tải video lên")
                    }
                }
            }
        }
    }

    private var smartSearchSection: some View {
        Section {
            HStack(spacing: 8) {
                TextField("Tìm video trong kho hoặc dán link YouTube...", text: $queryText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit {
                        triggerSmartOpenOrSearch()
                    }

                if !trimmedQuery.isEmpty {
                    Button {
                        queryText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Xóa từ khóa")
                }

                Button("Mở") {
                    triggerSmartOpenOrSearch()
                }
                .buttonStyle(.borderedProminent)
                .disabled(trimmedQuery.isEmpty || youtube.isSearching)
            }

            if youtube.isSearching {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Đang tìm trên YouTube...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if let error = youtube.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var quickActionsSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    Button {
                        showUploadSheet = true
                    } label: {
                        Label("Tải video lên", systemImage: "icloud.and.arrow.up.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.blue)

                    if !vault.videos.isEmpty {
                        Button {
                            showVerticalFeed = true
                        } label: {
                            Label("Lướt dọc 0% QC", systemImage: "play.square.stack.fill")
                                .font(.caption.weight(.semibold))
                        }
                        .buttonStyle(.bordered)
                    }

                    Button {
                        libraryFilter = .offline
                        selectedTab = .library
                    } label: {
                        Label("Offline (\(offlineStore.offlineVideos.count))", systemImage: "arrow.down.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.green)

                    Button {
                        selectedTab = .settings
                    } label: {
                        Label("Chặn QC DNS", systemImage: "shield.checkered")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 2)
            }
        }
        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
    }

    private var connectVaultBanner: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Text("Kho Video Free 10 GB · Nghe nền như Spotify")
                    .font(.headline)
                Text("Đăng nhập Gmail để lưu video lên mây hoặc tải về xem Offline & nghe khi khóa màn hình 0% quảng cáo.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button {
                    showAccountSheet = true
                } label: {
                    Label("Kết nối & Đăng nhập Gmail", systemImage: "person.badge.key.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var searchResultsSections: some View {
        Section("Khớp trong Kho & Offline (\(matchingVaultVideos.count))") {
            if matchingVaultVideos.isEmpty {
                Text("Không có video cá nhân khớp từ khóa.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(matchingVaultVideos) { video in
                    UnifiedVaultVideoRow(
                        video: video,
                        queueSource: matchingVaultVideos,
                        vault: vault,
                        copiedVideoID: $copiedVideoID
                    )
                }
            }
        }

        Section("Kết quả YouTube Lite (\(youtube.searchResults.count))") {
            if youtube.searchResults.isEmpty {
                Button {
                    Task { await youtube.search(query: queryText) }
                } label: {
                    Label("Tìm \"\(trimmedQuery)\" trên YouTube", systemImage: "magnifyingglass")
                }
            } else {
                ForEach(youtube.searchResults) { item in
                    UnifiedYouTubeVideoRow(
                        item: item,
                        youtube: youtube,
                        videoToAddToPlaylist: $videoToAddToPlaylist,
                        onOpen: { onOpenYouTube(item) }
                    )
                }
            }
        }
    }

    private var offlineHighlightsSection: some View {
        Section("Sẵn sàng Offline · Không cần mạng") {
            let items = Array(offlineStore.offlineVideos.prefix(4))
            ForEach(items) { video in
                UnifiedVaultVideoRow(
                    video: video,
                    queueSource: offlineStore.offlineVideos,
                    vault: vault,
                    copiedVideoID: $copiedVideoID
                )
            }
            if offlineStore.offlineVideos.count > 4 {
                Button("Xem tất cả \(offlineStore.offlineVideos.count) video Offline") {
                    libraryFilter = .offline
                    selectedTab = .library
                }
                .font(.caption.bold())
            }
        }
    }

    private var recentVaultSection: some View {
        Section("Kho Video của bạn") {
            let preview = Array(vault.videos.prefix(6))
            ForEach(preview) { video in
                UnifiedVaultVideoRow(
                    video: video,
                    queueSource: vault.videos,
                    vault: vault,
                    copiedVideoID: $copiedVideoID
                )
            }
            if vault.videos.count > 6 {
                Button("Xem tất cả \(vault.videos.count) video trong Thư viện") {
                    libraryFilter = .vault
                    selectedTab = .library
                }
                .font(.caption.bold())
            }
        }
    }

    private var recentYouTubeSection: some View {
        Section("YouTube Lite gần đây") {
            if youtube.history.isEmpty {
                Text("Dán bất kỳ link youtube.com / youtu.be / Shorts vào ô tìm kiếm phía trên để xem ngay, hoặc thêm YouTube API Key trong Cài đặt để tìm bằng từ khóa.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(youtube.history.prefix(5))) { item in
                    UnifiedYouTubeVideoRow(
                        item: item,
                        youtube: youtube,
                        videoToAddToPlaylist: $videoToAddToPlaylist,
                        onOpen: { onOpenYouTube(item) }
                    )
                }
            }
        }
    }

    private func triggerSmartOpenOrSearch() {
        if let direct = youtube.resolveDirectLink(trimmedQuery) {
            onOpenYouTube(direct)
            return
        }
        guard !trimmedQuery.isEmpty else { return }
        if !youtube.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            Task { await youtube.search(query: trimmedQuery) }
        }
    }
}

struct UnifiedLibraryView: View {
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    @Binding var libraryFilter: UnifiedLibraryFilter
    @Binding var showUploadSheet: Bool
    @Binding var showAccountSheet: Bool
    @Binding var videoToAddToPlaylist: YouTubeVideoItem?
    let onOpenYouTube: (YouTubeVideoItem) -> Void

    @State private var copiedVideoID: String?
    @State private var selectedPlaylistID: String?
    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistName = ""

    var body: some View {
        NavigationStack {
            List {
                filterChipsSection

                switch libraryFilter {
                case .vault:
                    vaultSection
                case .offline:
                    offlineSection
                case .playlists:
                    playlistsSection
                case .queue:
                    unifiedQueueSection
                case .favorites:
                    favoritesSection
                case .history:
                    historySection
                }
            }
            .navigationTitle("Thư viện")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if vault.isConfigured && vault.isSignedIn && libraryFilter == .vault {
                        Button {
                            Task { await vault.refreshLibrary() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("Làm mới Kho")
                    } else if libraryFilter == .playlists {
                        Button {
                            showNewPlaylistAlert = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityLabel("Tạo Playlist mới")
                    }
                }
            }
            .alert("Tạo Playlist mới", isPresented: $showNewPlaylistAlert) {
                TextField("Tên playlist (vd: Nhạc Chill)", text: $newPlaylistName)
                Button("Hủy", role: .cancel) {
                    newPlaylistName = ""
                }
                Button("Tạo") {
                    if let created = youtube.createPlaylist(name: newPlaylistName) {
                        selectedPlaylistID = created.id
                    }
                    newPlaylistName = ""
                }
            }
        }
    }

    private var filterChipsSection: some View {
        Section {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(UnifiedLibraryFilter.allCases) { option in
                        let isSelected = libraryFilter == option
                        Button {
                            libraryFilter = option
                        } label: {
                            Text(chipTitle(for: option))
                                .font(.caption.weight(isSelected ? .bold : .medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(isSelected ? Color.accentColor : Color(.tertiarySystemFill))
                                .foregroundStyle(isSelected ? .white : .primary)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    private func chipTitle(for option: UnifiedLibraryFilter) -> String {
        switch option {
        case .vault:
            return vault.videos.isEmpty ? "Kho 10GB" : "Kho 10GB (\(vault.videos.count))"
        case .offline:
            return offlineStore.offlineVideos.isEmpty ? "Offline" : "Offline (\(offlineStore.offlineVideos.count))"
        case .playlists:
            return youtube.playlists.isEmpty ? "Playlist" : "Playlist (\(youtube.playlists.count))"
        case .queue:
            let total = playback.queue.count + youtube.watchQueue.count
            return total == 0 ? "Hàng đợi" : "Hàng đợi (\(total))"
        case .favorites:
            return youtube.favorites.isEmpty ? "Yêu thích" : "Yêu thích (\(youtube.favorites.count))"
        case .history:
            return "Lịch sử"
        }
    }

    @ViewBuilder
    private var vaultSection: some View {
        if !vault.isSignedIn {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Chưa kết nối Kho 10 GB")
                        .font(.headline)
                    Text("Đăng nhập Gmail để đồng bộ video riêng tư, phát nền tắt màn hình và tải Offline.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Kết nối & Đăng nhập Gmail") {
                        showAccountSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        } else {
            Section("Video trong Kho (\(vault.videos.count))") {
                if vault.videos.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Kho của bạn đang trống.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("Tải video đầu tiên lên") {
                            showUploadSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    ForEach(vault.videos) { video in
                        UnifiedVaultVideoRow(
                            video: video,
                            queueSource: vault.videos,
                            vault: vault,
                            copiedVideoID: $copiedVideoID
                        )
                    }
                    .onDelete { offsets in
                        let targets = offsets.map { vault.videos[$0] }
                        Task {
                            for item in targets {
                                offlineStore.removeOffline(videoKey: item.key)
                                await vault.deleteVideo(item)
                            }
                        }
                    }
                }
            }
        }
    }

    private var offlineSection: some View {
        Section("Video đã tải Offline (\(VaultService.formatBytes(offlineStore.totalOfflineBytes)))") {
            let items = offlineStore.offlineVideos
            if items.isEmpty {
                Text("Chưa có video nào lưu Offline. Nhấn biểu tượng mũi tên tải xuống ở Kho 10GB để xem không cần mạng.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(items) { video in
                    UnifiedVaultVideoRow(
                        video: video,
                        queueSource: items,
                        vault: vault,
                        copiedVideoID: $copiedVideoID
                    )
                }
                .onDelete { offsets in
                    for idx in offsets {
                        offlineStore.removeOffline(videoKey: items[idx].key)
                    }
                }

                Button("Xóa toàn bộ bộ nhớ Offline", role: .destructive) {
                    offlineStore.clearAllOffline()
                }
                .font(.footnote)
            }
        }
    }

    @ViewBuilder
    private var playlistsSection: some View {
        if let pid = selectedPlaylistID,
           let playlist = youtube.playlists.first(where: { $0.id == pid }) {
            Section {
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
                            if let first = youtube.loadPlaylistIntoQueue(playlist) {
                                onOpenYouTube(first)
                            }
                        } label: {
                            Label("Phát cả Playlist", systemImage: "play.fill")
                                .font(.caption.bold())
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                if playlist.items.isEmpty {
                    Text("Playlist \"\(playlist.name)\" chưa có video nào.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(playlist.items) { item in
                        UnifiedYouTubeVideoRow(
                            item: item,
                            youtube: youtube,
                            videoToAddToPlaylist: $videoToAddToPlaylist,
                            onOpen: { onOpenYouTube(item) }
                        )
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                youtube.remove(videoID: item.id, fromPlaylist: playlist.id)
                            } label: {
                                Label("Xóa", systemImage: "trash")
                            }
                        }
                    }
                }
            } header: {
                Text(playlist.name)
            }
        } else {
            Section("Playlist YouTube (\(youtube.playlists.count))") {
                Button {
                    showNewPlaylistAlert = true
                } label: {
                    Label("Tạo Playlist mới", systemImage: "plus.circle.fill")
                }

                if youtube.playlists.isEmpty {
                    Text("Tạo Playlist để gom nhạc hoặc video học tập yêu thích.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(youtube.playlists) { playlist in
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
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                youtube.deletePlaylist(id: playlist.id)
                            } label: {
                                Label("Xóa", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var unifiedQueueSection: some View {
        Section("Hàng đợi phát nền Kho Video (\(playback.queue.count))") {
            if playback.queue.isEmpty {
                Text("Chưa có video nào đang xếp hàng phát nền.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(playback.queue.enumerated()), id: \.element.id) { index, entry in
                    let isCurrent = playback.currentIndex == index
                    Button {
                        playback.playItem(at: index, presentSheet: true)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isCurrent ? "waveform" : "play.circle")
                                .foregroundStyle(isCurrent ? .green : .secondary)
                            Text(entry.video.title)
                                .font(.subheadline.weight(isCurrent ? .bold : .regular))
                                .foregroundStyle(isCurrent ? .green : .primary)
                                .lineLimit(1)
                        }
                    }
                }
                .onDelete { offsets in
                    playback.removeFromQueue(at: offsets)
                }

                if playback.queue.count > 1 {
                    Button("Chỉ giữ bài đang phát") {
                        playback.clearUpcomingQueue()
                    }
                    .font(.caption)
                }
            }
        }

        Section("Hàng đợi YouTube Lite (\(youtube.watchQueue.count))") {
            if youtube.watchQueue.isEmpty {
                Text("Vuốt sang phải hoặc giữ vào video YouTube để thêm vào hàng đợi xem tiếp.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(youtube.watchQueue.enumerated()), id: \.element.id) { index, item in
                    UnifiedYouTubeVideoRow(
                        item: item,
                        youtube: youtube,
                        videoToAddToPlaylist: $videoToAddToPlaylist,
                        onOpen: {
                            if youtube.watchQueue.indices.contains(index) {
                                youtube.removeFromQueue(at: IndexSet(integer: index))
                            }
                            onOpenYouTube(item)
                        }
                    )
                }
                .onDelete { offsets in
                    youtube.removeFromQueue(at: offsets)
                }

                Button("Xóa hàng đợi YouTube", role: .destructive) {
                    youtube.clearQueue()
                }
                .font(.caption)
            }
        }
    }

    private var favoritesSection: some View {
        Section("Video YouTube Yêu thích (\(youtube.favorites.count))") {
            if youtube.favorites.isEmpty {
                Text("Chưa có video yêu thích nào.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(youtube.favorites) { item in
                    UnifiedYouTubeVideoRow(
                        item: item,
                        youtube: youtube,
                        videoToAddToPlaylist: $videoToAddToPlaylist,
                        onOpen: { onOpenYouTube(item) }
                    )
                }
            }
        }
    }

    private var historySection: some View {
        Section("Lịch sử xem YouTube (\(youtube.history.count))") {
            if youtube.history.isEmpty {
                Text("Chưa có lịch sử xem.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(youtube.history) { item in
                    UnifiedYouTubeVideoRow(
                        item: item,
                        youtube: youtube,
                        videoToAddToPlaylist: $videoToAddToPlaylist,
                        onOpen: { onOpenYouTube(item) }
                    )
                }

                Button("Xóa lịch sử xem", role: .destructive) {
                    youtube.clearHistory()
                }
            }
        }
    }
}

struct UnifiedSettingsView: View {
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @ObservedObject private var offlineStore = OfflineVideoStore.shared
    @Environment(\.openURL) private var openURL

    @Binding var showAccountSheet: Bool
    @Binding var showUploadSheet: Bool

    @AppStorage("pineshield.dns.workerURL") private var customWorkerDNS = ""

    var body: some View {
        NavigationStack {
            Form {
                accountAndStorageSection
                dnsProtectionSection
                youtubeSettingsSection
                offlineAndTransparencySection
            }
            .navigationTitle("Cài đặt")
        }
    }

    private var accountAndStorageSection: some View {
        Section("Tài khoản & Kho 10 GB Free") {
            if let user = vault.currentUser {
                VStack(alignment: .leading, spacing: 4) {
                    Text(user.email)
                        .font(.headline)
                    Text("Gói Free · 10 GB miễn phí · Phát nền như Spotify")
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                if let quota = vault.quota {
                    VStack(alignment: .leading, spacing: 6) {
                        ProgressView(value: min(1.0, quota.percentUsed / 100.0))
                            .tint(quota.percentUsed > 90 ? .red : .blue)
                        HStack {
                            Text("Đã dùng \(VaultService.formatBytes(quota.usedBytes)) / \(VaultService.formatBytes(quota.limitBytes))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(quota.videoCount) video")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Button("Tải video mới lên") {
                    showUploadSheet = true
                }

                Button("Làm mới thư viện") {
                    Task { await vault.refreshLibrary() }
                }

                Button("Đổi máy chủ / Tài khoản") {
                    showAccountSheet = true
                }

                Button("Đăng xuất", role: .destructive) {
                    Task { await vault.logout() }
                }
            } else {
                Text("Kết nối máy chủ PineVault và đăng nhập Gmail để nhận ngay 10 GB lưu trữ video riêng tư miễn phí.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    showAccountSheet = true
                } label: {
                    Label("Kết nối & Đăng nhập Gmail", systemImage: "person.badge.key.fill")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var dnsProtectionSection: some View {
        Section("Chặn Quảng Cáo DNS (iOS 18–27)") {
            #if PINESHIELD_TUNNEL
            BuiltInDNSSettingsBlock()
            #endif

            Button {
                if let url = URL(string: "https://github.com/minhduonggold168-stack/pinedramaios/releases/download/latest/pineshield-adguard.mobileconfig") {
                    openURL(url)
                }
            } label: {
                Label("Cài hồ sơ DNS 1 chạm qua Safari (Miễn phí)", systemImage: "safari.fill")
            }

            Button {
                if let url = URL(string: "https://github.com/minhduonggold168-stack/pinedramaios/releases/download/latest/pineshield-mullvad.mobileconfig") {
                    openURL(url)
                }
            } label: {
                Label("Hồ sơ dự phòng Mullvad AdBlock DNS", systemImage: "shield.lefthalf.filled")
            }

            VStack(alignment: .leading, spacing: 6) {
                TextField("URL Cloudflare Worker DNS riêng (tùy chọn)", text: $customWorkerDNS)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                if let workerProfileURL = sanitizedWorkerProfileURL(mode: "standard") {
                    Button {
                        openURL(workerProfileURL)
                    } label: {
                        Label("Cài hồ sơ Cloudflare Worker trên Safari", systemImage: "arrow.up.right.square")
                    }
                    .font(.caption.bold())
                }
            }

            Text("Hồ sơ .mobileconfig hoạt động ngay trên iOS 18–27 sau khi bấm Cho phép và Cài đặt trong Cài đặt iPhone, không cần chứng chỉ trả phí.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var youtubeSettingsSection: some View {
        Section("YouTube Lite & API tìm kiếm") {
            SecureField("YouTube Data API v3 Key (AIzaSy...)", text: $youtube.apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Text("Không bắt buộc nếu bạn dán link youtube.com / youtu.be trực tiếp vào thanh tìm kiếm Trang chủ.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var offlineAndTransparencySection: some View {
        Section("Bộ nhớ Offline & Phạm vi chính thống") {
            HStack {
                Text("Dung lượng Offline đã tải")
                Spacer()
                Text("\(offlineStore.offlineVideos.count) video · \(VaultService.formatBytes(offlineStore.totalOfflineBytes))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !offlineStore.offlineVideos.isEmpty {
                Button("Xóa toàn bộ video Offline", role: .destructive) {
                    offlineStore.clearAllOffline()
                }
            }

            Text(
                "Ứng dụng sử dụng hoàn toàn API chính thống của Apple (AVPlayer, MPNowPlayingInfoCenter, DNS DoH) và YouTube Data API v3 + youtube-nocookie.com. " +
                "Chỉ video cá nhân trong Kho 10 GB hỗ trợ tắt màn hình nghe nền như Spotify và lưu Offline."
            )
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
    }

    private func sanitizedWorkerProfileURL(mode: String) -> URL? {
        let trimmed = customWorkerDNS.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let parsed = URLComponents(string: trimmed),
              parsed.scheme?.lowercased() == "https",
              let host = parsed.host, !host.isEmpty else {
            return nil
        }
        var clean = URLComponents()
        clean.scheme = "https"
        clean.host = host
        clean.port = parsed.port
        clean.path = "/profile/\(mode).mobileconfig"
        return clean.url
    }
}

#if PINESHIELD_TUNNEL
private struct BuiltInDNSSettingsBlock: View {
    @StateObject private var controller = TunnelController()

    var body: some View {
        Toggle(
            isOn: Binding(
                get: { controller.isConnectedOrConnecting },
                set: { wantOn in
                    if wantOn != controller.isConnectedOrConnecting {
                        controller.toggleTunnel()
                    }
                }
            )
        ) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Bật lọc DNS tích hợp (NetworkExtension)")
                Text(controller.statusLabel)
                    .font(.caption)
                    .foregroundStyle(controller.isConnectedOrConnecting ? .green : .secondary)
            }
        }
        .disabled(controller.isBusy)

        if let err = controller.errorMessage {
            Text(err)
                .font(.caption2)
                .foregroundStyle(.red)
        }

        NavigationLink("Chi tiết bộ lọc & Nhật ký DNS") {
            DNSView(embeddedInNavigation: true)
        }
    }
}
#endif

private struct UnifiedVaultVideoRow: View {
    let video: VaultVideoItem
    let queueSource: [VaultVideoItem]
    @ObservedObject var vault: VaultService
    @Binding var copiedVideoID: String?

    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    var body: some View {
        let isDownloaded = offlineStore.isDownloaded(video)
        let isDownloading = offlineStore.isDownloading(video)
        let isActive = playback.currentVideo?.id == video.id

        HStack(spacing: 10) {
            Button {
                let entries = queueSource.map {
                    VaultQueueEntry(video: $0, remoteURL: vault.streamURL(for: $0))
                }
                playback.play(
                    video: video,
                    remoteURL: vault.streamURL(for: video),
                    inList: entries,
                    presentSheet: true
                )
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: isActive ? "waveform.circle.fill" : "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(isActive ? .green : .blue)

                    VStack(alignment: .leading, spacing: 3) {
                        Text(video.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isActive ? .green : .primary)
                            .lineLimit(2)

                        HStack(spacing: 6) {
                            if isDownloaded {
                                Label("Offline", systemImage: "arrow.down.circle.fill")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.green)
                            }
                            Text(VaultService.formatBytes(video.size))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            if isDownloading {
                ProgressView()
                    .controlSize(.small)
            } else if !isDownloaded, let url = vault.streamURL(for: video) {
                Button {
                    Task { await offlineStore.download(video: video, from: url) }
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(.green)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Tải xem Offline")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                playback.playNext(video: video, remoteURL: vault.streamURL(for: video))
            } label: {
                Label("Phát tiếp", systemImage: "text.insert")
            }
            .tint(.indigo)

            Button {
                playback.enqueue(video: video, remoteURL: vault.streamURL(for: video))
            } label: {
                Label("Hàng đợi", systemImage: "text.badge.plus")
            }
            .tint(.blue)
        }
        .contextMenu {
            Button {
                playback.playNext(video: video, remoteURL: vault.streamURL(for: video))
            } label: {
                Label("Phát tiếp theo", systemImage: "text.insert")
            }

            Button {
                playback.enqueue(video: video, remoteURL: vault.streamURL(for: video))
            } label: {
                Label("Thêm vào hàng đợi", systemImage: "text.badge.plus")
            }

            if isDownloaded {
                Button(role: .destructive) {
                    offlineStore.removeOffline(videoKey: video.key)
                } label: {
                    Label("Xóa bản Offline", systemImage: "trash")
                }
            } else if let url = vault.streamURL(for: video) {
                Button {
                    Task { await offlineStore.download(video: video, from: url) }
                } label: {
                    Label("Tải xem Offline", systemImage: "arrow.down.circle")
                }
            }

            if let url = vault.streamURL(for: video) {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copiedVideoID = video.id
                } label: {
                    Label(
                        copiedVideoID == video.id ? "Đã sao chép link" : "Sao chép link phát",
                        systemImage: "link"
                    )
                }
            }
        }
    }
}

private struct UnifiedYouTubeVideoRow: View {
    let item: YouTubeVideoItem
    @ObservedObject var youtube: YouTubeService
    @Binding var videoToAddToPlaylist: YouTubeVideoItem?
    let onOpen: () -> Void

    var body: some View {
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
            .frame(width: 92, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Text(item.channelTitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .contentShape(Rectangle())
        .onTapGesture {
            onOpen()
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                youtube.playNextInQueue(item)
            } label: {
                Label("Phát tiếp", systemImage: "text.insert")
            }
            .tint(.indigo)

            Button {
                youtube.enqueue(item)
            } label: {
                Label("Hàng đợi", systemImage: "text.badge.plus")
            }
            .tint(.blue)
        }
        .contextMenu {
            Button {
                youtube.playNextInQueue(item)
            } label: {
                Label("Phát tiếp theo", systemImage: "text.insert")
            }

            Button {
                youtube.enqueue(item)
            } label: {
                Label("Thêm vào Hàng đợi", systemImage: "text.badge.plus")
            }

            Button {
                videoToAddToPlaylist = item
            } label: {
                Label("Lưu vào Playlist", systemImage: "folder.badge.plus")
            }

            Button {
                youtube.toggleFavorite(item)
            } label: {
                Label(
                    youtube.isFavorite(item) ? "Bỏ yêu thích" : "Thêm vào Yêu thích",
                    systemImage: youtube.isFavorite(item) ? "heart.slash" : "heart"
                )
            }
        }
    }
}
