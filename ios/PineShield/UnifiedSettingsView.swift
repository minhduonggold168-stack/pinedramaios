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
                dnsProtectionSection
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

    private var dnsProtectionSection: some View {
        Section {
            #if PINESHIELD_TUNNEL
            BuiltInDNSSettingsBlock()
            #endif

            Button {
                openURL(AppConfig.adguardDNSProfileURL)
            } label: {
                Label("Cài hồ sơ DNS 1 chạm qua Safari (Miễn phí)", systemImage: "safari.fill")
            }

            Button {
                openURL(AppConfig.mullvadDNSProfileURL)
            } label: {
                Label("Hồ sơ dự phòng Mullvad AdBlock DNS", systemImage: "shield.lefthalf.filled")
            }
        } header: {
            Text("Chặn Quảng Cáo DNS (iOS 18–27)")
        } footer: {
            Text("Hồ sơ .mobileconfig hoạt động ngay trên iOS 18–27 sau khi chọn Cho phép và Cài đặt trong Cài đặt iPhone.")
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
                    Text("URL máy chủ PineVault & Bridge")
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)

                    Text(vault.isConfigured ? vault.vaultBaseURL : VaultService.unconfiguredMessage)
                        .font(.caption)
                        .foregroundStyle(vault.isConfigured ? Color.primary : Color.orange)
                        .textSelection(.enabled)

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
                        Text("BRIDGE_CONFIG_URL trong AppConfig.swift đang trống. Hãy điền URL bridge/ hoặc bật Ghi đè URL thủ công để kiểm thử.")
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
                            prompt: Text("https://...trycloudflare.com").foregroundStyle(Color.secondary)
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
                        prompt: Text("https://pineshield-doh.ten-ban.workers.dev").foregroundStyle(Color.secondary)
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
                        prompt: Text("AIzaSy...").foregroundStyle(Color.secondary)
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .foregroundStyle(.white)

                    Text("Tùy chọn: Trang chủ đã tự đề xuất video từ RSS chính thức; thêm API Key để tìm toàn YouTube & lấy ảnh kênh HD.")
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
