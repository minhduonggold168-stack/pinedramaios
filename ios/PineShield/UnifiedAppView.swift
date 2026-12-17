import SwiftUI
import UIKit

enum UnifiedTab: Hashable {
    case home
    case library
    case settings
}

enum LibraryDetailDestination: Identifiable, Hashable {
    case vault
    case offline
    case favorites
    case queue
    case history
    case playlist(String)

    var id: String {
        switch self {
        case .vault: return "vault"
        case .offline: return "offline"
        case .favorites: return "favorites"
        case .queue: return "queue"
        case .history: return "history"
        case .playlist(let pid): return "playlist:\(pid)"
        }
    }
}

struct UnifiedAppRootView: View {
    @StateObject private var vault = VaultService()
    @StateObject private var youtube = YouTubeService()
    @StateObject private var ytPlayer = YouTubePlayerController()
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    @State private var selectedTab: UnifiedTab = .home
    @State private var selectedCategory: YouTubeFeedCategory = .all
    @State private var activeYouTubeVideo: YouTubeVideoItem?
    @State private var libraryDetail: LibraryDetailDestination?

    @State private var showSearchOverlay = false
    @State private var showSettingsSheet = false
    @State private var showCreateMenuSheet = false
    @State private var showUploadSheet = false
    @State private var showAccountSheet = false
    @State private var showVerticalFeed = false
    @State private var showQuickLinkAlert = false
    @State private var quickLinkInput = ""
    @State private var quickLinkError: String?
    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistName = ""
    @State private var videoToAddToPlaylist: YouTubeVideoItem?

