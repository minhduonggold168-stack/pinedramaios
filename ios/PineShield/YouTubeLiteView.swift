import SwiftUI

private enum YouTubeTabSection: String, CaseIterable, Identifiable {
    case search = "Tìm kiếm"
    case favorites = "Yêu thích"
    case history = "Lịch sử"

    var id: String { rawValue }
}

struct YouTubeLiteView: View {
    @StateObject private var service = YouTubeService()
    @State private var queryText = ""
    @State private var selectedTab: YouTubeTabSection = .search
    @State private var activeVideo: YouTubeVideoItem?
    @State private var showSettingsSheet = false

    private var displayedItems: [YouTubeVideoItem] {
        switch selectedTab {
        case .search:
            return service.searchResults
        case .favorites:
            return service.favorites
        case .history:
            return service.history
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let current = activeVideo {
                    playerHeader(for: current)
                }

                List {
                    searchBoxSection
                    resultsListSection
                }
            }
            .navigationTitle("YouTube Lite")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "key.fill")
                    }
                    .accessibilityLabel("Cài đặt YouTube API Key")
                }
            }
            .sheet(isPresented: $showSettingsSheet) {
                YouTubeAPISettingsSheet(service: service)
            }
        }
    }

    private func playerHeader(for item: YouTubeVideoItem) -> some View {
        VStack(spacing: 0) {
            YouTubeEmbedWebView(videoID: item.id)
                .aspectRatio(16.0 / 9.0, contentMode: .fit)
                .background(Color.black)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.subheadline.bold())
                        .lineLimit(2)
                    Text("\(item.channelTitle) · Embed tối giản giảm nóng máy")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    service.toggleFavorite(item)
                } label: {
                    Image(systemName: service.isFavorite(item) ? "heart.fill" : "heart")
                        .foregroundStyle(service.isFavorite(item) ? .red : .secondary)
                }
                .buttonStyle(.bordered)

                Button {
                    activeVideo = nil
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Đóng trình phát để giải phóng RAM")
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(Color(.secondarySystemBackground))
        }
    }

    private var searchBoxSection: some View {
        Section {
            HStack {
                TextField("Tìm hoặc dán link youtube.com / youtu.be", text: $queryText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit {
                        triggerSearchOrOpen()
                    }
                Button("Mở") {
                    triggerSearchOrOpen()
                }
                .buttonStyle(.borderedProminent)
                .disabled(service.isSearching)
            }

            if service.isSearching {
                HStack {
                    ProgressView()
                    Text("Đang tìm video...")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let errorMessage = service.errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var resultsListSection: some View {
        Section {
            Picker("Danh sách", selection: $selectedTab) {
                ForEach(YouTubeTabSection.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)

            if displayedItems.isEmpty {
                Text(emptyMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(displayedItems) { item in
                    HStack(spacing: 12) {
                        AsyncImage(url: URL(string: item.thumbnailURL)) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .scaledToFill()
                            default:
                                Color.gray.opacity(0.25)
                            }
                        }
                        .frame(width: 96, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 8))

                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.subheadline.weight(.medium))
                                .lineLimit(2)
                            Text(item.channelTitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        activeVideo = item
                        service.recordPlay(item)
                    }
                }
            }

            if selectedTab == .history && !service.history.isEmpty {
                Button("Xóa lịch sử xem", role: .destructive) {
                    service.clearHistory()
                }
            }
        }
    }

    private var emptyMessage: String {
        switch selectedTab {
        case .search:
            return "Dán bất kỳ link YouTube nào (youtube.com / youtu.be / Shorts) để phát ngay không cần API Key, hoặc nhập API Key ở góc trên để tìm kiếm."
        case .favorites:
            return "Chưa có video yêu thích nào."
        case .history:
            return "Chưa có lịch sử xem."
        }
    }

    private func triggerSearchOrOpen() {
        if let direct = service.resolveDirectLink(queryText) {
            activeVideo = direct
            service.recordPlay(direct)
            return
        }
        selectedTab = .search
        Task {
            await service.search(query: queryText)
        }
    }
}

private struct YouTubeAPISettingsSheet: View {
    @ObservedObject var service: YouTubeService
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("YouTube Data API v3 Key (Miễn phí)") {
                    SecureField("AIzaSy...", text: $service.apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text(
                        "Không bắt buộc nếu bạn chỉ dán link YouTube trực tiếp. " +
                        "Nếu muốn tìm kiếm bằng từ khóa ngay trong app mà không mở web youtube.com nặng nề, hãy tạo API Key miễn phí (10.000 đơn vị/ngày) trên Google Cloud Console."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }

                Section("Tối ưu pin & phạm vi chính thống") {
                    Text(
                        "• Giao diện tìm kiếm, yêu thích và lịch sử viết 100% bằng SwiftUI native để giảm tải CPU/RAM so với trang web YouTube đầy đủ.\n" +
                        "• Trình phát dùng khung nhúng chính thống youtube-nocookie.com kết hợp WKContentRuleListStore chặn tracker phụ và giải phóng ngay WebView khi đóng.\n" +
                        "• Không giả mạo ứng dụng để vượt quyền lợi YouTube Premium."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Cài đặt YouTube Lite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") {
                        dismiss()
                    }
                }
            }
        }
    }
}
