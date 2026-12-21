import SwiftUI
import UIKit

enum UnifiedTab: Hashable {
    case home
    case shorts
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
                        showSearchOverlay: $showSearchOverlay,
                        showSettingsSheet: $showSettingsSheet,
                        showAssistantSheet: $showAssistantSheet
                    )
                    .opacity((selectedTab == .home || selectedTab == .shorts) ? 1 : 0)
                    .allowsHitTesting(selectedTab == .home || selectedTab == .shorts)
                    .accessibilityHidden(selectedTab != .home && selectedTab != .shorts)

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
                            ? (ytWeb.youtubeAccountName ?? vault.currentUser?.displayName ?? "YouTube")
                            : (vault.currentUser?.displayName ?? "PinePlay"),
                        userPictureURL: ytWeb.youtubeAccountAvatarURL ?? vault.currentUser?.pictureURL,
                        isSignedIn: ytWeb.isYouTubeSignedIn || vault.isSignedIn,
                        onSelectHome: { wasOnHome in
                            if wasOnHome {
                                ytWeb.handleHomeTabRetapped()
                            } else if ytWeb.isShortsPage {
                                ytWeb.goHome()
                            }
                        },
                        onSelectShorts: {
                            ytWeb.openShorts()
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
        .onChange(of: ytWeb.isShortsPage) { _, inShorts in
            if selectedTab == .home && inShorts {
                withAnimation(PineTheme.youtubeSpring) { selectedTab = .shorts }
            } else if selectedTab == .shorts && !inShorts {
                withAnimation(PineTheme.youtubeSpring) { selectedTab = .home }
            }
        }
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
        .alert("Mở liên kết YouTube", isPresented: $showQuickLinkAlert) {
            TextField("Dán liên kết youtube.com / youtu.be...", text: $quickLinkInput)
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
                    quickLinkError = "Liên kết YouTube không hợp lệ."
                }
            }
        } message: {
            if let quickLinkError {
                Text(quickLinkError)
            } else {
                Text("Hỗ trợ youtube.com/watch?v=..., youtu.be/... và Shorts.")
            }
        }
        .alert("Tạo danh sách phát mới", isPresented: $showNewPlaylistAlert) {
            TextField("Tên danh sách phát (ví dụ: Nhạc thư giãn)", text: $newPlaylistName)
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
    var onSelectHome: ((Bool) -> Void)? = nil
    var onSelectShorts: (() -> Void)? = nil
    @Namespace private var tabPillNamespace

    var body: some View {
        HStack(spacing: 4) {
            dockButton(
                tab: .home,
                title: "Trang chủ",
                icon: selectedTab == .home ? "house.fill" : "house"
            )

            dockButton(
                tab: .shorts,
                title: "Shorts",
                icon: selectedTab == .shorts ? "play.square.stack.fill" : "play.square.stack"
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
                        .lineLimit(1)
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
        .padding(.horizontal, 14)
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
            if tab == .home {
                let wasOnHome = selectedTab == .home
                withAnimation(PineTheme.youtubeSpring) {
                    selectedTab = .home
                }
                onSelectHome?(wasOnHome)
            } else if tab == .shorts {
                withAnimation(PineTheme.youtubeSpring) {
                    selectedTab = .shorts
                }
                onSelectShorts?()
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
                    .lineLimit(1)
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

    private var profileName: String {
        if ytWeb.isYouTubeSignedIn,
           let realName = YouTubeWebSessionController.sanitizeAccountCandidate(ytWeb.youtubeAccountName) {
            return realName
        }
        if let name = vault.currentUser?.displayName,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return ytWeb.isYouTubeSignedIn ? "Tài khoản YouTube" : "PinePlay"
    }

    private var profileHandleSubtitle: String {
        if ytWeb.isYouTubeSignedIn {
            if let handle = YouTubeWebSessionController.sanitizeAccountCandidate(ytWeb.youtubeAccountHandle) {
                return handle
            }
            if let email = vault.currentUser?.email, !email.isEmpty {
                return email
            }
            return "Đã đăng nhập YouTube · Không quảng cáo"
        }
        return "Chưa đăng nhập YouTube"
    }

    private var profileAvatarURL: String? {
        ytWeb.youtubeAccountAvatarURL ?? vault.currentUser?.pictureURL
    }

    var body: some View {
        VStack(spacing: 0) {
            libraryTopBar

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    accountHeaderCard
                    youtubeLinksListSection
                    offlineStorageSection
                    localHistoryRow
                }
                .padding(.top, 6)
                .padding(.bottom, bottomInset)
            }
        }
        .background(PineTheme.bg)
    }

    private var libraryTopBar: some View {
        HStack {
            Text("Thư viện")
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(.white)
            Spacer()
            Button {
                PineHaptics.light()
                showSearchOverlay = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Tìm kiếm")

            Button {
                PineHaptics.light()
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

    private var accountHeaderCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ChannelAvatarView(
                    name: profileName,
                    size: 58,
                    imageURL: profileAvatarURL
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text(profileName)
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(profileHandleSubtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(ytWeb.isYouTubeSignedIn ? PineTheme.emerald : PineTheme.subtleText)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Button {
                    PineHaptics.light()
                    onOpenYouTubeAuth?()
                } label: {
                    Label(ytWeb.isYouTubeSignedIn ? "Đổi kênh" : "Đăng nhập", systemImage: "person.crop.circle")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(PineTheme.lavenderButton, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    PineHaptics.light()
                    showQuickLinkAlert = true
                } label: {
                    Label("Mở liên kết", systemImage: "link")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(PineTheme.pill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(PineTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
        )
        .padding(.horizontal, 14)
    }

    private var youtubeLinksListSection: some View {
        VStack(spacing: 0) {
            youtubeListRow(
                title: "Nhạc (YouTube Music)",
                icon: "music.note",
                tint: PineTheme.crimson,
                urlString: "https://music.youtube.com"
            )
            Divider().overlay(PineTheme.divider).padding(.leading, 50)
            youtubeListRow(
                title: "Kênh đăng ký",
                icon: "bell.badge.fill",
                tint: PineTheme.emerald,
                urlString: "https://m.youtube.com/feed/subscriptions"
            )
            Divider().overlay(PineTheme.divider).padding(.leading, 50)
            youtubeListRow(
                title: "Lịch sử xem",
                icon: "clock.arrow.circlepath",
                tint: PineTheme.lavenderButton,
                urlString: "https://m.youtube.com/feed/history"
            )
            Divider().overlay(PineTheme.divider).padding(.leading, 50)
            youtubeListRow(
                title: "Xem sau",
                icon: "clock.fill",
                tint: .white,
                urlString: "https://m.youtube.com/playlist?list=WL"
            )
            Divider().overlay(PineTheme.divider).padding(.leading, 50)
            youtubeListRow(
                title: "Video đã thích",
                icon: "hand.thumbsup.fill",
                tint: PineTheme.lavenderButton,
                urlString: "https://m.youtube.com/playlist?list=LL"
            )
            Divider().overlay(PineTheme.divider).padding(.leading, 50)
            youtubeListRow(
                title: "Danh sách phát",
                icon: "music.note.list",
                tint: .orange,
                urlString: "https://m.youtube.com/feed/playlists"
            )
            Divider().overlay(PineTheme.divider).padding(.leading, 50)
            youtubeListRow(
                title: "Trang cá nhân",
                icon: "person.crop.circle.fill",
                tint: PineTheme.emerald,
                urlString: "https://m.youtube.com/feed/you"
            )
        }
        .background(PineTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
        )
        .padding(.horizontal, 14)
    }

    private func youtubeListRow(
        title: String,
        icon: String,
        tint: Color,
        urlString: String
    ) -> some View {
        Button {
            PineHaptics.light()
            onOpenYouTubeWebPath?(urlString)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 24)
                Text(title)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PineTheme.subtleText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var offlineStorageSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Video đã tải ngoại tuyến")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PineTheme.subtleText)
                .padding(.horizontal, 18)

            Button {
                PineHaptics.light()
                libraryDetail = .offline
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(PineTheme.emerald)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Video đã tải về máy")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                        Text("\(offlineStore.offlineVideos.count) video · \(VaultService.formatBytes(offlineStore.totalOfflineBytes))")
                            .font(.system(size: 12.5))
                            .foregroundStyle(PineTheme.subtleText)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PineTheme.subtleText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .background(PineTheme.surface, in: RoundedRectangle(cornerRadius: 16))
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
        }
    }

    private var localHistoryRow: some View {
        Button {
            PineHaptics.light()
            libraryDetail = .history
        } label: {
            HStack(spacing: 12) {
                Text("Lịch sử trên máy này")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(PineTheme.subtleText)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(PineTheme.subtleText.opacity(0.75))
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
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
        case .offline: return "Video đã tải ngoại tuyến"
        case .favorites: return "Video đã thích"
        case .queue: return "Xem sau & Hàng đợi"
        case .history: return "Video đã xem"
        case .playlist(let pid):
            return youtube.playlists.first(where: { $0.id == pid })?.name ?? "Danh sách phát"
        }
    }

    @ViewBuilder
    private var offlineListContent: some View {
        let items = offlineStore.offlineVideos
        if items.isEmpty {
            Section {
                Text("Chưa có video ngoại tuyến nào.")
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
                Button("Xóa tất cả video ngoại tuyến", role: .destructive) {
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
                        Label("Phát cả danh sách (\(playlist.items.count) video)", systemImage: "play.fill")
                    }
                }
            }

            if playlist.items.isEmpty {
                Section {
                    Text("Danh sách phát đang trống.")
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
                    Button("Xóa danh sách phát này", role: .destructive) {
                        youtube.deletePlaylist(id: playlist.id)
                        dismiss()
                    }
                }
            }
        } else {
            Section {
                Text("Danh sách phát không còn tồn tại.")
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
                    VaultQueueEntry(video: $0, remoteURL: nil)
                }
                onPlayStart()
                playback.play(
                    video: video,
                    remoteURL: nil,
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
                            Label("Ngoại tuyến", systemImage: "arrow.down.circle.fill")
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
            }
        }
        .swipeActions(edge: .leading) {
            Button("Phát tiếp") {
                playback.playNext(video: video, remoteURL: nil)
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
                        prompt: Text(verbatim: "Tìm trên YouTube hoặc dán liên kết...").foregroundStyle(Color.secondary)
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
                            Text("Video đã tải ngoại tuyến")
                                .font(.subheadline.bold())
                                .foregroundStyle(PineTheme.emerald)
                                .padding(.horizontal, 14)

                            ForEach(localVaultMatches) { video in
                                VaultDetailRow(
                                    video: video,
                                    queueSource: localVaultMatches,
                                    vault: vault,
                                    copiedVideoID: .constant(nil)
                                ) {
                                    dismiss()
                                }
                                .padding(.horizontal, 14)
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