    private var combinedVaultVideos: [VaultVideoItem] {
        var seen: Set<String> = []
        var result: [VaultVideoItem] = []
        for item in offlineStore.offlineVideos + vault.videos where seen.insert(item.id).inserted {
            result.append(item)
        }
        return result
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            PineTheme.bg.ignoresSafeArea()

            Group {
                switch selectedTab {
                case .home:
                    UnifiedHomeView(
                        vault: vault,
                        youtube: youtube,
                        selectedCategory: $selectedCategory,
                        showSearchOverlay: $showSearchOverlay,
                        showSettingsSheet: $showSettingsSheet,
                        showUploadSheet: $showUploadSheet,
                        showAccountSheet: $showAccountSheet,
                        videoToAddToPlaylist: $videoToAddToPlaylist,
                        onOpenYouTube: openYouTube
                    )
                case .library:
                    UnifiedLibraryView(
                        vault: vault,
                        youtube: youtube,
                        libraryDetail: $libraryDetail,
                        showSearchOverlay: $showSearchOverlay,
                        showSettingsSheet: $showSettingsSheet,
                        showUploadSheet: $showUploadSheet,
                        showAccountSheet: $showAccountSheet,
                        showNewPlaylistAlert: $showNewPlaylistAlert,
                        videoToAddToPlaylist: $videoToAddToPlaylist,
                        onOpenYouTube: openYouTube
                    )
                case .settings:
                    UnifiedSettingsView(
                        vault: vault,
                        youtube: youtube,
                        showAccountSheet: $showAccountSheet,
                        showUploadSheet: $showUploadSheet
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 8) {
                VaultMiniPlayerBar()
                FloatingGlassDock(
                    selectedTab: $selectedTab,
                    userDisplayName: vault.currentUser?.displayName ?? "PinePlay",
                    isSignedIn: vault.isSignedIn,
                    onTapShorts: { showVerticalFeed = true },
                    onTapAdd: { showCreateMenuSheet = true }
                )
            }
        }
        .preferredColorScheme(.dark)
        .sheet(isPresented: $playback.isSheetPresented) {
            VaultPlayerSheet()
        }
        .fullScreenCover(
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
        .fullScreenCover(isPresented: $showSearchOverlay) {
            UnifiedSearchOverlay(
                vault: vault,
                youtube: youtube,
                videoToAddToPlaylist: $videoToAddToPlaylist,
                onOpenYouTube: { item in
                    showSearchOverlay = false
                    Task {
                        try? await Task.sleep(nanoseconds: 320_000_000)
                        openYouTube(item)
                    }
                }
            )
        }
        .fullScreenCover(isPresented: $showVerticalFeed) {
            if combinedVaultVideos.isEmpty {
                VerticalEmptySheet(
                    onUpload: {
                        showVerticalFeed = false
                        Task {
                            try? await Task.sleep(nanoseconds: 320_000_000)
                            showUploadSheet = true
                        }
                    },
                    onOpenLink: {
                        showVerticalFeed = false
                        showQuickLinkAlert = true
                    }
                )
            } else {
                VerticalVaultFeedView(videos: combinedVaultVideos) { video in
                    offlineStore.localURL(for: video.key) ?? vault.streamURL(for: video)
                }
            }
        }
        .sheet(isPresented: $showSettingsSheet) {
            UnifiedSettingsView(
                vault: vault,
                youtube: youtube,
                showAccountSheet: $showAccountSheet,
                showUploadSheet: $showUploadSheet,
                showsCloseButton: true
            )
        }
        .sheet(isPresented: $showUploadSheet) {
            QuickUploadSheet(vault: vault) {
                showUploadSheet = false
                Task {
                    try? await Task.sleep(nanoseconds: 320_000_000)
                    showAccountSheet = true
                }
            }
        }
        .sheet(isPresented: $showAccountSheet) {
            AccountSetupSheet(vault: vault)
        }
        .sheet(item: $libraryDetail) { destination in
            LibraryDetailSheet(
                destination: destination,
                vault: vault,
                youtube: youtube,
                videoToAddToPlaylist: $videoToAddToPlaylist,
                onOpenYouTube: { item in
                    libraryDetail = nil
                    Task {
                        try? await Task.sleep(nanoseconds: 320_000_000)
                        openYouTube(item)
                    }
                },
                onOpenUpload: {
                    libraryDetail = nil
                    Task {
                        try? await Task.sleep(nanoseconds: 320_000_000)
                        showUploadSheet = true
                    }
                },
                onOpenAccount: {
                    libraryDetail = nil
                    Task {
                        try? await Task.sleep(nanoseconds: 320_000_000)
                        showAccountSheet = true
                    }
                }
            )
        }
        .sheet(item: $videoToAddToPlaylist) { item in
            AddToPlaylistSheet(video: item, service: youtube)
        }
        .confirmationDialog("Thao tác nhanh", isPresented: $showCreateMenuSheet, titleVisibility: .visible) {
            Button("Tải video lên Kho 10 GB") {
                showUploadSheet = true
            }
            Button("Mở nhanh link YouTube") {
                quickLinkError = nil
                showQuickLinkAlert = true
            }
            Button("Tạo Playlist YouTube mới") {
                showNewPlaylistAlert = true
            }
            Button("Hủy", role: .cancel) {}
        }
        .alert("Mở link YouTube", isPresented: $showQuickLinkAlert) {
            TextField("Dán link youtube.com / youtu.be...", text: $quickLinkInput)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Hủy", role: .cancel) {
                quickLinkInput = ""
                quickLinkError = nil
            }
            Button("Mở ngay") {
                if let resolved = youtube.resolveDirectLink(quickLinkInput) {
                    quickLinkInput = ""
                    quickLinkError = nil
                    openYouTube(resolved)
                } else {
                    quickLinkError = "Link YouTube không hợp lệ."
                }
            }
        } message: {
            if let quickLinkError {
                Text(quickLinkError)
            } else {
                Text("Hỗ trợ youtube.com/watch?v=..., youtu.be/... và Shorts.")
            }
        }
        .alert("Tạo Playlist mới", isPresented: $showNewPlaylistAlert) {
            TextField("Tên playlist (vd: Nhạc Chill)", text: $newPlaylistName)
            Button("Hủy", role: .cancel) {
                newPlaylistName = ""
            }
            Button("Tạo") {
                _ = youtube.createPlaylist(name: newPlaylistName)
                newPlaylistName = ""
            }
        }
        .task {
            await youtube.loadHomeFeed()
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

private struct FloatingGlassDock: View {
    @Binding var selectedTab: UnifiedTab
    let userDisplayName: String
    let isSignedIn: Bool
    let onTapShorts: () -> Void
    let onTapAdd: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            dockButton(
                title: "Trang chủ",
                icon: selectedTab == .home ? "house.fill" : "house",
                isActive: selectedTab == .home
            ) {
                selectedTab = .home
            }

            dockButton(
                title: "Lướt dọc",
                icon: "play.square.stack.fill",
                isActive: false,
                action: onTapShorts
            )

            dockButton(
                title: "Thêm",
                icon: "plus.circle",
                isActive: false,
                action: onTapAdd
            )

            Button {
                selectedTab = .library
            } label: {
                VStack(spacing: 3) {
                    if isSignedIn {
                        ChannelAvatarView(name: userDisplayName, size: 22)
                            .overlay(
                                Circle()
                                    .stroke(selectedTab == .library ? Color.white : Color.clear, lineWidth: 1.5)
                            )
                    } else {
                        Image(systemName: selectedTab == .library ? "person.crop.circle.fill" : "person.crop.circle")
                            .font(.system(size: 19, weight: .medium))
                    }
                    Text("Bạn")
                        .font(.system(size: 10, weight: selectedTab == .library ? .bold : .medium))
                }
                .foregroundStyle(selectedTab == .library ? .white : PineTheme.subtleText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(selectedTab == .library ? Color.white.opacity(0.14) : Color.clear)
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .background(PineTheme.surface.opacity(0.72), in: Capsule())
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.15), lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.55), radius: 14, y: 6)
        .padding(.horizontal, 18)
        .padding(.bottom, 4)
    }

    private func dockButton(
        title: String,
        icon: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                Text(title)
                    .font(.system(size: 10, weight: isActive ? .bold : .medium))
            }
            .foregroundStyle(isActive ? .white : PineTheme.subtleText)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(isActive ? Color.white.opacity(0.14) : Color.clear)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct UnifiedHomeView: View {
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    @Binding var selectedCategory: YouTubeFeedCategory
    @Binding var showSearchOverlay: Bool
    @Binding var showSettingsSheet: Bool
    @Binding var showUploadSheet: Bool
    @Binding var showAccountSheet: Bool
    @Binding var videoToAddToPlaylist: YouTubeVideoItem?
    let onOpenYouTube: (YouTubeVideoItem) -> Void

    private var combinedVaultVideos: [VaultVideoItem] {
        var seen: Set<String> = []
        var list: [VaultVideoItem] = []
        for item in offlineStore.offlineVideos + vault.videos where seen.insert(item.id).inserted {
            list.append(item)
        }
        return list
    }

    var body: some View {
        VStack(spacing: 0) {
            topNavigationBar
            categoryPillsBar

            ScrollView {
                LazyVStack(spacing: 20) {
                    if selectedCategory == .vault {
                        vaultCategoryContent
                    } else {
                        youtubeFeedContent
                    }
                }
                .padding(.top, 8)
                .padding(.bottom, playback.currentVideo != nil ? 175 : 105)
            }
            .refreshable {
                await youtube.loadHomeFeed(forceRefresh: true)
                if vault.isSignedIn {
                    await vault.refreshLibrary()
                }
            }
        }
        .background(PineTheme.bg)
    }

    private var topNavigationBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 7) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(PineTheme.crimson)
                        .frame(width: 28, height: 20)
                    Image(systemName: "play.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white)
                }

                Text("PinePlay")
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
            }

            Spacer()

            Button {
                showSettingsSheet = true
            } label: {
                Image(systemName: "shield.checkered")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Chặn quảng cáo DNS & Cài đặt")

            Button {
                showSearchOverlay = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Tìm kiếm")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(PineTheme.bg)
    }

    private var categoryPillsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(YouTubeFeedCategory.allCases) { category in
                    let isSelected = selectedCategory == category
                    Button {
                        selectedCategory = category
                    } label: {
                        Text(category.rawValue)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.black : Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(isSelected ? Color(white: 0.96) : PineTheme.pill)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .background(PineTheme.bg)
    }

    @ViewBuilder
    private var youtubeFeedContent: some View {
        let items = youtube.videos(for: selectedCategory)

        if selectedCategory == .subscriptions && youtube.subscribedChannels.isEmpty {
            emptyInfoCard(
                icon: "bell.badge",
                title: "Chưa đăng ký kênh nào",
                subtitle: "Bấm \"Đăng ký\" ngay dưới bất kỳ video nào để theo dõi video mới tại đây.",
                buttonTitle: "Khám phá Tất cả"
            ) {
                selectedCategory = .all
            }
        } else if items.isEmpty && youtube.isLoadingFeed {
            ForEach(0..<3, id: \.self) { _ in
                SkeletonFeedCard()
            }
        } else if items.isEmpty {
            emptyInfoCard(
                icon: "wifi.exclamationmark",
                title: "Chưa tải được bảng tin đề xuất",
                subtitle: "Kiểm tra kết nối mạng và kéo xuống để làm mới, hoặc dán link YouTube trong ô Tìm kiếm.",
                buttonTitle: "Tải lại ngay"
            ) {
                Task { await youtube.loadHomeFeed(forceRefresh: true) }
            }

            if !combinedVaultVideos.isEmpty {
                ForEach(combinedVaultVideos) { video in
                    VaultFeedCard(video: video, queueSource: combinedVaultVideos, vault: vault)
                }
            }
        } else {
            ForEach(items) { item in
                YouTubeFeedCard(
                    item: item,
                    service: youtube,
                    onTap: { onOpenYouTube(item) },
                    onSaveToPlaylist: { videoToAddToPlaylist = $0 }
                )
            }
        }
    }

    @ViewBuilder
    private var vaultCategoryContent: some View {
        if !vault.isSignedIn {
            emptyInfoCard(
                icon: "externaldrive.fill.badge.icloud",
                title: "Kho Video Free 10 GB · Nghe nền Spotify",
                subtitle: "Đăng nhập Gmail để tải video riêng tư lên, lưu xem Offline không mạng và khóa màn hình vẫn phát âm thanh.",
                buttonTitle: "Kết nối & Đăng nhập Gmail"
            ) {
                showAccountSheet = true
            }
        } else if combinedVaultVideos.isEmpty {
            emptyInfoCard(
                icon: "icloud.and.arrow.up.fill",
                title: "Kho của bạn đang trống",
                subtitle: "Tải video từ iPhone lên gói 10 GB miễn phí để phát nền 0% quảng cáo.",
                buttonTitle: "Tải video đầu tiên"
            ) {
                showUploadSheet = true
            }
        }

        ForEach(combinedVaultVideos) { video in
            VaultFeedCard(video: video, queueSource: combinedVaultVideos, vault: vault)
        }
    }

    private func emptyInfoCard(
        icon: String,
        title: String,
        subtitle: String,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 32))
                .foregroundStyle(PineTheme.lavenderButton)

            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)

            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(PineTheme.subtleText)
                .multilineTextAlignment(.center)

            Button(action: action) {
                Text(buttonTitle)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(PineTheme.lavenderButton)
                    .clipShape(Capsule())
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .background(PineTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 14)
        .padding(.top, 8)
    }
}

private struct SkeletonFeedCard: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle()
                .fill(PineTheme.surface)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)

            HStack(alignment: .top, spacing: 12) {
                Circle()
                    .fill(PineTheme.surface)
                    .frame(width: 38, height: 38)

                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(PineTheme.surface)
                        .frame(height: 14)
                    RoundedRectangle(cornerRadius: 4)
                        .fill(PineTheme.surface)
                        .frame(width: 210, height: 12)
                }
                Spacer()
            }
            .padding(.horizontal, 12)
        }
    }
}

