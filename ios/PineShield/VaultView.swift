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
                                    let displayTitle = account.name.isEmpty ? account.email : account.name
                                    let displayAvatar = account.picture.isEmpty ? nil : account.picture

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

                                        Text(account.email)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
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
                    .disabled(vault.isAuthenticating)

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
                    Text("Đồng bộ PC ↔ iPhone (tùy chọn)")
                } footer: {
                    Text("Đồng bộ video lưu, ghi chú và Trợ lý giữa PC và iPhone. Để xem YouTube với Đề xuất, Lịch sử và Đổi kênh @handle, hãy dùng mục Tài khoản YouTube trong Cài đặt.")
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
    @State private var feedbackSent: String? = nil
    @State private var showRemotePCControl = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Label(vault.aiStatusDisplayLabel, systemImage: "cpu")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(PineTheme.emerald)
                    Spacer()
                    if let pc = vault.pcDeviceStatus {
                        Text(pc.hasRouterModel ? "Mô hình nhẹ \(pc.modelVersion)" : "Gợi ý web")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(PineTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal)
                .padding(.top, 8)

                if let pc = vault.pcDeviceStatus {
                    HStack(spacing: 10) {
                        Image(systemName: "desktopcomputer")
                            .foregroundStyle(PineTheme.lavenderButton)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Máy tính đã kết nối")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                            let ramLabel = pc.freeRamMb.map { "\($0) MB trống" } ?? "Không rõ RAM"
                            Text("\(pc.statusLabel) · \(ramLabel)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(10)
                    .background(PineTheme.surface, in: RoundedRectangle(cornerRadius: 10))
                    .padding(.horizontal)
                }

                Button {
                    PineHaptics.light()
                    showRemotePCControl = true
                } label: {
                    Label("Điều khiển PC (Xem màn hình)", systemImage: "display")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .tint(PineTheme.lavenderButton)
                .padding(.horizontal)

                ForEach(vault.pendingRemoteCommands) { cmd in
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Cần xác nhận trên điện thoại · \(cmd.action)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.orange)
                        if let userText = cmd.userText, !userText.isEmpty {
                            Text(userText)
                                .font(.caption)
                                .foregroundStyle(.white)
                        }
                        HStack(spacing: 10) {
                            Button("Xác nhận") {
                                Task { await vault.respondRemoteCommand(commandId: cmd.commandId, approved: true) }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(PineTheme.emerald)
                            .font(.caption.weight(.semibold))

                            Button("Hủy", role: .destructive) {
                                Task { await vault.respondRemoteCommand(commandId: cmd.commandId, approved: false) }
                            }
                            .buttonStyle(.bordered)
                            .font(.caption.weight(.semibold))
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(PineTheme.surface, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.horizontal)
                }

                Picker("Chế độ phản hồi", selection: $mode) {
                    Text("Nhanh").tag("fast")
                    Text("Phân tích sâu").tag("deep")
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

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
                        VStack(alignment: .leading, spacing: 12) {
                            Text(replyText)
                                .font(.subheadline)
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)

                            HStack(spacing: 10) {
                                Text("Phản hồi hữu ích?")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("👍 Đúng") {
                                    sendFeedback("ok")
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                                .tint(feedbackSent == "ok" ? PineTheme.emerald : Color.secondary)

                                Button("👎 Chưa đúng") {
                                    sendFeedback("bad")
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.bordered)
                                .tint(feedbackSent == "bad" ? Color.orange : Color.secondary)
                            }
                        }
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
        .task {
            await vault.fetchPCStatus()
            await vault.fetchPendingRemoteCommands()
        }
        .fullScreenCover(isPresented: $showRemotePCControl) {
            RemotePCControlView(vault: vault)
        }
    }

    private func sendPrompt() {
        let trimmed = promptInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isThinking else { return }
        promptInput = ""
        feedbackSent = nil
        isThinking = true
        Task {
            let answer = await vault.askAssistant(prompt: trimmed, contextText: initialContext, mode: mode)
            vault.lastAssistantLogId = UUID().uuidString
            replyText = answer
            isThinking = false
        }
    }

    private func sendFeedback(_ rating: String) {
        let logId = vault.lastAssistantLogId ?? UUID().uuidString
        feedbackSent = rating
        Task {
            _ = await vault.submitMobileRouterFeedback(logId: logId, feedback: rating)
        }
    }
}
