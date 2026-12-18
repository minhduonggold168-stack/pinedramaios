import SwiftUI

struct UnifiedSettingsView: View {
    @ObservedObject var vault: VaultService
    @ObservedObject var youtube: YouTubeService
    @ObservedObject private var offlineStore = OfflineVideoStore.shared
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    @Binding var showAccountSheet: Bool
    @Binding var showUploadSheet: Bool
    var showsCloseButton: Bool = false
    var initialExpandAdvanced: Bool = false

    @AppStorage("pineshield.dns.workerURL") private var customWorkerDNS = ""
    @State private var showAdvancedConfig = false

    var body: some View {
        NavigationStack {
            Form {
                accountAndStorageSection
                adBlockSection
                offlineStorageSection
                advancedConfigurationSection
            }
            .navigationTitle("Cài đặt")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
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
                await vault.resolveBridgeServerURLIfNeeded()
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
        }
        .preferredColorScheme(.dark)
    }

    private var accountAndStorageSection: some View {
        Section("Tài khoản & Kho 10 GB Free") {
            if let user = vault.currentUser {
                VStack(alignment: .leading, spacing: 4) {
                    Text(user.email)
                        .font(.headline)
                    Text("Gói Free · 10 GB miễn phí · Phát nền tắt màn hình")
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

                Button("Đổi tài khoản Gmail") {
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
                Text("Đăng nhập bằng Gmail để nhận ngay 10 GB lưu trữ video riêng tư miễn phí.")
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
                    Label("Đăng nhập Gmail", systemImage: "person.badge.key.fill")
                }
                .buttonStyle(.borderedProminent)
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
                    Text("3. Vào Cài đặt chung → VPN & Quản lý thiết bị → DNS → chọn PineShield.")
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

    private var offlineStorageSection: some View {
        Section {
            HStack(spacing: 12) {
                Text("Dung lượng đã tải")
                Spacer()
                Text("\(offlineStore.offlineVideos.count) video · \(VaultService.formatBytes(offlineStore.totalOfflineBytes))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if !offlineStore.offlineVideos.isEmpty {
                Button("Xóa toàn bộ video Offline", role: .destructive) {
                    offlineStore.clearAllOffline()
                }
            }
        } header: {
            Text("Bộ nhớ Offline")
        } footer: {
            Text("Video tải Offline nằm trong bộ nhớ riêng của app và phát được ngay khi không có mạng.")
        }
    }

    private var advancedConfigurationSection: some View {
        Section {
            DisclosureGroup("Cấu hình nâng cao", isExpanded: $showAdvancedConfig) {
                VStack(alignment: .leading, spacing: 10) {
                    if vault.hasBridgeConfigured {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Trạm điều phối (Bridge đã nạp sẵn)")
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            Text(vault.bridgeEndpointDisplay)
                                .font(.caption2.monospaced())
                                .foregroundStyle(PineTheme.emerald)
                                .textSelection(.enabled)
                        }
                    }

                    Text("Máy chủ Kho Video (PineVault)")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    if vault.isConfigured && !vault.isServerOffline {
                        Text(vault.vaultBaseURL)
                            .font(.caption)
                            .foregroundStyle(Color.primary)
                            .textSelection(.enabled)
                    } else if vault.hasBridgeConfigured && !vault.useManualServerOverride {
                        Text(VaultService.pcOfflineMessage)
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(VaultService.unconfiguredMessage)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    HStack(spacing: 10) {
                        Button {
                            Task { await vault.refreshServerFromBridgeAndSync() }
                        } label: {
                            Label("Làm mới URL máy chủ", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                        .disabled(vault.isRefreshingBridge || vault.useManualServerOverride)

                        if vault.isRefreshingBridge || vault.isLoading {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }

                    if !vault.hasBridgeConfigured && !vault.useManualServerOverride {
                        Text("BRIDGE_CONFIG_URL trong AppConfig.swift đang trống. Hãy bật Ghi đè URL thủ công để kiểm thử.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    if let bridgeStatus = vault.bridgeStatusMessage, !bridgeStatus.isEmpty {
                        Text(bridgeStatus)
                            .font(.caption2)
                            .foregroundStyle(vault.isServerOffline ? .yellow : .secondary)
                    }

                    Toggle("Ghi đè URL thủ công", isOn: $vault.useManualServerOverride)
                        .onChange(of: vault.useManualServerOverride) { _, isManual in
                            if !isManual && vault.hasBridgeConfigured {
                                Task { await vault.refreshServerFromBridgeAndSync() }
                            }
                        }

                    if vault.useManualServerOverride {
                        TextField(
                            "",
                            text: $vault.vaultBaseURL,
                            prompt: Text(verbatim: "https://...trycloudflare.com").foregroundStyle(Color.secondary)
                        )
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .foregroundStyle(.white)

                        HStack {
                            Button("Kết nối & Kiểm tra") {
                                Task { await vault.connectAndSync() }
                            }
                            .buttonStyle(.bordered)

                            if !AppConfig.DEFAULT_VAULT_SERVER_URL.isEmpty {
                                Button("Mặc định") {
                                    vault.vaultBaseURL = AppConfig.DEFAULT_VAULT_SERVER_URL
                                    Task { await vault.connectAndSync() }
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }

                    if let vaultError = vault.errorMessage, !vaultError.isEmpty {
                        Text(vaultError)
                            .font(.caption2)
                            .foregroundStyle(vault.isServerOffline ? .yellow : .red)
                    }
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 8) {
                    Text("URL Cloudflare Worker DNS riêng")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    TextField(
                        "",
                        text: $customWorkerDNS,
                        prompt: Text(verbatim: "https://pineshield-doh.ten-ban.workers.dev").foregroundStyle(Color.secondary)
                    )
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)

                    if let workerProfileURL = sanitizedWorkerProfileURL(mode: "standard") {
                        Button {
                            openURL(workerProfileURL)
                        } label: {
                            Label("Cài hồ sơ Worker trên Safari", systemImage: "arrow.up.right.square")
                        }
                        .font(.caption.bold())
                    }
                }
                .padding(.vertical, 4)

                VStack(alignment: .leading, spacing: 8) {
                    Text("YouTube Data API v3 Key")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    SecureField(
                        "",
                        text: $youtube.apiKey,
                        prompt: Text(verbatim: "AIzaSy...").foregroundStyle(Color.secondary)
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)

                    Text("Tùy chọn: Trang chủ đã tự đề xuất video; thêm API Key nếu muốn dùng hạn mức Google Data API riêng.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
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
