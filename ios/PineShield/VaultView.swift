import PhotosUI
import SwiftUI

struct AccountSetupSheet: View {
    @ObservedObject var vault: VaultService
    @Environment(\.dismiss) private var dismiss

    @State private var emailInput = ""
    @State private var displayNameInput = ""
    @State private var otpCodeInput = ""
    @State private var otpRequested = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Máy chủ Kho Video (10 GB Free)") {
                    TextField("https://pinevault-100gb.ten-ban.workers.dev", text: $vault.vaultBaseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("Kết nối máy chủ") {
                            Task { await vault.connectAndSync() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!vault.isConfigured || vault.isLoading)

                        if vault.isLoading || vault.isAuthenticating {
                            Spacer()
                            ProgressView()
                        }
                    }

                    if let errorMessage = vault.errorMessage {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }

                if vault.isConfigured {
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
                        Section("Đăng nhập / Đăng ký bằng Gmail") {
                            if vault.authConfig?.googleEnabled ?? false {
                                Button {
                                    Task { await vault.signInWithGoogle() }
                                } label: {
                                    Label("Đăng nhập trực tiếp bằng Gmail", systemImage: "g.circle.fill")
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 6)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(vault.isAuthenticating)
                            }

                            TextField("Nhập Gmail (ten-ban@gmail.com)", text: $emailInput)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()

                            TextField("Tên hiển thị (tùy chọn)", text: $displayNameInput)

                            Button("Gửi mã xác thực 6 số qua Gmail") {
                                Task {
                                    if await vault.requestOTP(email: emailInput, displayName: displayNameInput) != nil {
                                        otpRequested = true
                                    }
                                }
                            }
                            .buttonStyle(.bordered)
                            .disabled(emailInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vault.isAuthenticating)

                            if otpRequested {
                                TextField("Nhập mã 6 số", text: $otpCodeInput)
                                    .keyboardType(.numberPad)

                                Button("Xác thực & Nhận 10 GB Free") {
                                    Task {
                                        let ok = await vault.verifyOTP(
                                            email: emailInput,
                                            code: otpCodeInput,
                                            displayName: displayNameInput
                                        )
                                        if ok {
                                            otpCodeInput = ""
                                            otpRequested = false
                                        }
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(otpCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).count != 6 || vault.isAuthenticating)
                            }

                            if let authMessage = vault.authMessage {
                                Text(authMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Tài khoản Kho Video")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") {
                        dismiss()
                    }
                }
            }
            .onChange(of: vault.isSignedIn) { _, isSignedIn in
                if isSignedIn {
                    dismiss()
                }
            }
        }
        .preferredColorScheme(.dark)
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
                        Button("Kết nối & Đăng nhập Gmail") {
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
                        Button("Kết nối & Đăng nhập Gmail (10 GB Free)") {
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