private struct VaultFeedCard: View {
    let video: VaultVideoItem
    let queueSource: [VaultVideoItem]
    @ObservedObject var vault: VaultService
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    var body: some View {
        let isDownloaded = offlineStore.isDownloaded(video)
        let isDownloading = offlineStore.isDownloading(video)
        let isActive = playback.currentVideo?.id == video.id

        VStack(alignment: .leading, spacing: 0) {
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
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 0)
                        .fill(
                            LinearGradient(
                                colors: [Color(red: 0.08, green: 0.16, blue: 0.24), Color(red: 0.04, green: 0.06, blue: 0.09)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        .overlay {
                            VStack(spacing: 8) {
                                Image(systemName: isActive ? "waveform.circle.fill" : "play.circle.fill")
                                    .font(.system(size: 46))
                                    .foregroundStyle(isActive ? PineTheme.emerald : .white.opacity(0.92))
                                Text(isDownloaded ? "Offline · Nghe nền Spotify" : "Kho 10 GB · 0% QC")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(PineTheme.emerald)
                            }
                        }

                    Text(VaultService.formatBytes(video.size))
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.75))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .padding(8)
                }
            }
            .buttonStyle(.plain)

            HStack(alignment: .top, spacing: 12) {
                ChannelAvatarView(name: "Kho Video", size: 38)

                VStack(alignment: .leading, spacing: 3) {
                    Text(video.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isActive ? PineTheme.emerald : .white)
                        .lineLimit(2)

                    Text(
                        (isDownloaded ? "Đã tải Offline · " : "PineVault · ") +
                        VaultService.formatBytes(video.size)
                    )
                    .font(.system(size: 12.5))
                    .foregroundStyle(PineTheme.subtleText)
                }

                Spacer()

                if isDownloading {
                    ProgressView()
                        .tint(.white)
                        .padding(6)
                } else {
                    Menu {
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
                    } label: {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(PineTheme.subtleText)
                            .rotationEffect(.degrees(90))
                            .frame(width: 30, height: 32)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
    }
}

struct UnifiedLibraryView: View {
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    @Binding var libraryDetail: LibraryDetailDestination?
    @Binding var showSearchOverlay: Bool
    @Binding var showSettingsSheet: Bool
    @Binding var showUploadSheet: Bool
    @Binding var showAccountSheet: Bool
    @Binding var showNewPlaylistAlert: Bool
    @Binding var videoToAddToPlaylist: YouTubeVideoItem?
    let onOpenYouTube: (YouTubeVideoItem) -> Void

    private var profileTitle: String {
        if let name = vault.currentUser?.displayName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return "PinePlay"
    }

    private var profileSubtitle: String {
        if let user = vault.currentUser {
            return user.email
        }
        return "Chế độ khách · 0% QC"
    }

    var body: some View {
        VStack(spacing: 0) {
            profileTopBar

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    profileIdentityBlock
                    profileQuickPillsRow
                    historyCarouselSection
                    libraryPlaylistsSection
                }
                .padding(.top, 4)
                .padding(.bottom, playback.currentVideo != nil ? 175 : 105)
            }
        }
        .background(PineTheme.bg)
    }

