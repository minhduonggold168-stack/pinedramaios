import SwiftUI
import UIKit

enum UnifiedTab: Hashable {
    case home
    case library
    case settings
}

enum LibraryDetailDestination: Identifiable, Hashable {
    case offline
    case favorites
    case queue
    case history
    case playlist(String)

    var id: String {
        switch self {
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
    @StateObject private var ytWeb = YouTubeWebSessionController()
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    @State private var selectedTab: UnifiedTab = .home
    @State private var selectedCategory: YouTubeFeedCategory = .all
    @State private var activeYouTubeVideo: YouTubeVideoItem?
    @State private var isYouTubeMinimized = false
    @State private var libraryDetail: LibraryDetailDestination?

    @State private var showSearchOverlay = false
    @State private var showSettingsSheet = false
    @State private var openSettingsWithAdvancedExpanded = false
    @State private var showAccountSheet = false
    @State private var showAssistantSheet = false
    @State private var showQuickLinkAlert = false
    @State private var quickLinkInput = ""
    @State private var quickLinkError: String?
    @State private var showNewPlaylistAlert = false
    @State private var newPlaylistName = ""
    @State private var videoToAddToPlaylist: YouTubeVideoItem?

    private var ytMiniBottomClearance: CGFloat {
        playback.currentVideo != nil ? 146 : 82
    }

    private var scrollBottomInset: CGFloat {
        24
            + (playback.currentVideo != nil ? 70 : 0)
            + ((activeYouTubeVideo != nil && isYouTubeMinimized) ? 76 : 0)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            PineTheme.bg.ignoresSafeArea()

            VStack(spacing: 0) {
                ZStack {
                    // Persistent m.youtube.com session kept mounted across all tabs without reloading.
                    YouTubeWebHomeView(
                        webController: ytWeb,
                        showSettingsSheet: $showSettingsSheet,
                        showAssistantSheet: $showAssistantSheet
                    )
                    .opacity(selectedTab == .home ? 1 : 0)
                    .allowsHitTesting(selectedTab == .home)
                    .accessibilityHidden(selectedTab != .home)

                    if selectedTab == .library {
                        UnifiedLibraryView(
                            vault: vault,
                            youtube: youtube,
                            ytWeb: ytWeb,
                            libraryDetail: $libraryDetail,
                            showSearchOverlay: $showSearchOverlay,
                            showSettingsSheet: $showSettingsSheet,
                            showAccountSheet: $showAccountSheet,
                            showQuickLinkAlert: $showQuickLinkAlert,
                            showNewPlaylistAlert: $showNewPlaylistAlert,
                            videoToAddToPlaylist: $videoToAddToPlaylist,
                            bottomInset: scrollBottomInset,
                            onOpenYouTube: openYouTube,
                            onOpenYouTubeWebPath: openYouTubeWebURL,
                            onOpenYouTubeAuth: openYouTubeSignIn
                        )
                        .transition(.opacity)
                    } else if selectedTab == .settings {
                        UnifiedSettingsView(
                            vault: vault,
                            youtube: youtube,
                            ytWeb: ytWeb,
                            showAccountSheet: $showAccountSheet,
                            showAssistantSheet: $showAssistantSheet,
                            onOpenYouTubeAuth: openYouTubeSignIn
                        )
                        .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                VStack(spacing: 6) {
                    VaultMiniPlayerBar()
                    FloatingGlassDock(
                        selectedTab: $selectedTab,
                        userDisplayName: ytWeb.isYouTubeSignedIn
                            ? (ytWeb.youtubeAccountLabel ?? vault.currentUser?.displayName ?? "YouTube")
                            : (vault.currentUser?.displayName ?? "PinePlay"),
                        userPictureURL: vault.currentUser?.pictureURL,
                        isSignedIn: ytWeb.isYouTubeSignedIn || vault.isSignedIn,
                        onRetapHome: {
                            ytWeb.handleHomeTabRetapped()
                        }
                    )
                }
                .padding(.top, 6)
                .background(PineTheme.bg)
            }

            YouTubeWatchOverlay(
                activeVideo: $activeYouTubeVideo,
                isMinimized: $isYouTubeMinimized,
                service: youtube,
                playerController: ytPlayer,
                vault: vault,
                bottomDockClearance: ytMiniBottomClearance
            )
        }
        .preferredColorScheme(.dark)
        .onChange(of: playback.isPlaying) { _, isPlaying in
            if isPlaying {
                ytPlayer.pause()
                ytWeb.pause()
            }
        }
        .sheet(isPresented: $playback.isSheetPresented) {
            VaultPlayerSheet()
                .presentationDetents([.large])
        }
        .fullScreenCover(isPresented: $showSearchOverlay) {
            UnifiedSearchOverlay(
                vault: vault,
                youtube: youtube,
                videoToAddToPlaylist: $videoToAddToPlaylist,
                onOpenYouTube: { item in
                    showSearchOverlay = false
                    Task {
                        try? await Task.sleep(nanoseconds: 280_000_000)
                        openYouTube(item)
                    }
                }
            )
        }
        .sheet(isPresented: $showSettingsSheet) {
            UnifiedSettingsView(
                vault: vault,
                youtube: youtube,
                ytWeb: ytWeb,
                showAccountSheet: $showAccountSheet,
                showAssistantSheet: $showAssistantSheet,
                showsCloseButton: true,
                initialExpandAdvanced: openSettingsWithAdvancedExpanded,
                onOpenYouTubeAuth: openYouTubeSignIn
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .onDisappear {
                openSettingsWithAdvancedExpanded = false
            }
        }
        .sheet(isPresented: $showAssistantSheet) {
            PineAssistantSheet(
                vault: vault,
                initialContext: activeYouTubeVideo.map { "\($0.title) - \($0.channelTitle)" }
                    ?? (ytWeb.currentVideoTitle.isEmpty ? "" : "\(ytWeb.currentVideoTitle) - \(ytWeb.currentChannelName)")
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAccountSheet) {
            AccountSetupSheet(vault: vault, youtube: youtube) {
                showAccountSheet = false
                openSettingsWithAdvancedExpanded = true
                Task {
                    try? await Task.sleep(nanoseconds: 320_000_000)
                    showSettingsSheet = true
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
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
                        try? await Task.sleep(nanoseconds: 280_000_000)
                        openYouTube(item)
                    }
                }
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $videoToAddToPlaylist) { item in
            AddToPlaylistSheet(video: item, service: youtube)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
                .presentationBackgroundInteraction(.enabled(upThrough: .medium))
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
            youtube.onSyncItemQueued = { collection, itemId, payload, deleted in
                vault.queueSyncItem(collection: collection, itemId: itemId, payload: payload, deleted: deleted)
            }
            ytWeb.refreshYouTubeAuthCookies()
            await vault.refreshBridgeConfig(force: false)
            if vault.isSignedIn {
                await vault.syncWithCloud(youtube: youtube)
            }
        }
    }

    private func openYouTube(_ item: YouTubeVideoItem) {
        VaultPlaybackManager.shared.pause()
        ytWeb.pause()
        PineHaptics.light()
        withAnimation(PineTheme.youtubeSpring) {
            isYouTubeMinimized = false
            youtube.recordPlay(item)
            activeYouTubeVideo = item
        }
    }

    private func openYouTubeWebURL(_ urlString: String) {
        selectedTab = .home
        ytWeb.openYouTubePath(urlString)
    }

    private func openYouTubeSignIn() {
        selectedTab = .home
        ytWeb.openYouTubeSignInOrSwitcher()
    }
}

private struct FloatingGlassDock: View {
    @Binding var selectedTab: UnifiedTab
    let userDisplayName: String
    var userPictureURL: String? = nil
    let isSignedIn: Bool
    var onRetapHome: (() -> Void)? = nil
    @Namespace private var tabPillNamespace

    var body: some View {
        HStack(spacing: 6) {
            dockButton(
                tab: .home,
                title: "Trang chủ",
                icon: selectedTab == .home ? "house.fill" : "house"
            )

            Button {
                PineHaptics.light()
                withAnimation(PineTheme.youtubeSpring) {
                    selectedTab = .library
                }
            } label: {
                VStack(spacing: 3) {
                    if isSignedIn {
                        ChannelAvatarView(name: userDisplayName, size: 22, imageURL: userPictureURL)
                            .overlay(
                                Circle()
                                    .stroke(selectedTab == .library ? Color.white : Color.clear, lineWidth: 1.5)
                            )
                    } else {
                        Image(systemName: selectedTab == .library ? "rectangle.stack.fill" : "rectangle.stack")
                            .font(.system(size: 19, weight: .medium))
                    }
                    Text("Thư viện")
                        .font(.system(size: 10, weight: selectedTab == .library ? .bold : .medium))
                }
                .foregroundStyle(selectedTab == .library ? .white : PineTheme.subtleText)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background {
                    if selectedTab == .library {
                        Capsule()
                            .fill(Color.white.opacity(0.16))
                            .matchedGeometryEffect(id: "ACTIVE_TAB_PILL", in: tabPillNamespace)
                    }
                }
            }
            .buttonStyle(.plain)

            dockButton(
                tab: .settings,
                title: "Cài đặt",
                icon: selectedTab == .settings ? "gearshape.fill" : "gearshape"
            )
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .background(PineTheme.surface.opacity(0.68), in: Capsule())
        .overlay(
            Capsule()
                .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(0.58), radius: 16, y: 8)
        .padding(.horizontal, 16)
        .padding(.bottom, 6)
    }

    private func dockButton(
        tab: UnifiedTab,
        title: String,
        icon: String
    ) -> some View {
        let isActive = selectedTab == tab
        return Button {
            PineHaptics.light()
            if tab == .home && selectedTab == .home {
                onRetapHome?()
            } else {
                withAnimation(PineTheme.youtubeSpring) {
                    selectedTab = tab
                }
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 19, weight: .medium))
                Text(title)
                    .font(.system(size: 10, weight: isActive ? .bold : .medium))
            }
            .foregroundStyle(isActive ? .white : PineTheme.subtleText)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background {
                if isActive {
                    Capsule()
                        .fill(Color.white.opacity(0.16))
                        .matchedGeometryEffect(id: "ACTIVE_TAB_PILL", in: tabPillNamespace)
                }
            }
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
    @Binding var showAssistantSheet: Bool
    @Binding var showAccountSheet: Bool
    @Binding var videoToAddToPlaylist: YouTubeVideoItem?
    var bottomInset: CGFloat = 105
    let onOpenYouTube: (YouTubeVideoItem) -> Void

    @Namespace private var chipNamespace

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                youtubeFeedContent
            }
            .padding(.top, 8)
            .padding(.bottom, bottomInset)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                topNavigationBar
                categoryPillsBar
                Divider().overlay(PineTheme.divider)
            }
            .background(.ultraThinMaterial)
            .background(PineTheme.bg.opacity(0.68))
        }
        .refreshable {
            await youtube.loadHomeFeed(forceRefresh: true)
            if vault.isSignedIn {
                await vault.syncWithCloud(youtube: youtube)
            }
        }
        .background(PineTheme.bg)
    }

    private var topNavigationBar: some View {
        HStack(spacing: 10) {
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
                PineHaptics.light()
                showAssistantSheet = true
            } label: {
                Image(systemName: "sparkles")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel("Trợ lý")

            Button {
                PineHaptics.light()
                showSettingsSheet = true
            } label: {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel("Chặn quảng cáo & Cài đặt")

            Button {
                PineHaptics.light()
                showSearchOverlay = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
            }
            .accessibilityLabel("Tìm kiếm")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private var categoryPillsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(YouTubeFeedCategory.allCases.filter { $0 != .vault }) { category in
                    let isSelected = selectedCategory == category
                    Button {
                        PineHaptics.light()
                        withAnimation(PineTheme.youtubeSpring) {
                            selectedCategory = category
                        }
                    } label: {
                        Text(category.rawValue)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isSelected ? Color.black : Color.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background {
                                if isSelected {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(Color(white: 0.96))
                                        .matchedGeometryEffect(id: "CATEGORY_CHIP", in: chipNamespace)
                                } else {
                                    RoundedRectangle(cornerRadius: 8)
                                        .fill(PineTheme.pill.opacity(0.92))
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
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
    @State private var shimmerPhase: CGFloat = -0.7

    private var shimmerOverlay: some View {
        GeometryReader { geo in
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.0),
                    .init(color: Color.white.opacity(0.08), location: 0.48),
                    .init(color: .clear, location: 1.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .frame(width: geo.size.width * 1.4)
            .offset(x: shimmerPhase * geo.size.width * 1.6)
        }
        .clipped()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Rectangle()
                .fill(PineTheme.surface)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .overlay(shimmerOverlay)

            HStack(alignment: .top, spacing: 12) {
                Circle()
                    .fill(PineTheme.surface)
                    .frame(width: 38, height: 38)
                    .overlay(shimmerOverlay)
                    .clipShape(Circle())

                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(PineTheme.surface)
                        .frame(height: 14)
                        .overlay(shimmerOverlay)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                    RoundedRectangle(cornerRadius: 4)
                        .fill(PineTheme.surface)
                        .frame(width: 210, height: 12)
                        .overlay(shimmerOverlay)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }
                Spacer()
            }
            .padding(.horizontal, 12)
        }
        .onAppear {
            withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                shimmerPhase = 1.2
            }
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
    @ObservedObject var ytWeb: YouTubeWebSessionController
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    @Binding var libraryDetail: LibraryDetailDestination?
    @Binding var showSearchOverlay: Bool
    @Binding var showSettingsSheet: Bool
    @Binding var showAccountSheet: Bool
    @Binding var showQuickLinkAlert: Bool
    @Binding var showNewPlaylistAlert: Bool
    @Binding var videoToAddToPlaylist: YouTubeVideoItem?
    var bottomInset: CGFloat = 105
    let onOpenYouTube: (YouTubeVideoItem) -> Void
    var onOpenYouTubeWebPath: ((String) -> Void)? = nil
    var onOpenYouTubeAuth: (() -> Void)? = nil

    private var profileTitle: String {
        if ytWeb.isYouTubeSignedIn,
           let ytLabel = ytWeb.youtubeAccountLabel,
           !ytLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ytLabel
        }
        if let name = vault.currentUser?.displayName, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return ytWeb.isYouTubeSignedIn ? "Tài khoản YouTube" : "PinePlay"
    }

    private var profileSubtitle: String {
        if ytWeb.isYouTubeSignedIn {
            if let email = vault.currentUser?.email, !email.isEmpty {
                return "Đã đăng nhập YouTube · \(email)"
            }
            return "Đã đăng nhập YouTube trực tiếp · 0% QC"
        }
        if let user = vault.currentUser {
            return "Đồng bộ PinePlay · \(user.email)"
        }
        return "Chưa đăng nhập YouTube · 0% QC"
    }

    var body: some View {
        VStack(spacing: 0) {
            profileTopBar

            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    profileIdentityBlock
                    profileQuickPillsRow
                    youtubeDirectShortcutsSection
                    historyCarouselSection
                    libraryPlaylistsSection
                }
                .padding(.top, 4)
                .padding(.bottom, bottomInset)
            }
        }
        .background(PineTheme.bg)
    }

    private var profileTopBar: some View {
        HStack(spacing: 12) {
            Button {
                onOpenYouTubeAuth?()
            } label: {
                HStack(spacing: 6) {
                    Text(ytWeb.isYouTubeSignedIn ? "Chuyển kênh YouTube" : "Đăng nhập YouTube")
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
            ChannelAvatarView(
                name: profileTitle,
                size: 64,
                imageURL: vault.currentUser?.pictureURL
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(profileTitle)
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Text(profileSubtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(PineTheme.subtleText)
                    .lineLimit(1)

                if ytWeb.isYouTubeSignedIn {
                    Text("Đề xuất cá nhân, Kênh đăng ký, Lịch sử & Xem sau đang hoạt động")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(PineTheme.emerald)
                        .lineLimit(2)
                } else {
                    Text("Bấm Đăng nhập YouTube để đồng bộ đề xuất, lịch sử & kênh @handle")
                        .font(.system(size: 11.5))
                        .foregroundStyle(PineTheme.subtleText)
                        .lineLimit(2)
                }
            }

            Spacer()
        }
        .padding(.horizontal, 14)
    }

    private var profileQuickPillsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    PineHaptics.light()
                    onOpenYouTubeAuth?()
                } label: {
                    Text(ytWeb.isYouTubeSignedIn ? "Đổi kênh YouTube" : "Đăng nhập YouTube")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(PineTheme.lavenderButton)
                        .clipShape(Capsule())
                }

                Button {
                    PineHaptics.light()
                    showAccountSheet = true
                } label: {
                    Text(vault.isSignedIn ? "Đồng bộ PinePlay" : "Đồng bộ PC ↔ iPhone")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(PineTheme.pill)
                        .clipShape(Capsule())
                }

                Button {
                    PineHaptics.light()
                    showQuickLinkAlert = true
                } label: {
                    Label("Mở link", systemImage: "link")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(PineTheme.pill)
                        .clipShape(Capsule())
                }

                Button {
                    PineHaptics.light()
                    showSettingsSheet = true
                } label: {
                    Text("Chặn quảng cáo")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(PineTheme.pill)
                        .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 14)
        }
    }

    private var youtubeDirectShortcutsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("YouTube của bạn (trên cùng phiên)")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                youtubeShortcutCard(
                    title: "Kênh đăng ký",
                    icon: "bell.badge.fill",
                    tint: PineTheme.emerald,
                    urlString: "https://m.youtube.com/feed/subscriptions"
                )
                youtubeShortcutCard(
                    title: "Lịch sử xem",
                    icon: "clock.arrow.circlepath",
                    tint: PineTheme.lavenderButton,
                    urlString: "https://m.youtube.com/feed/history"
                )
                youtubeShortcutCard(
                    title: "Xem sau",
                    icon: "clock.fill",
                    tint: .white,
                    urlString: "https://m.youtube.com/playlist?list=WL"
                )
                youtubeShortcutCard(
                    title: "Video đã thích",
                    icon: "hand.thumbsup.fill",
                    tint: PineTheme.lavenderButton,
                    urlString: "https://m.youtube.com/playlist?list=LL"
                )
                youtubeShortcutCard(
                    title: "Danh sách phát",
                    icon: "music.note.list",
                    tint: .orange,
                    urlString: "https://m.youtube.com/feed/playlists"
                )
                youtubeShortcutCard(
                    title: "Trang cá nhân",
                    icon: "person.crop.circle.fill",
                    tint: PineTheme.emerald,
                    urlString: "https://m.youtube.com/feed/you"
                )
            }
            .padding(.horizontal, 14)
        }
    }

    private func youtubeShortcutCard(
        title: String,
        icon: String,
        tint: Color,
        urlString: String
    ) -> some View {
        Button {
            PineHaptics.light()
            onOpenYouTubeWebPath?(urlString)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .background(PineTheme.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
            )
        }
        .buttonStyle(.plain)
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
                let displayCount = max(playlist.items.count, playlist.itemCountHint ?? 0)
                let thumb = playlist.items.first?.thumbnailURL ?? playlist.thumbnailURL
                StackedLibraryCardRow(
                    title: playlist.name,
                    subtitle: playlist.isYouTubeRemote == true
                        ? "YouTube · \(displayCount) video"
                        : "Playlist · \(displayCount) video",
                    thumbnailURL: thumb,
                    fallbackIcon: "music.note.list",
                    lightCardStyle: false
                ) {
                    libraryDetail = .playlist(playlist.id)
                }
            }

            Text("Video đã tải Offline, Video đã thích và Lịch sử đồng bộ PC ↔ iPhone; các lối tắt phía trên mở trực tiếp phiên YouTube đã đăng nhập của bạn.")
                .font(.caption2)
                .foregroundStyle(PineTheme.subtleText)
                .padding(.horizontal, 14)
                .padding(.top, 2)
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

    @State private var copiedVideoID: String?

    var body: some View {
        NavigationStack {
            List {
                switch destination {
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
        case .offline: return "Video đã tải Offline"
        case .favorites: return "Video đã thích"
        case .queue: return "Xem sau & Hàng đợi"
        case .history: return "Video đã xem"
        case .playlist(let pid):
            return youtube.playlists.first(where: { $0.id == pid })?.name ?? "Playlist"
        }
    }

    @ViewBuilder
    private var offlineListContent: some View {
        let items = offlineStore.offlineVideos
        if items.isEmpty {
            Section {
                Text("Chưa có video Offline nào.")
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

            if playlist.items.isEmpty && playlist.isYouTubeRemote == true {
                Section {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Đang tải video trong playlist từ YouTube...")
                            .font(.subheadline)
                            .foregroundStyle(PineTheme.subtleText)
                    }
                    .task {
                        await vault.loadRemotePlaylistItems(playlistID: playlist.id, youtube: youtube)
                    }
                }
            } else if playlist.items.isEmpty {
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
                        if playlist.isYouTubeRemote != true {
                            for idx in offsets {
                                youtube.remove(videoID: playlist.items[idx].id, fromPlaylist: playlist.id)
                            }
                        }
                    }
                }
            }

            if playlist.isYouTubeRemote != true {
                Section {
                    Button("Xóa Playlist này", role: .destructive) {
                        youtube.deletePlaylist(id: playlist.id)
                        dismiss()
                    }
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
                    TextField(
                        "",
                        text: $query,
                        prompt: Text(verbatim: "Tìm trên YouTube hoặc dán link...").foregroundStyle(Color.secondary)
                    )
                    .font(.system(size: 15))
                    .foregroundStyle(.white)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($isFocused)
                    .onSubmit { submitSearch() }

                    if !query.isEmpty {
                        Button {
                            query = ""
                            youtube.clearSearch()
                            isFocused = true
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(PineTheme.subtleText)
                        }
                        .accessibilityLabel("Xóa từ khóa tìm kiếm")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(PineTheme.pill)
                .clipShape(Capsule())

                Button("Tìm") {
                    isFocused = false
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

                    if trimmed.isEmpty {
                        searchHistoryAndSuggestionsView
                    } else {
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

                        if let err = youtube.errorMessage, !youtube.isSearching {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 8) {
                                    Image(systemName: "magnifyingglass.circle")
                                        .foregroundStyle(.orange)
                                    Text(err)
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }

                                Button("Thử lại") {
                                    submitSearch()
                                }
                                .font(.caption.bold())
                                .buttonStyle(.bordered)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PineTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .padding(.horizontal, 14)
                        } else if !youtube.isSearching && youtube.searchResults.isEmpty && localVaultMatches.isEmpty && youtube.resolveDirectLink(trimmed) == nil {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Chưa có kết quả cho \"\(trimmed)\"")
                                    .font(.subheadline.bold())
                                    .foregroundStyle(.white)
                                Text("Bấm \"Tìm\" trên bàn phím hoặc chọn gợi ý từ khóa bên dưới.")
                                    .font(.caption)
                                    .foregroundStyle(PineTheme.subtleText)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(PineTheme.surface)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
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

    @ViewBuilder
    private var searchHistoryAndSuggestionsView: some View {
        if !youtube.recentSearches.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Tìm kiếm gần đây")
                        .font(.subheadline.bold())
                        .foregroundStyle(.white)
                    Spacer()
                    Button("Xóa tất cả") {
                        youtube.clearRecentSearches()
                    }
                    .font(.caption.bold())
                    .foregroundStyle(PineTheme.lavenderButton)
                }
                .padding(.horizontal, 14)

                ForEach(youtube.recentSearches, id: \.self) { recent in
                    HStack(spacing: 10) {
                        Button {
                            query = recent
                            isFocused = false
                            submitSearch()
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "clock.arrow.circlepath")
                                    .font(.subheadline)
                                    .foregroundStyle(PineTheme.subtleText)
                                Text(recent)
                                    .font(.subheadline)
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            youtube.removeRecentSearch(recent)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption)
                                .foregroundStyle(PineTheme.subtleText)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 4)
                }
            }
        }

        VStack(alignment: .leading, spacing: 10) {
            Text("Gợi ý tìm kiếm nhanh")
                .font(.subheadline.bold())
                .foregroundStyle(.white)
                .padding(.horizontal, 14)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(YouTubeService.suggestedSearchKeywords, id: \.self) { keyword in
                        Button {
                            query = keyword
                            isFocused = false
                            submitSearch()
                        } label: {
                            Text(keyword)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(PineTheme.pill)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
            }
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
