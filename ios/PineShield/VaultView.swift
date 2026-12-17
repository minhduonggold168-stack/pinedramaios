import PhotosUI
import SwiftUI

private struct SelectedVaultPlayItem: Identifiable {
    var id: String { video.id }
    let video: VaultVideoItem
    let url: URL
}

struct VaultView: View {
    @StateObject private var vault = VaultService()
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
                    quotaAndUploadSection
                    librarySection
                } else {
                    setupGuideSection
                }
            }
            .navigationTitle("Kho Video 100 GB")
            .toolbar {
                if vault.isConfigured {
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
                    await vault.refreshLibrary()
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
        Section("Kết nối Cloudflare Vault Worker") {
            TextField("https://pinevault-100gb.ten-ban.workers.dev", text: $vault.vaultBaseURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            SecureField("Mã truy cập VAULT_ACCESS_KEY (nếu có)", text: $vault.vaultAccessKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            HStack {
                Button("Kết nối & Tải thư viện") {
                    Task { await vault.refreshLibrary() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!vault.isConfigured || vault.isLoading)

                if vault.isLoading {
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

    private var quotaAndUploadSection: some View {
        Section("Dung lượng 100 GB & Tải video lên") {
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
        Section("Thư viện Video") {
            TextField("Tìm kiếm video...", text: $searchQuery)
                .textInputAutocapitalization(.never)

            if filteredVideos.isEmpty {
                Text(vault.videos.isEmpty ? "Chưa có video nào trong kho." : "Không tìm thấy video phù hợp.")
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
                "1. Deploy thư mục vault-worker/ lên Cloudflare Workers + R2 (10 GB đầu miễn phí, 100 GB chỉ ~$1.35/tháng, $0 phí băng thông xem lại).\n" +
                "2. Dán URL Worker vào ô phía trên rồi bấm Kết nối.\n" +
                "3. Video trong kho phát trực tiếp bằng AVPlayer phần cứng của Apple nên rất mát máy, hỗ trợ PiP và không có quảng cáo."
            )
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }
}
