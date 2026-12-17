import Foundation

struct YouTubeVideoItem: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let channelTitle: String
    let thumbnailURL: String
    let publishedAt: String
}

struct YouTubePlaylist: Codable, Identifiable, Equatable, Sendable {
    let id: String
    var name: String
    var items: [YouTubeVideoItem]
    let createdAt: Date
}

private struct YouTubeSearchAPIResponse: Codable {
    struct Item: Codable {
        struct VideoID: Codable {
            let videoId: String?
        }
        struct Snippet: Codable {
            struct Thumbnails: Codable {
                struct Thumb: Codable {
                    let url: String
                }
                let medium: Thumb?
                let high: Thumb?
                let `default`: Thumb?
            }
            let title: String
            let channelTitle: String
            let publishedAt: String
            let thumbnails: Thumbnails
        }
        let id: VideoID
        let snippet: Snippet
    }
    let items: [Item]
}

@MainActor
final class YouTubeService: ObservableObject {
    private enum Keys {
        static let apiKey = "pineshield.youtube.apiKey"
        static let favorites = "pineshield.youtube.favorites"
        static let history = "pineshield.youtube.history"
        static let playlists = "pineshield.youtube.playlists"
        static let watchQueue = "pineshield.youtube.watchQueue"
    }

    @Published var apiKey: String {
        didSet {
            UserDefaults.standard.set(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.apiKey)
        }
    }
    @Published var searchResults: [YouTubeVideoItem] = []
    @Published var favorites: [YouTubeVideoItem] = []
    @Published var history: [YouTubeVideoItem] = []
    @Published var playlists: [YouTubePlaylist] = []
    @Published var watchQueue: [YouTubeVideoItem] = []
    @Published var isSearching = false
    @Published var errorMessage: String?

    private var cache: [String: [YouTubeVideoItem]] = [:]

    init() {
        self.apiKey = UserDefaults.standard.string(forKey: Keys.apiKey) ?? ""
        self.favorites = Self.loadStoredValue([YouTubeVideoItem].self, forKey: Keys.favorites) ?? []
        self.history = Self.loadStoredValue([YouTubeVideoItem].self, forKey: Keys.history) ?? []
        self.playlists = Self.loadStoredValue([YouTubePlaylist].self, forKey: Keys.playlists) ?? []
        self.watchQueue = Self.loadStoredValue([YouTubeVideoItem].self, forKey: Keys.watchQueue) ?? []
    }

    static func isValidVideoID(_ id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 11 else { return false }
        return trimmed.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil
    }

    static func extractVideoID(from rawInput: String) -> String? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if isValidVideoID(trimmed) {
            return trimmed
        }

        let normalizedURL = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
        guard let components = URLComponents(string: normalizedURL),
              let host = components.host?.lowercased() else {
            return nil
        }

        if host == "youtu.be" || host == "www.youtu.be" {
            let parts = components.path.split(separator: "/")
            if let first = parts.first, isValidVideoID(String(first)) {
                return String(first)
            }
            return nil
        }

        let allowedHosts: Set<String> = [
            "youtube.com",
            "www.youtube.com",
            "m.youtube.com",
            "music.youtube.com",
            "youtube-nocookie.com",
            "www.youtube-nocookie.com"
        ]
        guard allowedHosts.contains(host) else { return nil }

        if let vParam = components.queryItems?.first(where: { $0.name == "v" })?.value,
           isValidVideoID(vParam) {
            return vParam
        }

        let pathParts = components.path.split(separator: "/").map(String.init)
        if pathParts.count >= 2, ["shorts", "embed", "live", "v"].contains(pathParts[0]),
           isValidVideoID(pathParts[1]) {
            return pathParts[1]
        }