    private var profileTopBar: some View {
        HStack(spacing: 12) {
            Button {
                showAccountSheet = true
            } label: {
                HStack(spacing: 6) {
                    Text("Tài khoản")
                        .font(.system(size: 13, weight: .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(PineTheme.pill)
                .clipShape(Capsule())
            }

            Spacer()

            Button {
                showSearchOverlay = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Tìm kiếm")

            Button {
                showSettingsSheet = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Cài đặt")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(PineTheme.bg)
    }

    private var profileIdentityBlock: some View {
        HStack(spacing: 14) {
            ChannelAvatarView(name: profileTitle, size: 64)

            VStack(alignment: .leading, spacing: 4) {
                Text(profileTitle)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(profileSubtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(PineTheme.subtleText)
                    .lineLimit(1)

                if let quota = vault.quota {
                    Text("Kho Free: \(VaultService.formatBytes(quota.usedBytes)) / \(VaultService.formatBytes(quota.limitBytes))")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(PineTheme.emerald)
                }
            }

            Spacer()
        }
        .padding(.horizontal, 14)
    }

    private var profileQuickPillsRow: some View {
        HStack(spacing: 10) {
            Button {
                if vault.isSignedIn {
                    showUploadSheet = true
                } else {
                    showAccountSheet = true
                }
            } label: {
                Text(vault.isSignedIn ? "Tải video lên" : "Đăng nhập Gmail")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(PineTheme.lavenderButton)
                    .clipShape(Capsule())
            }

            Button {
                showSettingsSheet = true
            } label: {
                Text("Lá chắn DNS")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(PineTheme.pill)
                    .clipShape(Capsule())
            }
        }
        .padding(.horizontal, 14)
    }

    private var historyCarouselSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button {
                    libraryDetail = .history
                } label: {
                    HStack(spacing: 5) {
                        Text("Video đã xem")
                            .font(.system(size: 18, weight: .bold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .bold))
                    }
                    .foregroundStyle(.white)
                }
                Spacer()
                if !youtube.history.isEmpty {
                    Button("Xem tất cả") {
                        libraryDetail = .history
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(PineTheme.subtleText)
                }
            }
            .padding(.horizontal, 14)

            if youtube.history.isEmpty {
                Text("Video YouTube bạn đã xem sẽ xuất hiện gọn gàng tại đây.")
                    .font(.system(size: 13))
                    .foregroundStyle(PineTheme.subtleText)
                    .padding(.horizontal, 14)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(youtube.history.prefix(12)) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .bottomTrailing) {
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(PineTheme.surface)
                                        .frame(width: 156, height: 88)
                                        .overlay {
                                            AsyncImage(url: URL(string: item.thumbnailURL)) { phase in
                                                switch phase {
                                                case .success(let image):
                                                    image.resizable().scaledToFill()
                                                default:
                                                    PineTheme.surface
                                                }
                                            }
                                        }
                                        .clipShape(RoundedRectangle(cornerRadius: 10))

                                    if let dur = item.durationText, !dur.isEmpty {
                                        Text(dur)
                                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(Color.black.opacity(0.8))
                                            .clipShape(RoundedRectangle(cornerRadius: 4))
                                            .padding(5)
                                    }
                                }

                                HStack(alignment: .top, spacing: 4) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(item.title)
                                            .font(.system(size: 13, weight: .medium))
                                            .foregroundStyle(.white)
                                            .lineLimit(2)
                                            .multilineTextAlignment(.leading)

                                        Text(item.channelTitle)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(PineTheme.subtleText)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)

                                    Menu {
                                        Button("Phát tiếp theo") { youtube.playNextInQueue(item) }
                                        Button("Thêm vào Xem sau") { youtube.enqueue(item) }
                                        Button("Lưu vào Playlist") { videoToAddToPlaylist = item }
                                    } label: {
                                        Image(systemName: "ellipsis")
                                            .font(.caption)
                                            .foregroundStyle(PineTheme.subtleText)
                                            .rotationEffect(.degrees(90))
                                            .frame(width: 20, height: 24)
                                    }
                                }
                            }
                            .frame(width: 156)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                onOpenYouTube(item)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                }
            }
        }
    }

