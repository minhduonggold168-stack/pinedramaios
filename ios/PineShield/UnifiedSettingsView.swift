import SwiftUI

struct UnifiedSettingsView: View {
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @ObservedObject var ytWeb: YouTubeWebSessionController
    @ObservedObject private var offlineStore = OfflineVideoStore.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    @Binding var showAccountSheet: Bool
    @Binding var showAssistantSheet: Bool
    var showsCloseButton: Bool = false
    var initialExpandAdvanced: Bool = false
    var onOpenYouTubeAuth: (() -> Void)? = nil

    @AppStorage("pineshield.dns.workerURL") private var customWorkerDNS = ""
    @AppStorage(DiagnosticLogger.enabledKey) private var diagnosticsEnabled = false
    @State private var diagnosticsNotice: String?
    @State private var showAdvancedConfig = false
    @State private var showYouTubeSignOutConfirm = false
    @State private var showRemotePCControl = false
    @State private var personalKeyInput = ""
    @State private var cacheNotice: String?
    @State private var storageBytes: Int64 = 0

    private var youtubeAccountTitle: String {
        if ytWeb.isYouTubeSignedIn {
            return YouTubeWebSessionController.sanitizeAccountCandidate(ytWeb.youtubeAccountName)
                ?? "Đã đăng nhập YouTube"
        }
        return "Chưa đăng nhập YouTube"
    }

    private var youtubeAccountSubtitle: String {
        if ytWeb.isYouTubeSignedIn {
            if let handle = YouTubeWebSessionController.sanitizeAccountCandidate(ytWeb.youtubeAccountHandle) {
                return handle
            }
            return "Phiên đăng nhập trực tiếp đang hoạt động."
        }
        return "Đăng nhập để xem Đề xuất cá nhân, Lịch sử xem & chuyển kênh."
    }

