import SwiftUI

struct AccountSetupSheet: View {
    @ObservedObject var vault: VaultService
    var youtube: YouTubeService? = nil
    var onOpenAdvancedSettings: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var showDeleteConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                if !vault.accounts.isEmpty {
                    Section("Tài khoản Google đã kết nối") {
                        ForEach(vault.accounts) { account in
                            let isActive = account.id == vault.activeAccountId
                            Button {
                                PineHaptics.light()
                                Task { await vault.switchAccount(to: account.id, youtube: youtube) }
                            } label: {
                                HStack(spacing: 12) {
                                    let displayTitle = account.youtubeChannel?.title.isEmpty == false
                                        ? account.youtubeChannel!.title
                                        : (account.name.isEmpty ? account.email : account.name)
                                    let displayAvatar = (account.youtubeChannel?.avatarURL?.isEmpty == false
                                        ? account.youtubeChannel?.avatarURL
                                        : nil) ?? (account.picture.isEmpty ? nil : account.picture)

                                    ChannelAvatarView(
                                        name: displayTitle,
                                        size: 38,
                                        imageURL: displayAvatar
                                    )

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(vault.shortTag(for: account)) · \(displayTitle)")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)

                                        if let handle = account.youtubeChannel?.customUrl, !handle.isEmpty {
                                            Text("\(handle) · \(account.email)")
                                                .font(.caption)
                                                .foregroundStyle(PineTheme.emerald)
                                                .lineLimit(1)
                                        } else {
                                            Text(account.email)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    if isActive {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(PineTheme.emerald)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section {
                    Button {
                        PineHaptics.light()
                        Task { await vault.addGoogleAccount(youtube: youtube) }
                    } label: {
                        HStack {
                            if vault.isAuthenticating {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Đang kết nối Google...")
                            } else {
                                Label("+ Thêm tài khoản Google", systemImage: "person.badge.plus")
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(vault.isAuthenticating || vault.isConnectingYouTube)

                    Button {
                        PineHaptics.light()
                        Task { await vault.connectYouTubeChannel(youtube: youtube) }
                    } label: {
                        HStack {
                            if vault.isConnectingYouTube {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Đang kết nối kênh YouTube...")
                            } else {
                                Label(
                                    vault.isYouTubeConnected ? "Chọn lại kênh YouTube" : "Kết nối kênh YouTube",
                                    systemImage: "play.rectangle.on.rectangle"
                                )
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                    .tint(PineTheme.emerald)
                    .disabled(vault.isAuthenticating || vault.isConnectingYouTube)

                    if vault.isSignedIn {
                        Button {
                            PineHaptics.light()
                            Task { await vault.syncWithCloud(youtube: youtube) }
                        } label: {
                            HStack {
                                if vault.isSyncing {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Đang đồng bộ...")
                                } else {
                                    Label("Đồng bộ ngay", systemImage: "arrow.triangle.2.circlepath")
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
                    }
                } header: {
                    Text("Đồng bộ PC ↔ iPhone & YouTube")
                } footer: {
                    Text("Bấm \"Kết nối kênh YouTube\" để đồng bộ tên kênh, @handle, Kênh đăng ký, Video đã thích và Playlist từ YouTube (hỗ trợ chọn Tài khoản thương hiệu). Video đã xem và Xem sau đồng bộ riêng giữa PC và iPhone.")
                }

                if let ytSummary = vault.youtubeSyncSummary, !ytSummary.isEmpty {
                    Section {
                        Text(ytSummary)
                            .font(.footnote)
                            .foregroundStyle(PineTheme.emerald)
                    }
                }

                if let msg = vault.syncStatusMessage, !msg.isEmpty {
                    Section {
                        Text(msg)
                            .font(.footnote)
                            .foregroundStyle(PineTheme.emerald)
                    }
                }

                if let err = vault.errorMessage, !err.isEmpty {
                    Section {
                        Text(err)
                            .font(.footnote)
                            .foregroundStyle(.orange)

                        if !vault.hasGoogleSignInConfigured, let onOpenAdvancedSettings {
                            Button("Mở Tùy chọn nâng cao") {
                                onOpenAdvancedSettings()
                            }
                            .font(.footnote.bold())
                        }
                    }
                }
            }
            .navigationTitle("Tài khoản Google")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") {
                        dismiss()
                    }
                }
            }
            .task {
                await vault.refreshBridgeConfig(force: false)
            }
            .alert("Xóa vĩnh viễn tài khoản?", isPresented: $showDeleteConfirm) {
                Button("Hủy", role: .cancel) {}
                Button("Xóa vĩnh viễn", role: .destructive) {
                    Task { await vault.deleteActiveAccount() }
                }
            } message: {
                Text("Thao tác này sẽ xóa phiên đăng nhập và toàn bộ dữ liệu đồng bộ đám mây của tài khoản này.")
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct PineAssistantSheet: View {
    @ObservedObject var vault: VaultService
    var initialContext: String = ""
    @Environment(\.dismiss) private var dismiss

    @State private var promptInput = ""
    @State private var mode = "fast"
    @State private var replyText = ""
    @State private var isThinking = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                Picker("Chế độ phản hồi", selection: $mode) {
                    Text("Nhanh").tag("fast")
                    Text("Phân tích sâu").tag("deep")
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 8)

                ScrollView {
                    if replyText.isEmpty && !isThinking {
                        VStack(spacing: 10) {
                            Image(systemName: "sparkles")
                                .font(.title)
                                .foregroundStyle(PineTheme.lavenderButton)
                            Text("Trợ lý thông minh luôn sẵn sàng khi bạn cần")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text("Nhập câu hỏi, yêu cầu tóm tắt video hoặc gợi ý ý tưởng nội dung bên dưới.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(24)
                    } else if isThinking {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Đang xử lý...")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(24)
                    } else {
                        Text(replyText)
                            .font(.subheadline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .padding()
                    }
                }
                .background(PineTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)

                HStack(spacing: 8) {
                    TextField(
                        "",
                        text: $promptInput,
                        prompt: Text("Hỏi hoặc yêu cầu tóm tắt...").foregroundStyle(Color.secondary)
                    )
                    .textFieldStyle(.roundedBorder)
                    .foregroundStyle(.white)
                    .submitLabel(.send)
                    .onSubmit { sendPrompt() }

                    Button {
                        sendPrompt()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? .secondary : PineTheme.lavenderButton)
                    }
                    .disabled(promptInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isThinking)
                }
                .padding(.horizontal)
                .padding(.bottom, 12)
            }
            .background(PineTheme.bg)
            .navigationTitle("Trợ lý")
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

    private func sendPrompt() {
        let trimmed = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isThinking else { return }
        promptInput = ""
        isThinking = true
        Task {
            let answer = await vault.askAssistant(prompt: trimmed, contextText: initialContext, mode: mode)
            replyText = answer
            isThinking = false
        }
    }
}

struct QuickUploadSheet: View {
    @ObservedObject var vault: VaultService
    let onRequestAuth: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AccountSetupSheet(vault: vault) {
            dismiss()
            onRequestAuth()
        }
    }
}

struct VaultView: View {
    @StateObject private var vault = VaultService()
    @State private var showAccountSheet = false

    var body: some View {
        NavigationStack {
            List {
                Section("Tài khoản Google") {
                    if let user = vault.currentUser {
                        Text(user.email)
                    } else {
                        Button("Đăng nhập Google") {
                            showAccountSheet = true
                        }
                    }
                }
            }
            .navigationTitle("Tài khoản")
            .sheet(isPresented: $showAccountSheet) {
                AccountSetupSheet(vault: vault)
            }
        }
    }
}