    private var libraryPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Thư viện")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    showNewPlaylistAlert = true
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 32, height: 32)
                        .background(PineTheme.pill)
                        .clipShape(Circle())
                }
                .accessibilityLabel("Tạo Playlist mới")
            }
            .padding(.horizontal, 14)

            StackedLibraryCardRow(
                title: "Video đã thích",
                subtitle: "Riêng tư · \(youtube.favorites.count) video",
                thumbnailURL: youtube.favorites.first?.thumbnailURL,
                fallbackIcon: "hand.thumbsup.fill",
                lightCardStyle: false
            ) {
                libraryDetail = .favorites
            }

            StackedLibraryCardRow(
                title: "Xem sau & Hàng đợi",
                subtitle: "Riêng tư · \(youtube.watchQueue.count + playback.queue.count) mục",
                thumbnailURL: nil,
                fallbackIcon: "clock.fill",
                lightCardStyle: true
            ) {
                libraryDetail = .queue
            }

            StackedLibraryCardRow(
                title: "Video của bạn (Kho 10 GB)",
                subtitle: vault.isSignedIn ? "Spotify nền · \(vault.videos.count) video" : "Chạm để kết nối Gmail 10 GB Free",
                thumbnailURL: nil,
                fallbackIcon: "play.rectangle.on.rectangle.fill",
                lightCardStyle: false,
                tint: Color(red: 0.14, green: 0.25, blue: 0.42)
            ) {
                libraryDetail = .vault
            }

            StackedLibraryCardRow(
                title: "Video đã tải Offline",
                subtitle: "\(offlineStore.offlineVideos.count) video · \(VaultService.formatBytes(offlineStore.totalOfflineBytes))",
                thumbnailURL: nil,
                fallbackIcon: "arrow.down.circle.fill",
                lightCardStyle: false,
                tint: Color(red: 0.10, green: 0.28, blue: 0.20)
            ) {
                libraryDetail = .offline
            }

            ForEach(youtube.playlists) { playlist in
                StackedLibraryCardRow(
                    title: playlist.name,
                    subtitle: "Playlist · \(playlist.items.count) video",
                    thumbnailURL: playlist.items.first?.thumbnailURL,
                    fallbackIcon: "music.note.list",
                    lightCardStyle: false
                ) {
                    libraryDetail = .playlist(playlist.id)
                }
            }
        }
    }
}

private struct StackedLibraryCardRow: View {
    let title: String
    let subtitle: String
    let thumbnailURL: String?
    let fallbackIcon: String
    let lightCardStyle: Bool
    var tint: Color = PineTheme.surface
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                ZStack(alignment: .top) {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.white.opacity(0.18))
                        .frame(width: 112, height: 10)
                        .offset(y: -4)