        return nil
    }

    func resolveDirectLink(_ rawInput: String) -> YouTubeVideoItem? {
        guard let videoID = Self.extractVideoID(from: rawInput) else { return nil }
        return YouTubeVideoItem(
            id: videoID,
            title: "Video YouTube (\(videoID))",
            channelTitle: "Mở trực tiếp từ đường dẫn",
            thumbnailURL: "https://i.ytimg.com/vi/\(videoID)/hqdefault.jpg",
            publishedAt: ""
        )
    }

    func search(query: String) async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if let directItem = resolveDirectLink(trimmed) {
            self.searchResults = [directItem]
            self.errorMessage = nil
            return
        }

        let cacheKey = trimmed.lowercased()
        if let cached = cache[cacheKey] {
            self.searchResults = cached
            self.errorMessage = nil
            return
        }

        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            self.errorMessage =
                "Chưa nhập YouTube Data API v3 Key. Bạn vẫn có thể dán trực tiếp link youtube.com / youtu.be vào ô trên để xem ngay, hoặc thêm API Key miễn phí ở biểu tượng Chìa khóa."
            return
        }

        isSearching = true
        defer { isSearching = false }

        var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/search")
        components?.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "videoEmbeddable", value: "true"),
            URLQueryItem(name: "maxResults", value: "15"),
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "key", value: cleanKey)
        ]

        guard let url = components?.url else {
            self.errorMessage = "Không tạo được truy vấn tìm kiếm."
            return
        }

        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                self.errorMessage = "YouTube API trả về lỗi HTTP \(http.statusCode). Kiểm tra lại API Key hoặc hạn mức ngày."
                return
            }

            let decoded = try JSONDecoder().decode(YouTubeSearchAPIResponse.self, from: data)
            let mapped: [YouTubeVideoItem] = decoded.items.compactMap { item in
                guard let videoId = item.id.videoId, Self.isValidVideoID(videoId) else {
                    return nil
                }
                let thumb = item.snippet.thumbnails.high?.url
                    ?? item.snippet.thumbnails.medium?.url
                    ?? item.snippet.thumbnails.default?.url
                    ?? "https://i.ytimg.com/vi/\(videoId)/hqdefault.jpg"
                return YouTubeVideoItem(
                    id: videoId,
                    title: Self.decodeHTMLEntities(item.snippet.title),
                    channelTitle: Self.decodeHTMLEntities(item.snippet.channelTitle),
                    thumbnailURL: thumb,
                    publishedAt: item.snippet.publishedAt
                )
            }
            cache[cacheKey] = mapped
            self.searchResults = mapped
            self.errorMessage = mapped.isEmpty ? "Không tìm thấy video nhúng phù hợp." : nil
        } catch {
            self.errorMessage = "Lỗi mạng: \(error.localizedDescription)"
        }
    }

    func recordPlay(_ item: YouTubeVideoItem) {
        var updated = history.filter { $0.id != item.id }
        updated.insert(item, at: 0)
        if updated.count > 30 {
            updated = Array(updated.prefix(30))
        }
        history = updated
        Self.saveStoredValue(updated, forKey: Keys.history)
    }

    func isFavorite(_ item: YouTubeVideoItem) -> Bool {
        favorites.contains { $0.id == item.id }
    }

    func toggleFavorite(_ item: YouTubeVideoItem) {
        var updated = favorites
        if let idx = updated.firstIndex(where: { $0.id == item.id }) {
            updated.remove(at: idx)
        } else {
            updated.insert(item, at: 0)
        }
        favorites = updated
        Self.saveStoredValue(updated, forKey: Keys.favorites)
    }

    func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: Keys.history)
    }

    @discardableResult
    func createPlaylist(name: String) -> YouTubePlaylist? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let created = YouTubePlaylist(
            id: UUID().uuidString,
            name: trimmed,
            items: [],
            createdAt: Date()
        )
        playlists.insert(created, at: 0)
        Self.saveStoredValue(playlists, forKey: Keys.playlists)
        return created
    }

    func deletePlaylist(id: String) {
        playlists.removeAll { $0.id == id }
        Self.saveStoredValue(playlists, forKey: Keys.playlists)
    }

    func add(_ video: YouTubeVideoItem, toPlaylist playlistID: String) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        if !playlists[idx].items.contains(where: { $0.id == video.id }) {
            playlists[idx].items.append(video)
            Self.saveStoredValue(playlists, forKey: Keys.playlists)
        }
    }

    func remove(videoID: String, fromPlaylist playlistID: String) {
        guard let idx = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[idx].items.removeAll { $0.id == videoID }
        Self.saveStoredValue(playlists, forKey: Keys.playlists)
    }

    func enqueue(_ video: YouTubeVideoItem) {
        guard !watchQueue.contains(where: { $0.id == video.id }) else { return }
        watchQueue.append(video)
        Self.saveStoredValue(watchQueue, forKey: Keys.watchQueue)
    }

    func playNextInQueue(_ video: YouTubeVideoItem) {
        watchQueue.removeAll { $0.id == video.id }
        watchQueue.insert(video, at: 0)
        Self.saveStoredValue(watchQueue, forKey: Keys.watchQueue)
    }

    func popNextFromQueue() -> YouTubeVideoItem? {
        guard !watchQueue.isEmpty else { return nil }
        let next = watchQueue.removeFirst()
        Self.saveStoredValue(watchQueue, forKey: Keys.watchQueue)
        return next
    }

    func removeFromQueue(at offsets: IndexSet) {
        for idx in offsets.sorted(by: >) {
            if watchQueue.indices.contains(idx) {
                watchQueue.remove(at: idx)
            }
        }
        Self.saveStoredValue(watchQueue, forKey: Keys.watchQueue)
    }

    func clearQueue() {
        watchQueue = []
        UserDefaults.standard.removeObject(forKey: Keys.watchQueue)
    }

    func loadPlaylistIntoQueue(_ playlist: YouTubePlaylist) -> YouTubeVideoItem? {
        guard let first = playlist.items.first else { return nil }
        watchQueue = Array(playlist.items.dropFirst())
        Self.saveStoredValue(watchQueue, forKey: Keys.watchQueue)
        return first
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    private static func loadStoredValue<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard let data = UserDefaults.standard.data(forKey: key) else {
            return nil
        }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func saveStoredValue<T: Encodable>(_ value: T, forKey key: String) {
        if let encoded = try? JSONEncoder().encode(value) {
            UserDefaults.standard.set(encoded, forKey: key)
        }
    }
}
