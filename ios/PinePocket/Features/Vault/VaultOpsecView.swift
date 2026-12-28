import SwiftUI

/// Simple, jargon-free Vault (`Kho`) tab with 4 natural Vietnamese sections:
/// `Video đã làm`, `Mô hình 3D`, `Âm thanh & Phụ đề`, and `Kết nối máy tính`.
/// Keychain storage, local persistence, and iCloud backup exclusion run silently in the background.
struct VaultOpsecView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject var vaultManager: VaultManager
    @ObservedObject var studioStore: StudioStore
    @ObservedObject var pineDeskClient: PineDeskClient

    @State private var showPCConfigSheet = false
    @State private var hostInput = ""
    @State private var portInput = "8765"
    @State private var rustDeskInput = ""
    @State private var tokenInput = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Video đã làm") {
                    if studioStore.videos.isEmpty {
                        Text("Chưa có video nào được lưu.")
                            .font(.subheadline)
                            .foregroundStyle(PinePocketTheme.secondaryText)
                    } else {
                        ForEach(studioStore.videos) { item in
                            HStack(spacing: 12) {
                                Button {
                                    appState.openStudioVideo(item.url)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "film")
                                            .foregroundStyle(PinePocketTheme.geminiAccent)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.name)
                                                .font(.subheadline)
                                                .foregroundStyle(PinePocketTheme.primaryText)
                                                .lineLimit(1)
                                            Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                                                .font(.caption2)
                                                .foregroundStyle(PinePocketTheme.secondaryText)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                Spacer()
                                ShareLink(item: item.url) {
                                    Image(systemName: "square.and.arrow.up")
                                        .foregroundStyle(PinePocketTheme.secondaryText)
                                }
                            }
                            .swipeActions {
                                Button("Xóa", role: .destructive) {
                                    studioStore.deleteItem(at: item.url)
                                }
                            }
                        }
                    }
                }
                .listRowBackground(PinePocketTheme.geminiSurface)

                Section("Mô hình 3D") {
                    if studioStore.models3D.isEmpty {
                        Text("Chưa có mô hình 3D nào được lưu.")
                            .font(.subheadline)
                            .foregroundStyle(PinePocketTheme.secondaryText)
                    } else {
                        ForEach(studioStore.models3D) { item in
                            HStack(spacing: 12) {
                                Button {
                                    appState.openStudio3D(item.url)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: "cube")
                                            .foregroundStyle(PinePocketTheme.geminiAccent)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.name)
                                                .font(.subheadline)
                                                .foregroundStyle(PinePocketTheme.primaryText)
                                                .lineLimit(1)
                                            Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                                                .font(.caption2)
                                                .foregroundStyle(PinePocketTheme.secondaryText)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                                Spacer()
                                ShareLink(item: item.url) {
                                    Image(systemName: "square.and.arrow.up")
                                        .foregroundStyle(PinePocketTheme.secondaryText)
                                }
                            }
                            .swipeActions {
                                Button("Xóa", role: .destructive) {
                                    studioStore.deleteItem(at: item.url)
                                }
                            }
                        }
                    }
                }
                .listRowBackground(PinePocketTheme.geminiSurface)

                Section("Âm thanh & Phụ đề") {
                    if studioStore.audioSubtitles.isEmpty {
                        Text("Chưa có tệp âm thanh hoặc phụ đề.")
                            .font(.subheadline)
                            .foregroundStyle(PinePocketTheme.secondaryText)
                    } else {
                        ForEach(studioStore.audioSubtitles) { item in
                            HStack(spacing: 12) {
                                Image(systemName: item.url.pathExtension.lowercased() == "srt" || item.url.pathExtension.lowercased() == "vtt" ? "captions.bubble" : "waveform")
                                    .foregroundStyle(PinePocketTheme.geminiAccent)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.subheadline)
                                        .foregroundStyle(PinePocketTheme.primaryText)
                                        .lineLimit(1)
                                    Text(ByteCountFormatter.string(fromByteCount: item.sizeBytes, countStyle: .file))
                                        .font(.caption2)
                                        .foregroundStyle(PinePocketTheme.secondaryText)
                                }
                                Spacer()
                                ShareLink(item: item.url) {
                                    Image(systemName: "square.and.arrow.up")
                                        .foregroundStyle(PinePocketTheme.secondaryText)
                                }
                            }
                            .swipeActions {
                                Button("Xóa", role: .destructive) {
                                    studioStore.deleteItem(at: item.url)
                                }
                            }
                        }
                    }
                }
                .listRowBackground(PinePocketTheme.geminiSurface)

                Section("Kết nối máy tính") {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(
                                pineDeskClient.isConfigured ? "PineDesk PC (\(pineDeskClient.host):\(pineDeskClient.port))" : "Chưa thêm máy tính",
                                systemImage: pineDeskClient.isConnected ? "desktopcomputer" : "desktopcomputer.trianglebadge.exclamationmark"
                            )
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(PinePocketTheme.primaryText)
                            Spacer()
                            Circle()
                                .fill(pineDeskClient.isConnected ? PinePocketTheme.statusOK : PinePocketTheme.tertiaryText)
                                .frame(width: 8, height: 8)
                        }
                        Text(pineDeskClient.statusMessage)
                            .font(.caption)
                            .foregroundStyle(PinePocketTheme.secondaryText)
                    }

                    Button {
                        appState.selectedTab = .pc
                    } label: {
                        Label("Mở màn hình máy tính", systemImage: "rectangle.landscape.rotate")
                    }
                    .disabled(!pineDeskClient.isConfigured)

                    Button {
                        hostInput = pineDeskClient.host
                        portInput = String(pineDeskClient.port)
                        rustDeskInput = pineDeskClient.rustDeskID
                        tokenInput = ""
                        showPCConfigSheet = true
                    } label: {
                        Label(pineDeskClient.isConfigured ? "Sửa kết nối máy tính" : "Thêm máy tính", systemImage: "slider.horizontal.3")
                    }

                    if pineDeskClient.isConfigured {
                        Button("Gỡ kết nối máy tính", role: .destructive) {
                            pineDeskClient.clearConfiguration()
                        }
                    }
                }
                .listRowBackground(PinePocketTheme.geminiSurface)
            }
            .scrollContentBackground(.hidden)
            .background(PinePocketTheme.geminiCanvas.ignoresSafeArea())
            .navigationTitle("Kho")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable {
                studioStore.refreshMediaAsync()
            }
            .onAppear {
                studioStore.refreshMediaAsync()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        if vaultManager.isUnlocked {
                            vaultManager.lockAll()
                        } else {
                            Task { await vaultManager.authenticateToUnlock() }
                        }
                    } label: {
                        Image(systemName: vaultManager.isUnlocked ? "lock.open" : "lock")
                    }
                }
            }
            .sheet(isPresented: $showPCConfigSheet) {
                NavigationStack {
                    Form {
                        Section("Địa chỉ máy tính") {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("IP / Tailscale")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(PinePocketTheme.secondaryText)
                                TextField("VD: 100.109.154.96 hoặc 192.168.1.140", text: $hostInput)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                                if PineDeskClient.looksLikePairingToken(hostInput) {
                                    Text("Bạn đang dán Mã kết nối vào ô IP. Hãy dán xuống ô \"Mã kết nối\" bên dưới.")
                                        .font(.caption2)
                                        .foregroundStyle(PinePocketTheme.statusWarn)
                                }
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Cổng")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(PinePocketTheme.secondaryText)
                                TextField("8765", text: $portInput)
                                    .keyboardType(.numberPad)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("ID RustDesk (tùy chọn)")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(PinePocketTheme.secondaryText)
                                TextField("VD: 123 456 789", text: $rustDeskInput)
                                    .textInputAutocapitalization(.never)
                                    .autocorrectionDisabled()
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("Mã kết nối")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(PinePocketTheme.secondaryText)
                                SecureField(pineDeskClient.hasSavedToken ? "Để trống để giữ mã cũ" : "PD-XXXX-XXXX-XXXX", text: $tokenInput)
                                    .textInputAutocapitalization(.characters)
                                    .autocorrectionDisabled()
                            }
                        }
                    }
                    .navigationTitle("Kết nối máy tính")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Hủy") { showPCConfigSheet = false }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Lưu") {
                                pineDeskClient.saveConfiguration(
                                    host: hostInput,
                                    port: Int(portInput) ?? 8765,
                                    rustDeskID: rustDeskInput,
                                    tokenInput: tokenInput
                                )
                                tokenInput = ""
                                showPCConfigSheet = false
                                Task { _ = await pineDeskClient.testConnection() }
                            }
                            .disabled(PineDeskClient.looksLikePairingToken(hostInput))
                        }
                    }
                }
                .preferredColorScheme(.dark)
            }
        }
    }
}
