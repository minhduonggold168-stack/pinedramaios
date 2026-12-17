import PhotosUI
import SwiftUI
import UIKit

struct AccountSetupSheet: View {
    @ObservedObject var vault: VaultService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var emailInput = ""
    @State private var displayNameInput = ""
    @State private var otpCodeInput = ""
    @State private var resendSecondsRemaining = 0
    @State private var resendTask: Task<Void, Never>?
    @State private var localValidationError: String?
    @State private var showServerEditor = false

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
                    serverFallbackSection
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
                if vault.isConfigured && vault.authConfig == nil {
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
            if !vault.isConfigured {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Chưa có URL máy chủ PineVault.")
                            .font(.caption.bold())
                            .foregroundStyle(.orange)
                        Text("Bạn cần cấu hình URL máy chủ (Cài đặt → Cấu hình nâng cao) trước khi gửi OTP.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            TextField("Nhập Gmail (ten-ban@gmail.com)", text: $emailInput)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onChange(of: emailInput) { _, _ in
                    localValidationError = nil
                }

            TextField("Tên hiển thị (tùy chọn)", text: $displayNameInput)
                .textContentType(.name)

            Button {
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
            .disabled(vault.isAuthenticating || resendSecondsRemaining > 0)

            TextField("Mã OTP 6 số", text: $otpCodeInput)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .onChange(of: otpCodeInput) { _, newValue in
                    let digitsOnly = String(newValue.filter(\.isNumber).prefix(6))
                    if digitsOnly != newValue {
                        otpCodeInput = digitsOnly
                    }
                    localValidationError = nil
                }

            Button {
                handleVerifyOTP()
            } label: {
                Text("Xác nhận")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(.green)
            .disabled(vault.isAuthenticating)

            Button {
                openGmailInbox()
            } label: {
                Label("Mở hộp thư Gmail", systemImage: "envelope.open.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)

            if let localValidationError {
                Text(localValidationError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            if let errorMessage = vault.errorMessage {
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
        if vault.authConfig?.googleEnabled == true {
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

    private var serverFallbackSection: some View {
        Section {
            DisclosureGroup("Cấu hình URL máy chủ PineVault", isExpanded: $showServerEditor) {
                TextField("https://pinevault-100gb.ten-ban.workers.dev", text: $vault.vaultBaseURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                HStack {
                    Button("Kết nối máy chủ") {
                        localValidationError = nil
                        Task { await vault.connectAndSync() }
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    if vault.isLoading {
                        ProgressView()
                    }
                }
            }
        }
    }

    private func handleSendOTP() {
        localValidationError = nil
        vault.errorMessage = nil

        guard vault.isConfigured else {
            showServerEditor = true
            localValidationError = "Chưa có URL máy chủ PineVault hoặc URL không hợp lệ (phải là https://...). Nhập URL ở mục phía dưới hoặc Cài đặt → Cấu hình nâng cao."
            return
        }
        guard VaultService.isValidGmailAddress(emailInput) else {
            localValidationError = "Vui lòng nhập Gmail hợp lệ (kết thúc bằng @gmail.com)."
            return
        }

        Task {
            if await vault.requestOTP(email: emailInput, displayName: displayNameInput) != nil {
                startResendCooldown(seconds: 60)
            }
        }
    }

    private func handleVerifyOTP() {
        localValidationError = nil
        vault.errorMessage = nil

        guard vault.isConfigured else {
            showServerEditor = true
            localValidationError = "Chưa kết nối tới máy chủ PineVault. Hãy cấu hình URL máy chủ trước."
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
                            TextField("Tiêu đề video (tùy chọn)", text: $customUploadTitle)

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
