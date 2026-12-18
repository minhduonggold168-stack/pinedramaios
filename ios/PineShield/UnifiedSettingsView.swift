import SwiftUI

struct UnifiedSettingsView: View {
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @ObservedObject private var offlineStore = OfflineVideoStore.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    @Binding var showAccountSheet: Bool
    @Binding var showAssistantSheet: Bool
    var showsCloseButton: Bool = false
    var initialExpandAdvanced: Bool = false

    @AppStorage("pineshield.dns.workerURL") private var customWorkerDNS = ""
    @State private var showAdvancedConfig = false
    @State private var showDeleteConfirm = false
    @State private var personalKeyInput = ""
    @State private var cacheNotice: String?
    @State private var storageBytes: Int64 = 0

    var body: some View {
        NavigationStack {
            Form {
                accountAndSyncSection
                adBlockSection
                assistantSection
                storageAndUpdateSection
                advancedConfigurationSection
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                storageBytes = vault.calculateTotalStorageBytes()
                if initialExpandAdvanced {
                    showAdvancedConfig = true
                }
            }
            .onChange(of: initialExpandAdvanced) { _, shouldExpand in
                if shouldExpand {
                    showAdvancedConfig = true
                }
            }
            .task {
                await vault.refreshBridgeConfig(force: false)
            }
            .toolbar {
                if showsCloseButton {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Xong") {
                            dismiss()
                        }
                    }
                }
            }
            .alert("Xóa vĩnh viễn tài khoản?", isPresented: $showDeleteConfirm) {
                Button("Hủy", role: .cancel) {}
                Button("Xóa vĩnh viễn", role: .destructive) {
                    Task { await vault.deleteActiveAccount() }
                }
            } message: {
                Text("Thao tác này sẽ xóa phiên đăng nhập và toàn bộ dữ liệu đồng bộ đám mây của tài khoản hiện tại.")
            }
        }
        .preferredColorScheme(.dark)
    }

    private var accountAndSyncSection: some View {
        Section {
            if let user = vault.currentUser {
                HStack(spacing: 12) {
                    ChannelAvatarView(
                        name: user.displayName,
                        size: 40,
                        imageURL: user.pictureURL
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(user.displayName)
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let handle = user.channelHandle, !handle.isEmpty {
                            Text("\(handle) · \(user.email)")
                                .font(.caption)
                                .foregroundStyle(PineTheme.emerald)
                                .lineLimit(1)
                        } else {
                            Text(user.email)
                                .font(.caption)
                                .foregroundStyle(PineTheme.emerald)
                                .lineLimit(1)
                        }
                    }
                }

                Button {
                    PineHaptics.light()
                    Task { await vault.connectYouTubeChannel(youtube: youtube) }
                } label: {
                    HStack {
                        if vault.isConnectingYouTube {
                            ProgressView().controlSize(.small)
                            Text("Đang kết nối kênh YouTube...")
                        } else {
                            Label(
                                vault.isYouTubeConnected ? "Đổi / đồng bộ lại kênh YouTube" : "Kết nối kênh YouTube",
                                systemImage: "play.rectangle.on.rectangle"
                            )
                        }
                    }
                }
                .foregroundStyle(PineTheme.emerald)
                .disabled(vault.isConnectingYouTube)

                Button {
                    openSheetAfterOptionalDismiss {
                        showAccountSheet = true
                    }
                } label: {
                    Label(
                        vault.accounts.count > 1
                            ? "Đổi tài khoản Google (\(vault.accounts.count))"
                            : "+ Thêm tài khoản Google",
                        systemImage: "person.2"
                    )
                }

                Button {
                    PineHaptics.light()
                    Task { await vault.syncWithCloud(youtube: youtube) }
                } label: {
                    HStack {
                        Label("Đồng bộ ngay", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if vault.isSyncing {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(vault.isSyncing)

                Button("Đăng xuất") {
                    Task { await vault.logoutActiveAccount() }
                }

                Button("Xóa tài khoản & dữ liệu", role: .destructive) {
                    showDeleteConfirm = true
                }
            } else {
                Text("Đăng nhập bằng Google để đồng bộ video đã thích, lịch sử xem, kênh đăng ký và từ khóa giữa PC và iPhone.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Button {
                    openSheetAfterOptionalDismiss {
                        showAccountSheet = true
                    }
                } label: {
                    Label("+ Thêm tài khoản Google", systemImage: "person.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    PineHaptics.light()
                    Task { await vault.connectYouTubeChannel(youtube: youtube) }
                } label: {
                    HStack {
                        if vault.isConnectingYouTube {
                            ProgressView().controlSize(.small)
                            Text("Đang kết nối kênh YouTube...")
                        } else {
                            Label("Kết nối kênh YouTube", systemImage: "play.rectangle.on.rectangle")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(PineTheme.emerald)
                .disabled(vault.isConnectingYouTube)
            }

            if let ytSummary = vault.youtubeSyncSummary, !ytSummary.isEmpty {
                Text(ytSummary)
                    .font(.caption)
                    .foregroundStyle(PineTheme.emerald)
            }

            Text("Kênh đăng ký, Video đã thích và Playlist đồng bộ trực tiếp từ YouTube; Video đã xem & Xem sau đồng bộ qua PinePlay PC ↔ iPhone.")
                .font(.caption2)
                .foregroundStyle(.secondary)

            if let syncMsg = vault.syncStatusMessage, !syncMsg.isEmpty {
                Text(syncMsg)
                    .font(.caption)
                    .foregroundStyle(PineTheme.emerald)
            }

            if let errMsg = vault.errorMessage, !errMsg.isEmpty {
                Text(errMsg)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Tài khoản Google & Đồng bộ")
        }
    }

    private var adBlockSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(PineTheme.emerald)
                    Text("Chặn quảng cáo")
                        .font(.headline)
                        .foregroundStyle(.white)
                }

                Text("Trong PinePlay: tự động không quảng cáo. Bật thêm lá chắn bên dưới để chặn quảng cáo trên Safari và app khác.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    PineHaptics.light()
                    openURL(AppConfig.adguardDNSProfileURL)
                } label: {
                    Label("Bật chặn quảng cáo", systemImage: "shield.checkered")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(PineTheme.emerald)
                .foregroundStyle(.black)

                VStack(alignment: .leading, spacing: 5) {
                    Text("Hướng dẫn nhanh 3 bước:")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                    Text("1. Bấm \"Bật chặn quảng cáo\" rồi chọn Cho phép trên Safari.")
                    Text("2. Mở Cài đặt iPhone → Đã tải về hồ sơ → Cài đặt.")
                    Text("3. Vào Cài đặt chung → VPN & Quản lý thiết bị → chọn PineShield.")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                Button {
                    PineHaptics.light()
                    openURL(AppConfig.mullvadDNSProfileURL)
                } label: {
                    Label("Dùng bộ lọc dự phòng (Mullvad)", systemImage: "shield.lefthalf.filled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .padding(.vertical, 6)
        }
    }

    private var assistantSection: some View {
        Section {
            Button {
                openSheetAfterOptionalDismiss {
                    showAssistantSheet = true
                }
            } label: {
                HStack {
                    Label("Mở Trợ lý thông minh", systemImage: "sparkles")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Text("Trợ lý mặc định được thu gọn để không che màn hình khi bạn xem video.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Trợ lý")
        }
    }

    private var storageAndUpdateSection: some View {
        Section {
            HStack {
                Text("Phiên bản")
                Spacer()
                Text(vault.currentAppVersionString)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Text("Dung lượng đệm & Offline")
                Spacer()
                Text(VaultService.formatBytes(storageBytes))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button {
                PineHaptics.light()
                Task {
                    await vault.clearCache(youtube: youtube)
                    storageBytes = vault.calculateTotalStorageBytes()
                    cacheNotice = "Đã dọn bộ nhớ đệm, vẫn giữ nguyên đăng nhập."
                }
            } label: {
                Label("Dọn bộ nhớ đệm", systemImage: "trash")
            }

            if !offlineStore.offlineVideos.isEmpty {
                Button("Xóa toàn bộ video Offline (\(offlineStore.offlineVideos.count))", role: .destructive) {
                    offlineStore.clearAllOffline()
                    storageBytes = vault.calculateTotalStorageBytes()
                }
            }

            Button {
                PineHaptics.light()
                Task { await vault.checkForAppUpdate() }
            } label: {
                HStack {
                    Label("Kiểm tra cập nhật", systemImage: "arrow.down.app")
                    Spacer()
                    if vault.isCheckingUpdate {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(vault.isCheckingUpdate)

            if let updateMsg = vault.updateStatusMessage, !updateMsg.isEmpty {
                Text(updateMsg)
                    .font(.caption)
                    .foregroundStyle(vault.hasAvailableUpdate ? PineTheme.emerald : .secondary)
            }

            if vault.hasAvailableUpdate {
                Button {
                    openURL(AppConfig.githubReleasesPageURL)
                } label: {
                    Label("Mở trang tải bản mới (.ipa)", systemImage: "arrow.up.right.square.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }

            if let cacheNotice {
                Text(cacheNotice)
                    .font(.caption)
                    .foregroundStyle(PineTheme.emerald)
            }
        } header: {
            Text("Lưu trữ & Cập nhật")
        }
    }

    private var advancedConfigurationSection: some View {
        Section {
            DisclosureGroup("Tùy chọn nâng cao", isExpanded: $showAdvancedConfig) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Khóa Trợ lý cá nhân (tùy chọn)")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    HStack {
                        SecureField(
                            "",
                            text: $personalKeyInput,
                            prompt: Text(vault.hasPersonalGeminiKey ? "Đã lưu an toàn trên máy..." : "Nhập khóa Google AI Studio...").foregroundStyle(Color.secondary)
                        )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(.white)

                        Button("Lưu") {
                            vault.savePersonalGeminiKey(personalKeyInput)
                            personalKeyInput = ""
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Mã ứng dụng Google iOS (tùy chọn)")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    TextField(
                        "",
                        text: $vault.customIosClientIdOverride,
                        prompt: Text(verbatim: "Tự lấy từ máy chủ mặc định...").foregroundStyle(Color.secondary)
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 8) {
                    Text("URL máy chủ lọc riêng (tùy chọn)")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    TextField(
                        "",
                        text: $customWorkerDNS,
                        prompt: Text(verbatim: "https://...workers.dev").foregroundStyle(Color.secondary)
                    )
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)

                    if let workerProfileURL = sanitizedWorkerProfileURL(mode: "standard") {
                        Button {
                            openURL(workerProfileURL)
                        } label: {
                            Label("Cài hồ sơ riêng trên Safari", systemImage: "arrow.up.right.square")
                        }
                        .font(.caption.bold())
                    }
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Khóa tìm kiếm YouTube cá nhân (tùy chọn)")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    SecureField(
                        "",
                        text: $youtube.apiKey,
                        prompt: Text(verbatim: "Không bắt buộc...").foregroundStyle(Color.secondary)
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)
                }
                .padding(.vertical, 4)
            }
        }
    }

    private func openSheetAfterOptionalDismiss(_ action: @escaping () -> Void) {
        if showsCloseButton {
            dismiss()
            Task {
                try? await Task.sleep(nanoseconds: 320_000_000)
                action()
            }
        } else {
            action()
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
