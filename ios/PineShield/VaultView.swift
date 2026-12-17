import PhotosUI
import SwiftUI

private struct SelectedVaultPlayItem: Identifiable {
    var id: String { video.id }
    let video: VaultVideoItem
    let url: URL
}

struct VaultView: View {
    @StateObject private var vault = VaultService()
    @State private var emailInput = ""
    @State private var displayNameInput = ""
    @State private var otpCodeInput = ""
    @State private var otpRequested = false

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var customUploadTitle = ""
    @State private var searchQuery = ""
    @State private var activePlayback: SelectedVaultPlayItem?
    @State private var showVerticalFeed = false
    @State private var copiedVideoID: String?

    private var filteredVideos: [VaultVideoItem] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return vault.videos }
        return vault.videos.filter {
            $0.title.lowercased().contains(q) || $0.filename.lowercased().contains(q)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                connectionSection
                if vault.isConfigured {
                    if let user = vault.currentUser {
                        accountSection(for: user)
                        quotaAndUploadSection
                        librarySection
                    } else {
                        authSection
                    }
                } else {
                    setupGuideSection
                }
            }
            .navigationTitle("Kho Video Free 10 GB")
            .toolbar {
                if vault.isConfigured && vault.isSignedIn {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            Task { await vault.refreshLibrary() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .accessibilityLabel("Làm mới thư viện")
                    }
                }
            }
            .task {
                if vault.isConfigured {
                    await vault.connectAndSync()
                }
            }
            .sheet(item: $activePlayback) { item in
                VaultPlayerSheet(video: item.video, streamURL: item.url)
            }
            .fullScreenCover(isPresented: $showVerticalFeed) {
                VerticalVaultFeedView(videos: vault.videos) { video in
                    vault.streamURL(for: video)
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
    }

    private var connectionSection: some View {
        Section("Máy chủ PineVault") {
            TextField("https://pinevault-100gb.ten-ban.workers.dev", text: $vault.vaultBaseURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            HStack {
                Button("Kết nối") {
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
    }

    private var authSection: some View {
        Section("Đăng nhập / Đăng ký Gmail (Tặng 10 GB Free)") {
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
            } else {
                Text("Đăng nhập Google 1 chạm sẽ xuất hiện ngay khi máy chủ cấu hình Google OAuth Client ID.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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

                Button("Xác thực & Đăng nhập") {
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

    private func accountSection(for user: VaultUser) -> some View {
        Section("Tài khoản của bạn") {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(user.email)
                        .font(.headline)
                    Text("Gói Free · 10 GB miễn phí")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
                Spacer()
                Button("Đăng xuất", role: .destructive) {
                    Task { await vault.logout() }
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var quotaAndUploadSection: some View {
        Section("Dung lượng gói Free (10 GB) & Tải video lên") {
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
                    if let reserved = quota.reservedBytes, reserved > 0 {
                        Text("Đang giữ chỗ upload: \(VaultService.formatBytes(reserved))")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
            }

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

            if !vault.videos.isEmpty {
                Button {
                    showVerticalFeed = true
                } label: {
                    Label("Xem dạng lướt dọc (0% QC · AVPlayer)", systemImage: "rectangle.portrait.on.rectangle.portrait.angled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var librarySection: some View {
        Section("Thư viện Video riêng tư") {
            TextField("Tìm kiếm video...", text: $searchQuery)
                .textInputAutocapitalization(.never)

            if filteredVideos.isEmpty {
                Text(vault.videos.isEmpty ? "Chưa có video nào trong kho của bạn." : "Không tìm thấy video phù hợp.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(filteredVideos) { video in
                    HStack {
                        Button {
                            if let url = vault.streamURL(for: video) {
                                activePlayback = SelectedVaultPlayItem(video: video, url: url)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(video.title)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                Text("\(VaultService.formatBytes(video.size)) · \(video.contentType)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button {
                            if let url = vault.streamURL(for: video) {
                                UIPasteboard.general.string = url.absoluteString
                                copiedVideoID = video.id
                            }
                        } label: {
                            Image(systemName: copiedVideoID == video.id ? "checkmark.circle.fill" : "link")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Sao chép link phát video")
                    }
                }
                .onDelete { indexSet in
                    let itemsToDelete = indexSet.map { filteredVideos[$0] }
                    Task {
                        for item in itemsToDelete {
                            await vault.deleteVideo(item)
                        }
                    }
                }
            }
        }
    }

    private var setupGuideSection: some View {
        Section("Hướng dẫn nhanh") {
            Text(
                "1. Deploy thư mục vault-worker/ lên Cloudflare Workers + D1 + R2.\n" +
                "2. Dán URL Worker vào ô phía trên rồi bấm Kết nối.\n" +
                "3. Đăng nhập bằng Gmail (Google 1 chạm hoặc mã OTP 6 số) để nhận ngay 10 GB miễn phí."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }
}