                    Group {
                        if lightCardStyle {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color(white: 0.94))
                                .overlay {
                                    Image(systemName: fallbackIcon)
                                        .font(.system(size: 24))
                                        .foregroundStyle(.black)
                                }
                        } else if let thumbnailURL, let url = URL(string: thumbnailURL) {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(PineTheme.surface)
                                .overlay {
                                    AsyncImage(url: url) { phase in
                                        switch phase {
                                        case .success(let img):
                                            img.resizable().scaledToFill()
                                        default:
                                            Image(systemName: fallbackIcon)
                                                .font(.system(size: 22))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                }
                                .clipped()
                        } else {
                            RoundedRectangle(cornerRadius: 10)
                                .fill(tint)
                                .overlay {
                                    Image(systemName: fallbackIcon)
                                        .font(.system(size: 22))
                                        .foregroundStyle(.white)
                                }
                        }
                    }
                    .frame(width: 126, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(subtitle)
                        .font(.system(size: 12.5))
                        .foregroundStyle(PineTheme.subtleText)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(PineTheme.subtleText)
            }
            .padding(.horizontal, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct LibraryDetailSheet: View {
    let destination: LibraryDetailDestination
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared
    @Environment(\.dismiss) private var dismiss

    @Binding var videoToAddToPlaylist: YouTubeVideoItem?
    let onOpenYouTube: (YouTubeVideoItem) -> Void
    let onOpenUpload: () -> Void
    let onOpenAccount: () -> Void

    @State private var copiedVideoID: String?

    var body: some View {
        NavigationStack {
            List {
                switch destination {
                case .vault:
                    vaultListContent
                case .offline:
                    offlineListContent
                case .favorites:
                    ytItemsContent(youtube.favorites, empty: "Chưa có video yêu thích nào.")
                case .history:
                    ytItemsContent(youtube.history, empty: "Chưa có lịch sử xem.")
                    if !youtube.history.isEmpty {
                        Section {
                            Button("Xóa lịch sử xem", role: .destructive) {
                                youtube.clearHistory()
                            }
                        }
                    }
                case .queue:
                    queueListContent
                case .playlist(let pid):
                    playlistDetailContent(playlistID: pid)
                }
            }
            .scrollContentBackground(.hidden)
            .background(PineTheme.bg)
            .navigationTitle(sheetTitle)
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

    private var sheetTitle: String {
        switch destination {
        case .vault: return "Video của bạn (10 GB)"
        case .offline: return "Video đã tải Offline"
        case .favorites: return "Video đã thích"
        case .queue: return "Xem sau & Hàng đợi"
        case .history: return "Video đã xem"
        case .playlist(let pid):
            return youtube.playlists.first(where: { $0.id == pid })?.name ?? "Playlist"
        }
    }

    @ViewBuilder
    private var vaultListContent: some View {
        if !vault.isSignedIn {
            Section {
                Text("Đăng nhập Gmail để tải video lên kho 10 GB miễn phí và phát nền tắt màn hình.")
                    .font(.subheadline)
                    .foregroundStyle(PineTheme.subtleText)
                Button("Đăng nhập Gmail ngay", action: onOpenAccount)
                    .buttonStyle(.borderedProminent)
            }
        } else if vault.videos.isEmpty {
            Section {
                Text("Chưa có video nào trong Kho 10 GB.")
                    .foregroundStyle(PineTheme.subtleText)
                Button("Tải video lên", action: onOpenUpload)
                    .buttonStyle(.borderedProminent)
            }
        } else {
            Section {
                Button("Tải thêm video lên", action: onOpenUpload)
            }
            Section("Thư viện (\(vault.videos.count))") {
                ForEach(vault.videos) { video in
                    VaultDetailRow(video: video, queueSource: vault.videos, vault: vault, copiedVideoID: $copiedVideoID) {
                        dismiss()
                    }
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

    @ViewBuilder
    private var offlineListContent: some View {
        let items = offlineStore.offlineVideos
        if items.isEmpty {
            Section {
                Text("Chưa có video Offline nào. Nhấn mũi tên tải xuống trên video Kho 10 GB để lưu về máy.")
                    .foregroundStyle(PineTheme.subtleText)
            }
        } else {
            Section("Đã lưu trên máy (\(VaultService.formatBytes(offlineStore.totalOfflineBytes)))") {
                ForEach(items) { video in
                    VaultDetailRow(video: video, queueSource: items, vault: vault, copiedVideoID: $copiedVideoID) {
                        dismiss()
                    }
                }
                .onDelete { offsets in
                    for idx in offsets {
                        offlineStore.removeOffline(videoKey: items[idx].key)
                    }
                }
            }
            Section {
                Button("Xóa tất cả bộ nhớ Offline", role: .destructive) {
                    offlineStore.clearAllOffline()
                }
            }
        }
    }

    @ViewBuilder
    private func ytItemsContent(_ items: [YouTubeVideoItem], empty: String) -> some View {
        if items.isEmpty {
            Section {
                Text(empty)
                    .foregroundStyle(PineTheme.subtleText)
            }
        } else {
            Section {
                ForEach(items) { item in
                    Button {
                        onOpenYouTube(item)
                    } label: {
                        HStack(spacing: 12) {
                            AsyncImage(url: URL(string: item.thumbnailURL)) { phase in
                                switch phase {
                                case .success(let img): img.resizable().scaledToFill()
                                default: PineTheme.surface
                                }
                            }
                            .frame(width: 96, height: 54)
                            .clipShape(RoundedRectangle(cornerRadius: 8))

                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(2)
                                Text(item.channelTitle)
                                    .font(.caption)
                                    .foregroundStyle(PineTheme.subtleText)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var queueListContent: some View {
        Section("Phát nền Kho Video (\(playback.queue.count))") {
            if playback.queue.isEmpty {
                Text("Chưa có video nào đang xếp hàng phát nền.")
                    .font(.caption)
                    .foregroundStyle(PineTheme.subtleText)
            } else {
                ForEach(Array(playback.queue.enumerated()), id: \.element.id) { index, entry in
                    Button {
                        dismiss()
                        Task {
                            try? await Task.sleep(nanoseconds: 320_000_000)
                            playback.playItem(at: index, presentSheet: true)
                        }
                    } label: {
                        Label(
                            entry.video.title,
                            systemImage: playback.currentIndex == index ? "waveform" : "play.circle"
                        )
                    }
                }
                .onDelete { playback.removeFromQueue(at: $0) }
            }
        }

        Section("Xem sau YouTube Lite (\(youtube.watchQueue.count))") {
            if youtube.watchQueue.isEmpty {
                Text("Chưa có video YouTube nào trong Hàng đợi.")
                    .font(.caption)
                    .foregroundStyle(PineTheme.subtleText)
            } else {
                ForEach(Array(youtube.watchQueue.enumerated()), id: \.element.id) { idx, item in
                    Button(item.title) {
                        if youtube.watchQueue.indices.contains(idx) {
                            youtube.removeFromQueue(at: IndexSet(integer: idx))
                        }
                        onOpenYouTube(item)
                    }
                }
                .onDelete { youtube.removeFromQueue(at: $0) }

                Button("Xóa hàng đợi YouTube", role: .destructive) {
                    youtube.clearQueue()
                }
            }
        }
    }

    @ViewBuilder
    private func playlistDetailContent(playlistID: String) -> some View {
        if let playlist = youtube.playlists.first(where: { $0.id == playlistID }) {
            if !playlist.items.isEmpty {
                Section {
                    Button {
                        if let first = youtube.loadPlaylistIntoQueue(playlist) {
                            onOpenYouTube(first)
                        }
                    } label: {
                        Label("Phát cả Playlist (\(playlist.items.count) video)", systemImage: "play.fill")
                    }
                }
            }

            if playlist.items.isEmpty {
                Section {
                    Text("Playlist đang trống.")
                        .foregroundStyle(PineTheme.subtleText)
                }
            } else {
                Section {
                    ForEach(playlist.items) { item in
                        Button(item.title) {
                            onOpenYouTube(item)
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            youtube.remove(videoID: playlist.items[idx].id, fromPlaylist: playlist.id)
                        }
                    }
                }
            }

            Section {
                Button("Xóa Playlist này", role: .destructive) {
                    youtube.deletePlaylist(id: playlist.id)
                    dismiss()
                }
            }
        } else {
            Section {
                Text("Playlist không còn tồn tại.")
            }
        }
    }
}

private struct VaultDetailRow: View {
    let video: VaultVideoItem
    let queueSource: [VaultVideoItem]
    @ObservedObject var vault: VaultService
    @Binding var copiedVideoID: String?
    let onPlayStart: () -> Void

    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    var body: some View {
        let isDownloaded = offlineStore.isDownloaded(video)
        let isDownloading = offlineStore.isDownloading(video)

        HStack {
            Button {
                let entries = queueSource.map {
                    VaultQueueEntry(video: $0, remoteURL: vault.streamURL(for: $0))
                }
                onPlayStart()
                playback.play(
                    video: video,
                    remoteURL: vault.streamURL(for: video),
                    inList: entries,
                    presentSheet: false
                )
                Task {
                    try? await Task.sleep(nanoseconds: 320_000_000)
                    playback.isSheetPresented = true
                }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(video.title)
                        .font(.headline)
                        .foregroundStyle(.white)
                    HStack(spacing: 6) {
                        if isDownloaded {
                            Label("Offline", systemImage: "arrow.down.circle.fill")
                                .font(.caption2.bold())
                                .foregroundStyle(PineTheme.emerald)
                        }
                        Text(VaultService.formatBytes(video.size))
                            .font(.caption)
                            .foregroundStyle(PineTheme.subtleText)
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            if isDownloading {
                ProgressView()
            } else if !isDownloaded, let url = vault.streamURL(for: video) {
                Button {
                    Task { await offlineStore.download(video: video, from: url) }
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(PineTheme.emerald)
                }
                .buttonStyle(.borderless)
            }
        }
        .swipeActions(edge: .leading) {
            Button("Phát tiếp") {
                playback.playNext(video: video, remoteURL: vault.streamURL(for: video))
            }
            .tint(.indigo)
        }
    }
}

private struct UnifiedSearchOverlay: View {
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @ObservedObject private var offlineStore = OfflineVideoStore.shared
    @Environment(\.dismiss) private var dismiss

    @Binding var videoToAddToPlaylist: YouTubeVideoItem?
    let onOpenYouTube: (YouTubeVideoItem) -> Void

    @State private var query = ""
    @FocusState private var isFocused: Bool

    private var trimmed: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var localVaultMatches: [VaultVideoItem] {
        guard !trimmed.isEmpty else { return [] }
        var seen: Set<String> = []
        let pool = (offlineStore.offlineVideos + vault.videos).filter { seen.insert($0.id).inserted }
        return pool.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed) ||
            $0.filename.localizedCaseInsensitiveContains(trimmed)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                }

                HStack(spacing: 6) {
                    TextField("Tìm trên YouTube hoặc dán link...", text: $query)
                        .font(.system(size: 15))
                        .foregroundStyle(.white)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($isFocused)
                        .onSubmit { submitSearch() }

                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(PineTheme.subtleText)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(PineTheme.pill)
                .clipShape(Capsule())

                Button("Tìm") {
                    submitSearch()
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PineTheme.lavenderButton)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(PineTheme.bg)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let direct = youtube.resolveDirectLink(trimmed) {
                        Button {
                            onOpenYouTube(direct)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "play.circle.fill")
                                    .font(.title2)
                                    .foregroundStyle(PineTheme.crimson)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Mở ngay video YouTube từ đường dẫn")
                                        .font(.subheadline.bold())
                                        .foregroundStyle(.white)
                                    Text("ID: \(direct.id)")
                                        .font(.caption)
                                        .foregroundStyle(PineTheme.subtleText)
                                }
                                Spacer()
                            }
                            .padding(14)
                            .background(PineTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        .padding(.horizontal, 14)
                    }

                    if youtube.isSearching {
                        HStack(spacing: 10) {
                            ProgressView().tint(.white)
                            Text("Đang tìm trên YouTube...")
                                .font(.caption)
                                .foregroundStyle(PineTheme.subtleText)
                        }
                        .padding(.horizontal, 14)
                    }

                    if !localVaultMatches.isEmpty {
                        Text("Trong Kho 10 GB & Offline")
                            .font(.subheadline.bold())
                            .foregroundStyle(PineTheme.emerald)
                            .padding(.horizontal, 14)

                        ForEach(localVaultMatches) { video in
                            VaultFeedCard(video: video, queueSource: localVaultMatches, vault: vault)
                        }
                    }

                    if let err = youtube.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 14)
                    }

                    ForEach(youtube.searchResults) { item in
                        YouTubeFeedCard(
                            item: item,
                            service: youtube,
                            onTap: { onOpenYouTube(item) },
                            onSaveToPlaylist: { videoToAddToPlaylist = $0 }
                        )
                    }
                }
                .padding(.vertical, 10)
            }
            .background(PineTheme.bg)
        }
        .background(PineTheme.bg.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear {
            isFocused = true
        }
    }

    private func submitSearch() {
        if let direct = youtube.resolveDirectLink(trimmed) {
            onOpenYouTube(direct)
            return
        }
        Task { await youtube.search(query: trimmed) }
    }
}

private struct VerticalEmptySheet: View {
    let onUpload: () -> Void
    let onOpenLink: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .topTrailing) {
            PineTheme.bg.ignoresSafeArea()

            VStack(spacing: 16) {
                Image(systemName: "play.square.stack.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(PineTheme.crimson)

                Text("Lướt dọc 0% Quảng Cáo")
                    .font(.title3.bold())
                    .foregroundStyle(.white)

                Text("Tải video lên Kho 10 GB để lướt dọc siêu mượt bằng giải mã phần cứng AVPlayer, hoặc mở nhanh link YouTube Shorts.")
                    .font(.subheadline)
                    .foregroundStyle(PineTheme.subtleText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                HStack(spacing: 12) {
                    Button("Tải video lên", action: onUpload)
                        .buttonStyle(.borderedProminent)
                        .tint(PineTheme.lavenderButton)
                        .foregroundStyle(.black)

                    Button("Mở link Shorts", action: onOpenLink)
                        .buttonStyle(.bordered)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(.white.opacity(0.85))
                    .padding()
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct UnifiedSettingsView: View {
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @ObservedObject private var offlineStore = OfflineVideoStore.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    @Binding var showAccountSheet: Bool
    @Binding var showUploadSheet: Bool
    var showsCloseButton: Bool = false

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
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsCloseButton {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Xong") {
                            dismiss()
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var accountAndStorageSection: some View {
        Section("Tài khoản & Kho 10 GB Free") {
            if let user = vault.currentUser {
                VStack(alignment: .leading, spacing: 4) {
                    Text(user.email)
                        .font(.headline)
                    Text("Gói Free · 10 GB miễn phí · Phát nền như Spotify")
                        .font(.caption)
                        .foregroundStyle(PineTheme.emerald)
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
                    if showsCloseButton {
                        dismiss()
                        Task {
                            try? await Task.sleep(nanoseconds: 320_000_000)
                            showUploadSheet = true
                        }
                    } else {
                        showUploadSheet = true
                    }
                }

                Button("Làm mới thư viện") {
                    Task { await vault.refreshLibrary() }
                }

                Button("Đổi máy chủ / Tài khoản") {
                    if showsCloseButton {
                        dismiss()
                        Task {
                            try? await Task.sleep(nanoseconds: 320_000_000)
                            showAccountSheet = true
                        }
                    } else {
                        showAccountSheet = true
                    }
                }

                Button("Đăng xuất", role: .destructive) {
                    Task { await vault.logout() }
                }
            } else {
                Text("Kết nối máy chủ PineVault và đăng nhập Gmail để nhận ngay 10 GB lưu trữ video riêng tư miễn phí.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    if showsCloseButton {
                        dismiss()
                        Task {
                            try? await Task.sleep(nanoseconds: 320_000_000)
                            showAccountSheet = true
                        }
                    } else {
                        showAccountSheet = true
                    }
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
        Section("YouTube Data API v3 (Tùy chọn)") {
            SecureField("AIzaSy...", text: $youtube.apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            Text("Trang chủ đã tự đề xuất video mới từ RSS chính thức của YouTube mà không cần API Key. Thêm API Key miễn phí để mở rộng Trending Việt Nam và tìm kiếm toàn YouTube.")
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
                "Ứng dụng sử dụng hoàn toàn API chính thống của Apple (AVPlayer, MPNowPlayingInfoCenter, DNS DoH) và nguồn chính thức của YouTube (Atom RSS, Data API v3, youtube-nocookie.com). " +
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
                    .foregroundStyle(controller.isConnectedOrConnecting ? PineTheme.emerald : .secondary)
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