    var body: some View {
        NavigationStack {
            Form {
                youtubeWebAccountSection
                youtubeLanguageAndPlaybackSection
                cloudSyncNavigationSection
                adBlockSection
                assistantSection
                storageAndUpdateSection
                advancedConfigurationSection
                diagnosticsSection
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                storageBytes = vault.calculateTotalStorageBytes()
                ytWeb.refreshYouTubeAuthCookies()
                vault.clearTransientError()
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
            .alert("Đăng xuất YouTube?", isPresented: $showYouTubeSignOutConfirm) {
                Button("Hủy", role: .cancel) {}
                Button("Đăng xuất YouTube", role: .destructive) {
                    Task { await ytWeb.signOutYouTubeWeb() }
                }
            } message: {
                Text("Thao tác này xóa phiên đăng nhập Google/YouTube đang lưu trên trình xem của ứng dụng.")
            }
            .fullScreenCover(isPresented: $showRemotePCControl) {
                RemotePCControlView(vault: vault)
            }
        }
        .preferredColorScheme(.dark)
    }

    private var youtubeWebAccountSection: some View {
        Section {
            HStack(spacing: 12) {
                if ytWeb.isYouTubeSignedIn {
                    ChannelAvatarView(
                        name: youtubeAccountTitle,
                        size: 42,
                        imageURL: ytWeb.youtubeAccountAvatarURL
                    )
                } else {
                    Image(systemName: "person.crop.circle")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: 42, height: 42)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(youtubeAccountTitle)
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(youtubeAccountSubtitle)
                        .font(.caption)
                        .foregroundStyle(ytWeb.isYouTubeSignedIn ? PineTheme.emerald : .secondary)
                        .lineLimit(2)
                }
            }

            Button {
                PineHaptics.light()
                openSheetAfterOptionalDismiss {
                    onOpenYouTubeAuth?()
                }
            } label: {
                Label(
                    ytWeb.isYouTubeSignedIn ? "Đổi kênh / Đăng nhập lại" : "Đăng nhập YouTube",
                    systemImage: "play.rectangle.on.rectangle"
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(PineTheme.lavenderButton)
            .foregroundStyle(.black)

            if ytWeb.isYouTubeSignedIn {
                Button("Đăng xuất YouTube", role: .destructive) {
                    showYouTubeSignOutConfirm = true
                }
            }
        } header: {
            Text("Tài khoản YouTube (xem trực tiếp)")
        } footer: {
            Text("Phiên YouTube được lưu bền vững ngay trên máy và KHÔNG bị xóa khi bấm Dọn bộ nhớ đệm.")
        }
    }

    private var youtubeLanguageAndPlaybackSection: some View {
        Section {
            Picker("Ngôn ngữ YouTube", selection: Binding(
                get: { ytWeb.preferVietnameseYouTube },
                set: { ytWeb.setPreferVietnameseYouTube($0) }
            )) {
                Text("Tiếng Việt").tag(true)
                Text("Theo tài khoản").tag(false)
            }

            Picker("Tốc độ phát mặc định", selection: Binding(
                get: { ytWeb.playbackRate },
                set: { ytWeb.setPlaybackRate($0) }
            )) {
                ForEach(YouTubeWebSessionController.supportedPlaybackRates, id: \.self) { rate in
                    let label = rate == Double(Int(rate))
                        ? String(format: "%.0fx", rate)
                        : String(format: "%.2gx", rate)
                    Text(label).tag(rate)
                }
            }
        } header: {
            Text("Trải nghiệm xem")
        }
    }

    private var cloudSyncNavigationSection: some View {
        Section {
            NavigationLink {
                PineCloudSyncSettingsView(
                    vault: vault,
                    youtube: youtube,
                    showAccountSheet: $showAccountSheet
                )
            } label: {
                HStack {
                    Label("Đồng bộ PinePlay PC ↔ iPhone", systemImage: "arrow.triangle.2.circlepath.circle")
                    Spacer()
                    Text(vault.isSignedIn ? "Đã bật" : "Chưa bật")
                        .font(.subheadline)
                        .foregroundStyle(vault.isSignedIn ? PineTheme.emerald : .secondary)
                }
            }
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

                Text("Trong PinePlay: tự động không quảng cáo. Bật thêm lá chắn bên dưới để chặn quảng cáo trên Safari và ứng dụng khác.")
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

            Button {
                PineHaptics.light()
                showRemotePCControl = true
            } label: {
                HStack {
                    Label("Điều khiển PC từ xa", systemImage: "display")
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
                Text("Dung lượng đệm & video ngoại tuyến")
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
                    cacheNotice = "Đã dọn bộ nhớ đệm, vẫn giữ nguyên đăng nhập YouTube và PinePlay."
                }
            } label: {
                Label("Dọn bộ nhớ đệm", systemImage: "trash")
            }

            if !offlineStore.offlineVideos.isEmpty {
                Button("Xóa toàn bộ video ngoại tuyến (\(offlineStore.offlineVideos.count))", role: .destructive) {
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

    private var diagnosticsSection: some View {
        Section {
            Toggle("Ghi nhật ký chẩn đoán", isOn: $diagnosticsEnabled)
            if diagnosticsEnabled {
                Button {
                    UIPasteboard.general.string = DiagnosticLogger.shared.exportText()
                    diagnosticsNotice = "Đã sao chép nhật ký."
                } label: {
                    Label("Sao chép nhật ký", systemImage: "doc.on.doc")
                }
                Button("Xóa nhật ký", role: .destructive) {
                    DiagnosticLogger.shared.clear()
                    diagnosticsNotice = "Đã xóa nhật ký."
                }
                if let diagnosticsNotice {
                    Text(diagnosticsNotice)
                        .font(.caption)
                        .foregroundStyle(PineTheme.emerald)
                }
            }
        } header: {
            Text("Chẩn đoán")
        } footer: {
            Text("Mặc định tắt. Nhật ký chỉ lưu tạm trên máy, đã che đường dẫn và mã đăng nhập.")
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

private struct PineCloudSyncSettingsView: View {
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @Binding var showAccountSheet: Bool
    @State private var showDeleteConfirm = false

    var body: some View {
        Form {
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
                            Text(user.email)
                                .font(.caption)
                                .foregroundStyle(PineTheme.emerald)
                                .lineLimit(1)
                        }
                    }

                    Button {
                        showAccountSheet = true
                    } label: {
                        Label(
                            vault.accounts.count > 1
                                ? "Đổi tài khoản PinePlay (\(vault.accounts.count))"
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
                    Text("Tùy chọn: đăng nhập Google để đồng bộ ghi chú, video lưu, lịch sử tìm kiếm và Trợ lý giữa PinePlay PC và iPhone.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Button {
                        showAccountSheet = true
                    } label: {
                        Label("+ Thêm tài khoản Google", systemImage: "person.badge.plus")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }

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
            } footer: {
                Text("Mục này tách biệt hoàn toàn với phiên đăng nhập YouTube trực tiếp ở màn hình Cài đặt chính.")
            }
        }
        .navigationTitle("Đồng bộ PC ↔ iPhone")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            vault.clearTransientError()
        }
        .alert("Xóa vĩnh viễn tài khoản?", isPresented: $showDeleteConfirm) {
            Button("Hủy", role: .cancel) {}
            Button("Xóa vĩnh viễn", role: .destructive) {
                Task { await vault.deleteActiveAccount() }
            }
        } message: {
            Text("Thao tác này sẽ xóa phiên đồng bộ PinePlay và toàn bộ dữ liệu đám mây của tài khoản hiện tại.")
        }
        .preferredColorScheme(.dark)
    }
}
