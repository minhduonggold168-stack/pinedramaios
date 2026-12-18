import PhotosUI
import SwiftUI
import UIKit

struct AccountSetupSheet: View {
    private enum AccountField: Hashable {
        case email
        case displayName
        case otp
    }

    @ObservedObject var vault: VaultService
    var onOpenAdvancedSettings: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var emailInput = ""
    @State private var displayNameInput = ""
    @State private var otpCodeInput = ""
    @State private var otpSent = false
    @State private var resendSecondsRemaining = 0
    @State private var resendTask: Task<Void, Never>?
    @State private var localValidationError: String?
    @FocusState private var focusedField: AccountField?

    private var canSendOTP: Bool {
        vault.isConfigured
            && VaultService.isValidGmailAddress(emailInput)
            && !vault.isAuthenticating
            && !vault.isRefreshingBridge
            && resendSecondsRemaining == 0
    }

    private var canVerifyOTP: Bool {
        vault.isConfigured
            && otpSent
            && VaultService.isValidGmailAddress(emailInput)
            && otpCodeInput.count == 6
            && !vault.isAuthenticating
    }

    var body: some View {
        NavigationStack {
            Form {
                if let user = vault.currentUser {
                    Section("Đã đăng nhập") {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(user.email)
                                .font(.headline)
                            Text("Gói Free · 10 GB miễn phí · Phát nền như Spotify")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                        Button("Đăng xuất", role: .destructive) {
                            Task { await vault.logout() }
                        }
                    }
                } else {
                    gmailAndOTPSection
                    googleOAuthSection
                }
            }
            .navigationTitle("Đăng nhập Gmail")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") {
                        dismiss()
                    }
                }
            }
            .task {
                await vault.resolveBridgeServerURLIfNeeded()
                if vault.isConfigured {
                    await vault.fetchAuthConfig()
                }
            }
            .onChange(of: vault.isSignedIn) { _, isSignedIn in
                if isSignedIn {
                    resendTask?.cancel()
                    dismiss()
                }
            }
            .onDisappear {
                resendTask?.cancel()
            }
        }
        .preferredColorScheme(.dark)
    }

    private var gmailAndOTPSection: some View {
        Section {
            Text("Đăng nhập bằng mã OTP 6 số gửi qua máy chủ PineVault (không phải chọn tài khoản Google OAuth).")
                .font(.caption)
                .foregroundStyle(.secondary)

            if vault.isRefreshingBridge {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Đang tự động lấy URL máy chủ PineVault...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if vault.isServerOffline || vault.isBridgeConfiguredWithoutActivePC {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "pause.circle.fill")
                            .foregroundStyle(.yellow)
                        Text(VaultService.pcOfflineMessage)
                            .font(.caption.bold())
                            .foregroundStyle(.yellow)
                    }

                    if vault.hasBridgeConfigured {
                        Text("Bridge đã nạp: \(vault.bridgeEndpointDisplay)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    HStack(spacing: 10) {
                        Button("Thử kết nối lại") {
                            Task { await vault.refreshServerFromBridgeAndSync() }
                        }
                        .buttonStyle(.bordered)
                        .font(.caption.bold())

                        if let onOpenAdvancedSettings {
                            Button("Cài đặt nâng cao") {
                                onOpenAdvancedSettings()
                            }
                            .buttonStyle(.bordered)
                            .font(.caption.bold())
                        }
                    }
                }
                .padding(.vertical, 2)
            } else if !vault.isConfigured {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(VaultService.unconfiguredMessage)
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                    }

                    HStack(spacing: 10) {
                        if let onOpenAdvancedSettings {
                            Button("Cài đặt → Cấu hình nâng cao") {
                                onOpenAdvancedSettings()
                            }
                            .buttonStyle(.bordered)
                            .font(.caption.bold())
                        }

                        if vault.hasBridgeConfigured && !vault.useManualServerOverride {
                            Button("Đồng bộ lại") {
                                Task { await vault.refreshServerFromBridgeAndSync() }
                            }
                            .buttonStyle(.bordered)
                            .font(.caption.bold())
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            TextField(
                "",
                text: $emailInput,
                prompt: Text(verbatim: "Nhập Gmail (ten-ban@gmail.com)").foregroundStyle(Color.secondary)
            )
            .keyboardType(.emailAddress)
            .textContentType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.next)
            .focused($focusedField, equals: .email)
            .onSubmit {
                focusedField = .displayName
            }
            .foregroundStyle(.white)
            .onChange(of: emailInput) { _, _ in
                otpSent = false
                localValidationError = nil
            }

            TextField(
                "",
                text: $displayNameInput,
                prompt: Text(verbatim: "Tên hiển thị (tùy chọn)").foregroundStyle(Color.secondary)
            )
            .textContentType(.name)
            .submitLabel(.done)
            .focused($focusedField, equals: .displayName)
            .onSubmit {
                focusedField = nil
            }
            .foregroundStyle(.white)

            Button {
                focusedField = nil
                handleSendOTP()
            } label: {
                HStack {
                    if vault.isAuthenticating && resendSecondsRemaining == 0 {
                        ProgressView()
                            .controlSize(.small)
                        Text("Đang gửi mã xác thực...")
                    } else if resendSecondsRemaining > 0 {
                        Label("Gửi lại mã sau \(resendSecondsRemaining)s", systemImage: "clock")
                    } else {
                        Label("Gửi mã xác thực 6 số", systemImage: "envelope.badge.fill")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!canSendOTP)

            TextField(
                "",
                text: $otpCodeInput,
                prompt: Text(verbatim: "Mã OTP 6 số").foregroundStyle(Color.secondary)
            )
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            .focused($focusedField, equals: .otp)
            .foregroundStyle(.white)
            .onChange(of: otpCodeInput) { _, newValue in
                let digitsOnly = String(newValue.filter(\.isNumber).prefix(6))
                if digitsOnly != newValue {
                    otpCodeInput = digitsOnly
                }
                localValidationError = nil
            }

            Button {
                focusedField = nil
                handleVerifyOTP()
            } label: {
                Text("Xác nhận")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(!canVerifyOTP)

            if otpSent {
                Button {
                    openGmailInbox()
                } label: {
                    Label("Mở Gmail để lấy mã OTP", systemImage: "envelope.open.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }

            if let localValidationError {
                Text(localValidationError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            if let errorMessage = vault.errorMessage, !vault.isServerOffline {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            if let authMessage = vault.authMessage {
                Text(authMessage)
                    .font(.footnote)
                    .foregroundStyle(.blue)
            }
        } header: {
            Text("Nhận ngay 10 GB miễn phí qua Gmail")
        }
    }

    @ViewBuilder
    private var googleOAuthSection: some View {
        if vault.authConfig?.googleEnabled == true && !vault.isServerOffline {
            Section("Hoặc đăng nhập 1 chạm") {
                Button {
                    Task { await vault.signInWithGoogle() }
                } label: {
                    Label("Đăng nhập trực tiếp bằng Google", systemImage: "g.circle.fill")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(vault.isAuthenticating)
            }
        }
    }

    private func handleSendOTP() {
        localValidationError = nil
        vault.errorMessage = nil

        guard vault.isConfigured else {
            localValidationError = VaultService.unconfiguredMessage
            return
        }
        guard VaultService.isValidGmailAddress(emailInput) else {
            localValidationError = "Vui lòng nhập Gmail hợp lệ (kết thúc bằng @gmail.com)."
            return
        }

        Task {
            if await vault.requestOTP(email: emailInput, displayName: displayNameInput) != nil {
                otpSent = true
                focusedField = .otp
                startResendCooldown(seconds: 60)
            }
        }
    }

    private func handleVerifyOTP() {
        localValidationError = nil
        vault.errorMessage = nil

        guard vault.isConfigured else {
            localValidationError = VaultService.unconfiguredMessage
            return
        }
        guard otpSent else {
            localValidationError = "Vui lòng gửi mã xác thực 6 số trước khi xác nhận."
            return
        }
        guard VaultService.isValidGmailAddress(emailInput) else {
            localValidationError = "Vui lòng nhập đúng địa chỉ Gmail đã nhận mã."
            return
        }
        let cleanCode = otpCodeInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanCode.count == 6 else {
            localValidationError = "Vui lòng nhập đủ 6 chữ số của mã OTP."
            return
        }

        Task {
            let ok = await vault.verifyOTP(
                email: emailInput,
                code: cleanCode,
                displayName: displayNameInput
            )
            if ok {
                otpCodeInput = ""
                otpSent = false
                resendTask?.cancel()
                resendSecondsRemaining = 0
            }
        }
    }

    private func openGmailInbox() {
        if UIApplication.shared.canOpenURL(AppConfig.gmailAppURL) {
            openURL(AppConfig.gmailAppURL)
        } else {
            openURL(AppConfig.gmailWebFallbackURL)
        }
    }

    private func startResendCooldown(seconds: Int) {
        resendTask?.cancel()
        resendSecondsRemaining = seconds
        resendTask = Task { @MainActor in
            while !Task.isCancelled && resendSecondsRemaining > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { break }
                if resendSecondsRemaining > 0 {
                    resendSecondsRemaining -= 1
                }
            }
        }
    }
}

struct QuickUploadSheet: View {
    @ObservedObject var vault: VaultService
    let onRequestAuth: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var customUploadTitle = ""

    var body: some View {
        NavigationStack {
            Group {
                if !vault.isConfigured || !vault.isSignedIn {
                    VStack(spacing: 16) {
                        ContentUnavailableView(
                            "Chưa đăng nhập Kho Video",
                            systemImage: "person.crop.circle.badge.exclamationmark",
                            description: Text("Đăng nhập bằng Gmail để nhận 10 GB miễn phí và tải video lên lưu trữ.")
                        )
                        Button("Đăng nhập Gmail ngay") {
                            dismiss()
                            onRequestAuth()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding()
                } else {
                    Form {
                        if let quota = vault.quota {
                            Section("Dung lượng gói Free (10 GB)") {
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
                                    if let reserved = quota.reservedBytes, reserved > 0 {
                                        Text("Đang giữ chỗ upload: \(VaultService.formatBytes(reserved))")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                        }

                        Section("Tải video mới lên") {
                            TextField(
                                "",
                                text: $customUploadTitle,
                                prompt: Text("Tiêu đề video (tùy chọn)").foregroundStyle(Color.secondary)
                            )
                            .foregroundStyle(.white)

                            PhotosPicker(selection: $selectedPhotoItem, matching: .videos) {
                                Label("Chọn video từ iPhone để tải lên", systemImage: "icloud.and.arrow.up.fill")
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 6)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(vault.isUploading)

                            if let progress = vault.uploadProgress {
                                VStack(alignment: .leading, spacing: 6) {
                                    ProgressView(value: progress.fractionCompleted)
                                    Text("\(progress.statusText) (\(Int(progress.fractionCompleted * 100))%)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            if let errorMessage = vault.errorMessage {
                                Text(errorMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.red)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Tải video lên")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Đóng") {
                        dismiss()
                    }
                }
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                guard let newItem else { return }
                Task {
                    defer { selectedPhotoItem = nil }
                    do {
                        if let picked = try await newItem.loadTransferable(type: PickedMovie.self) {
                            defer { try? FileManager.default.removeItem(at: picked.url) }
                            let title = customUploadTitle
                            customUploadTitle = ""
                            await vault.uploadVideo(fileURL: picked.url, title: title)
                        }
                    } catch {
                        vault.errorMessage = "Không thể đọc video từ Ảnh: \(error.localizedDescription)"
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct VaultView: View {
    @StateObject private var vault = VaultService()
    @State private var showAccountSheet = false
    @State private var showUploadSheet = false

    var body: some View {
        NavigationStack {
            List {
                if !vault.isSignedIn {
                    Section {
                        Button("Đăng nhập Gmail (10 GB Free)") {
                            showAccountSheet = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    Section("Thư viện Kho 10 GB (\(vault.videos.count))") {
                        ForEach(vault.videos) { video in
                            Button(video.title) {
                                let entries = vault.videos.map {
                                    VaultQueueEntry(video: $0, remoteURL: vault.streamURL(for: $0))
                                }
                                VaultPlaybackManager.shared.play(
                                    video: video,
                                    remoteURL: vault.streamURL(for: video),
                                    inList: entries,
                                    presentSheet: true
                                )
                            }
                        }
                    }
                }
            }
            .navigationTitle("Kho Video Free 10 GB")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showUploadSheet = true
                    } label: {
                        Image(systemName: "icloud.and.arrow.up")
                    }
                }
            }
            .sheet(isPresented: $showAccountSheet) {
                AccountSetupSheet(vault: vault)
            }
            .sheet(isPresented: $showUploadSheet) {
                QuickUploadSheet(vault: vault) {
                    showAccountSheet = true
                }
            }
            .task {
                if vault.isConfigured {
                    await vault.connectAndSync()
                }
            }
        }
    }
}
