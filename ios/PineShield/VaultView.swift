import PhotosUI
import SwiftUI

private enum VaultLibraryFilter: String, CaseIterable, Identifiable {
    case all = "Tất cả"
    case offline = "Đã tải Offline"

    var id: String { rawValue }
}

struct VaultView: View {
    @StateObject private var vault = VaultService()
    @ObservedObject private var playback = VaultPlaybackManager.shared
    @ObservedObject private var offlineStore = OfflineVideoStore.shared

    @State private var emailInput = ""
    @State private var displayNameInput = ""
    @State private var otpCodeInput = ""
    @State private var otpRequested = false

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var customUploadTitle = ""
    @State private var searchQuery = ""
    @State private var libraryFilter: VaultLibraryFilter = .all
    @State private var showVerticalFeed = false
    @State private var copiedVideoID: String?

    private var filteredVideos: [VaultVideoItem] {
        let base: [VaultVideoItem] = switch libraryFilter {
        case .all:
            vault.videos
        case .offline:
            vault.videos.filter { offlineStore.isDownloaded($0) }
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return base }
        return base.filter {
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

                if !offlineStore.offlineVideos.isEmpty {
                    offlineLibrarySection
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
            .fullScreenCover(isPresented: $showVerticalFeed) {
                VerticalVaultFeedView(videos: vault.videos) { video in
                    offlineStore.localURL(for: video.key) ?? vault.streamURL(for: video)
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
                    Text("Gói Free · 10 GB miễn phí · Phát nền như Spotify")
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
            Picker("Hiển thị", selection: $libraryFilter) {
                ForEach(VaultLibraryFilter.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)

            TextField("Tìm kiếm video...", text: $searchQuery)
                .textInputAutocapitalization(.never)

            if filteredVideos.isEmpty {
                Text(
                    vault.videos.isEmpty
                        ? "Chưa có video nào trong kho của bạn."
                        : "Không tìm thấy video phù hợp."
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
            } else {
                ForEach(filteredVideos) { video in
                    libraryRow(for: video)
                }
                .onDelete { indexSet in
                    let itemsToDelete = indexSet.map { filteredVideos[$0] }
                    Task {
                        for item in itemsToDelete {
                            offlineStore.removeOffline(videoKey: item.key)
                            await vault.deleteVideo(item)
                        }
                    }
                }
            }

            if let offlineError = offlineStore.lastError {
                Text(offlineError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private func libraryRow(for video: VaultVideoItem) -> some View {
        let isDownloaded = offlineStore.isDownloaded(video)
        let isDownloading = offlineStore.isDownloading(video)
        let isActive = playback.currentVideo?.id == video.id

        return HStack(spacing: 10) {
            Button {
                let entries = filteredVideos.map {
                    VaultQueueEntry(video: $0, remoteURL: vault.streamURL(for: $0))
                }
                playback.play(
                    video: video,
                    remoteURL: vault.streamURL(for: video),
                    inList: entries,
                    presentSheet: true
                )
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: isActive ? "waveform.circle.fill" : "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(isActive ? .green : .blue)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(video.title)
                            .font(.headline)
                            .foregroundStyle(isActive ? .green : .primary)
                            .lineLimit(2)

                        HStack(spacing: 6) {
                            if isDownloaded {
                                Label("Offline", systemImage: "arrow.down.circle.fill")
                                    .font(.caption2.bold())
                                    .foregroundStyle(.green)
                            }
                            Text("\(VaultService.formatBytes(video.size)) · \(video.contentType)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .buttonStyle(.plain)

            Spacer()

            if isDownloading {
                ProgressView()
                    .controlSize(.small)
            } else if !isDownloaded, let url = vault.streamURL(for: video) {
                Button {
                    Task { await offlineStore.download(video: video, from: url) }
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(.green)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Tải xem Offline")
            }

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
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                playback.playNext(video: video, remoteURL: vault.streamURL(for: video))
            } label: {
                Label("Phát tiếp", systemImage: "text.insert")
            }
            .tint(.indigo)

            Button {
                playback.enqueue(video: video, remoteURL: vault.streamURL(for: video))
            } label: {
                Label("Hàng đợi", systemImage: "text.badge.plus")
            }
            .tint(.blue)
        }
        .contextMenu {
            Button {
                playback.playNext(video: video, remoteURL: vault.streamURL(for: video))
            } label: {
                Label("Phát tiếp theo", systemImage: "text.insert")
            }

            Button {
                playback.enqueue(video: video, remoteURL: vault.streamURL(for: video))
            } label: {
                Label("Thêm vào hàng đợi", systemImage: "text.badge.plus")
            }

            if isDownloaded {
                Button(role: .destructive) {
                    offlineStore.removeOffline(videoKey: video.key)
                } label: {
                    Label("Xóa bản Offline", systemImage: "trash")
                }
            } else if let url = vault.streamURL(for: video) {
                Button {
                    Task { await offlineStore.download(video: video, from: url) }
                } label: {
                    Label("Tải xem Offline", systemImage: "arrow.down.circle")
                }
            }

            if let url = vault.streamURL(for: video) {
                Button {
                    UIPasteboard.general.string = url.absoluteString
                    copiedVideoID = video.id
                } label: {
                    Label("Sao chép link phát", systemImage: "link")
                }
            }
        }
    }

    private var offlineLibrarySection: some View {
        Section("Video đã lưu Offline (\(VaultService.formatBytes(offlineStore.totalOfflineBytes)))") {
            let offlineItems = offlineStore.offlineVideos
            let offlineEntries = offlineItems.map {
                VaultQueueEntry(video: $0, remoteURL: vault.streamURL(for: $0))
            }

            ForEach(offlineItems) { video in
                HStack {
                    Button {
                        playback.play(
                            video: video,
                            remoteURL: vault.streamURL(for: video),
                            inList: offlineEntries,
                            presentSheet: true
                        )
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.down.circle.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(video.title)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text("Phát không cần mạng · \(VaultService.formatBytes(video.size))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        offlineStore.removeOffline(videoKey: video.key)
                    } label: {
                        Label("Xóa Offline", systemImage: "trash")
                    }
                }
            }

            Button("Xóa tất cả bộ nhớ đệm Offline", role: .destructive) {
                offlineStore.clearAllOffline()
            }
            .font(.footnote)
        }
    }

    private var setupGuideSection: some View {
        Section("Hướng dẫn nhanh") {
            Text(
                "1. Deploy thư mục vault-worker/ hoặc Docker VPS để bật kho video 10 GB Free/Gmail.\n" +
                "2. Dán URL máy chủ vào ô phía trên rồi bấm Kết nối.\n" +
                "3. Đăng nhập Gmail để tải video lên, lưu Offline và nghe nền tắt màn hình như Spotify."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }
}
