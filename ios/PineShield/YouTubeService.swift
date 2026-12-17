import Foundation

struct YouTubeVideoItem: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let channelTitle: String
    let thumbnailURL: String
    let publishedAt: String
    var channelId: String? = nil
    var viewCountText: String? = nil
    var durationText: String? = nil
    var category: String? = nil
    var descriptionText: String? = nil
    var channelAvatarURL: String? = nil
}

enum YouTubeFeedCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case all = "Tất cả"
    case subscriptions = "Kênh đăng ký"
    case music = "Âm nhạc"
    case gaming = "Trò chơi"
    case entertainment = "Giải trí"
    case tech = "Công nghệ"
    case news = "Tin tức"
    case knowledge = "Kiến thức"
    case vault = "Kho của tôi"

    var id: String { rawValue }
}

struct YouTubeSubscribedChannel: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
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
            let description: String?
            let channelTitle: String
            let channelId: String?
            let publishedAt: String
            let thumbnails: Thumbnails
        }
        let id: VideoID
        let snippet: Snippet
    }
    let items: [Item]
}

private struct YouTubeChannelsAPIResponse: Codable {
    struct Item: Codable {
        struct Snippet: Codable {
            struct Thumbnails: Codable {
                struct Thumb: Codable {
                    let url: String
                }
                let `default`: Thumb?
                let medium: Thumb?
            }
            let thumbnails: Thumbnails
        }
        let id: String
        let snippet: Snippet
    }
    let items: [Item]
}

private struct YouTubePopularVideosAPIResponse: Codable {
    struct Item: Codable {
        struct Snippet: Codable {
            struct Thumbnails: Codable {
                struct Thumb: Codable {
                    let url: String
                }
                let maxres: Thumb?
                let standard: Thumb?
                let high: Thumb?
                let medium: Thumb?
                let `default`: Thumb?
            }
            let title: String
            let description: String?
            let channelTitle: String
            let channelId: String?
            let publishedAt: String
            let categoryId: String?
            let thumbnails: Thumbnails
        }
        struct ContentDetails: Codable {
            let duration: String?
        }
        struct Statistics: Codable {
            let viewCount: String?
        }
        let id: String
        let snippet: Snippet
        let contentDetails: ContentDetails?
        let statistics: Statistics?
    }
    let items: [Item]
}

private final class YouTubeAtomFeedParser: NSObject, XMLParserDelegate {
    private let categoryName: String
    private let fallbackChannelName: String
    private(set) var items: [YouTubeVideoItem] = []

    private var feedTitle = ""
    private var inEntry = false
    private var inAuthor = false
    private var currentElement = ""
    private var buffer = ""

    private var entryVideoID = ""
    private var entryChannelID = ""
    private var entryTitle = ""
    private var entryAuthor = ""
    private var entryPublished = ""
    private var entryThumbURL = ""
    private var entryViewsRaw = ""
    private var entryDescription = ""

    init(categoryName: String, fallbackChannelName: String) {
        self.categoryName = categoryName
        self.fallbackChannelName = fallbackChannelName
    }

    static func parse(
        data: Data,
        categoryName: String,
        fallbackChannelName: String
    ) -> [YouTubeVideoItem] {
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = false
        let delegate = YouTubeAtomFeedParser(
            categoryName: categoryName,
            fallbackChannelName: fallbackChannelName
        )
        parser.delegate = delegate
        guard parser.parse() else { return [] }
        return delegate.items
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        currentElement = elementName
        buffer = ""

        if elementName == "entry" {
            inEntry = true
            entryVideoID = ""
            entryChannelID = ""
            entryTitle = ""
            entryAuthor = ""
            entryPublished = ""
            entryThumbURL = ""
            entryViewsRaw = ""
            entryDescription = ""
        } else if inEntry && elementName == "author" {
            inAuthor = true
        } else if inEntry && elementName == "media:thumbnail" {
            if let url = attributeDict["url"], !url.isEmpty, entryThumbURL.isEmpty {
                entryThumbURL = url
            }
        } else if inEntry && elementName == "media:statistics" {
            if let views = attributeDict["views"], !views.isEmpty {
                entryViewsRaw = views
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)

        if !inEntry {
            if elementName == "title" && feedTitle.isEmpty {
                feedTitle = text
            }
            buffer = ""
            return
        }

        switch elementName {
        case "yt:videoId":
            entryVideoID = text
        case "yt:channelId":
            entryChannelID = text
        case "title":
            if entryTitle.isEmpty {
                entryTitle = text
            }
        case "name":
            if inAuthor {
                entryAuthor = text
            }
        case "author":
            inAuthor = false
        case "published":
            entryPublished = text
        case "media:description":
            entryDescription = text
        case "entry":
            inEntry = false
            let vid = entryVideoID.trimmingCharacters(in: .whitespacesAndNewlines)
            if YouTubeService.isValidVideoID(vid), !entryTitle.isEmpty {
                let channel = !entryAuthor.isEmpty
                    ? entryAuthor
                    : (!feedTitle.isEmpty ? feedTitle : fallbackChannelName)
                let thumb = !entryThumbURL.isEmpty
                    ? entryThumbURL
                    : "https://i.ytimg.com/vi/\(vid)/hqdefault.jpg"
                let viewsText = Int64(entryViewsRaw).flatMap {
                    $0 > 0 ? YouTubeService.formatViewCount($0) : nil
                }
                let cleanDesc = entryDescription.isEmpty
                    ? nil
                    : YouTubeService.decodeHTMLEntities(entryDescription)
                items.append(
                    YouTubeVideoItem(
                        id: vid,
                        title: YouTubeService.decodeHTMLEntities(entryTitle),
                        channelTitle: YouTubeService.decodeHTMLEntities(channel),
                        thumbnailURL: thumb,
                        publishedAt: entryPublished,
                        channelId: entryChannelID.isEmpty ? nil : entryChannelID,
                        viewCountText: viewsText,
                        durationText: nil,
                        category: categoryName,
                        descriptionText: cleanDesc
                    )
                )
            }
        default:
            break
        }

        buffer = ""
    }
}

@MainActor
final class YouTubeService: ObservableObject {
    private enum Keys {
        static let apiKey = "pineshield.youtube.apiKey"
        static let favorites = "pineshield.youtube.favorites"
        static let history = "pineshield.youtube.history"
        static let playlists = "pineshield.youtube.playlists"
        static let watchQueue = "pineshield.youtube.watchQueue"
        static let feedCache = "pineshield.youtube.feedCache.v1"
        static let feedUpdatedAt = "pineshield.youtube.feedUpdatedAt.v1"
        static let subscriptions = "pineshield.youtube.subscriptions.v1"
        static let affinity = "pineshield.youtube.affinity.v1"
        static let channelAvatars = "pineshield.youtube.channelAvatars.v1"
    }

    private struct CuratedChannel: Sendable {
        let category: YouTubeFeedCategory
        let id: String
        let name: String
    }

    private static let curatedChannels: [CuratedChannel] = [
        CuratedChannel(category: .news, id: "UCabsTV34JwALXKGMqHpvUiA", name: "VTV24"),
        CuratedChannel(category: .gaming, id: "UCA_23dkEYToAc37hjSsCnXA", name: "MixiGaming"),
        CuratedChannel(category: .entertainment, id: "UCd0neB_LB1xpwIYDetX2qTg", name: "Cris Devil Gamer"),
        CuratedChannel(category: .entertainment, id: "UCX6OQ3DkcsbYNE6H8uQQuVA", name: "MrBeast"),
        CuratedChannel(category: .music, id: "UC_aEa8K-EOJ3D6gOs7HcyNg", name: "NoCopyrightSounds"),
        CuratedChannel(category: .music, id: "UCSJ4gkVC6NrvII8umztf0Ow", name: "Lofi Girl"),
        CuratedChannel(category: .tech, id: "UCBJycsmduvYEL83R_U4JriQ", name: "Marques Brownlee"),
        CuratedChannel(category: .knowledge, id: "UCsooa4yRKGN_zEE8iknghZA", name: "TED-Ed"),
        CuratedChannel(category: .gaming, id: "UCKy1dAqELo0zrOtPkf0eTMw", name: "IGN"),
    ]

    @Published var apiKey: String {
        didSet {
            UserDefaults.standard.set(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Keys.apiKey)
        }
    }
    @Published var homeFeed: [YouTubeVideoItem] = []
    @Published var searchResults: [YouTubeVideoItem] = []
    @Published var favorites: [YouTubeVideoItem] = []
    @Published var history: [YouTubeVideoItem] = []
    @Published var playlists: [YouTubePlaylist] = []
    @Published var watchQueue: [YouTubeVideoItem] = []
    @Published var subscribedChannels: [YouTubeSubscribedChannel] = []
    @Published var categoryAffinity: [String: Int] = [:]
    @Published var channelAvatars: [String: String] = [:]
    @Published var isLoadingFeed = false
    @Published var isSearching = false
    @Published var errorMessage: String?

    private var cache: [String: [YouTubeVideoItem]] = [:]

    init() {
        self.apiKey = UserDefaults.standard.string(forKey: Keys.apiKey) ?? ""
        self.homeFeed = Self.loadStoredValue([YouTubeVideoItem].self, forKey: Keys.feedCache) ?? []
        self.favorites = Self.loadStoredValue([YouTubeVideoItem].self, forKey: Keys.favorites) ?? []
        self.history = Self.loadStoredValue([YouTubeVideoItem].self, forKey: Keys.history) ?? []
        self.playlists = Self.loadStoredValue([YouTubePlaylist].self, forKey: Keys.playlists) ?? []
        self.watchQueue = Self.loadStoredValue([YouTubeVideoItem].self, forKey: Keys.watchQueue) ?? []
        self.subscribedChannels = Self.loadStoredValue([YouTubeSubscribedChannel].self, forKey: Keys.subscriptions) ?? []
        self.categoryAffinity = Self.loadStoredValue([String: Int].self, forKey: Keys.affinity) ?? [:]
        self.channelAvatars = Self.loadStoredValue([String: String].self, forKey: Keys.channelAvatars) ?? [:]
    }

    nonisolated static func isValidVideoID(_ id: String) -> Bool {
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

    func loadHomeFeed(forceRefresh: Bool = false) async {
        guard !isLoadingFeed else { return }
        if !forceRefresh, !homeFeed.isEmpty {
            let lastUpdate = UserDefaults.standard.double(forKey: Keys.feedUpdatedAt)
            if lastUpdate > 0 && Date().timeIntervalSince1970 - lastUpdate < 900 {
                return
            }
        }

        isLoadingFeed = true
        defer { isLoadingFeed = false }

        var buckets: [[YouTubeVideoItem]] = []

        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanKey.isEmpty {
            let popular = await Self.fetchPopularVideos(apiKey: cleanKey)
            if !popular.isEmpty {
                buckets.append(popular)
            }
        }

        var rssTargets: [CuratedChannel] = subscribedChannels.map {
            CuratedChannel(category: .subscriptions, id: $0.id, name: $0.name)
        }
        rssTargets.append(contentsOf: Self.curatedChannels)

        var seenChannels: Set<String> = []
        let uniqueTargets = rssTargets.filter { seenChannels.insert($0.id).inserted }

        // Polite batches of 3 to stay friendly with YouTube Atom RSS endpoints.
        for start in stride(from: 0, to: uniqueTargets.count, by: 3) {
            let slice = Array(uniqueTargets[start..<min(start + 3, uniqueTargets.count)])
            let batchItems = await withTaskGroup(of: [YouTubeVideoItem].self) { group in
                for target in slice {
                    group.addTask {
                        await Self.fetchAtomChannelFeed(
                            channelId: target.id,
                            categoryName: target.category.rawValue,
                            fallbackChannelName: target.name
                        )
                    }
                }
                var collected: [[YouTubeVideoItem]] = []
                for await res in group where !res.isEmpty {
                    collected.append(res)
                }
                return collected
            }
            buckets.append(contentsOf: batchItems)
        }

        let merged = mergeAndRankFeed(buckets: buckets)
        if !merged.isEmpty {
            homeFeed = merged
            Self.saveStoredValue(merged, forKey: Keys.feedCache)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Keys.feedUpdatedAt)
            await fetchChannelAvatars(for: merged.compactMap(\.channelId))
        }
    }

    func avatarURL(for channelId: String?) -> String? {
        guard let channelId, !channelId.isEmpty else { return nil }
        return channelAvatars[channelId]
    }

    func fetchChannelAvatars(for channelIds: [String]) async {
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else { return }

        var missing: [String] = []
        var seen: Set<String> = []
        for cid in channelIds where !cid.isEmpty && seen.insert(cid).inserted {
            if channelAvatars[cid] == nil {
                missing.append(cid)
            }
        }
        guard !missing.isEmpty else { return }

        let batch = Array(missing.prefix(25))
        let fetched = await Self.fetchChannelAvatarURLs(channelIds: batch, apiKey: cleanKey)
        guard !fetched.isEmpty else { return }

        for (cid, urlString) in fetched {
            channelAvatars[cid] = urlString
        }
        Self.saveStoredValue(channelAvatars, forKey: Keys.channelAvatars)
    }

    func videos(for category: YouTubeFeedCategory) -> [YouTubeVideoItem] {
        switch category {
        case .all:
            return homeFeed
        case .subscriptions:
            let subIDs = Set(subscribedChannels.map(\.id))
            guard !subIDs.isEmpty else { return [] }
            return homeFeed.filter { item in
                guard let cid = item.channelId else { return false }
                return subIDs.contains(cid)
            }
        case .vault:
            return []
        default:
            return homeFeed.filter { $0.category == category.rawValue }
        }
    }

    func recommendedNext(excluding videoID: String) -> [YouTubeVideoItem] {
        let currentItem = (homeFeed + history + favorites + searchResults).first { $0.id == videoID }
        let targetCat = currentItem?.category
        let targetChannel = currentItem?.channelId

        var pool = homeFeed.filter { $0.id != videoID }
        if pool.isEmpty {
            pool = (history + favorites).filter { $0.id != videoID }
        }

        return pool.sorted { lhs, rhs in
            let lhsScore = recommendationScore(lhs, targetCat: targetCat, targetChannel: targetChannel)
            let rhsScore = recommendationScore(rhs, targetCat: targetCat, targetChannel: targetChannel)
            if lhsScore != rhsScore {
                return lhsScore > rhsScore
            }
            return lhs.publishedAt > rhs.publishedAt
        }
    }

    func isSubscribed(channelId: String?) -> Bool {
        guard let channelId, !channelId.isEmpty else { return false }
        return subscribedChannels.contains { $0.id == channelId }
    }

    func toggleSubscription(channelId: String, name: String) {
        let cleanID = channelId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return }
        if let idx = subscribedChannels.firstIndex(where: { $0.id == cleanID }) {
            subscribedChannels.remove(at: idx)
        } else {
            subscribedChannels.insert(YouTubeSubscribedChannel(id: cleanID, name: name), at: 0)
        }
        Self.saveStoredValue(subscribedChannels, forKey: Keys.subscriptions)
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

        let localPool = deduplicateVideos(homeFeed + history + favorites)
        let localMatches = localPool.filter {
            $0.title.localizedCaseInsensitiveContains(trimmed) ||
            $0.channelTitle.localizedCaseInsensitiveContains(trimmed)
        }

        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanKey.isEmpty else {
            self.searchResults = localMatches
            self.errorMessage = localMatches.isEmpty
                ? "Không có video khớp sẵn trong bảng tin. Thêm YouTube API Key trong Cài đặt để tìm toàn YouTube, hoặc dán link youtube.com."
                : nil
            return
        }

        isSearching = true
        defer { isSearching = false }

        var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/search")
        components?.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "type", value: "video"),
            URLQueryItem(name: "videoEmbeddable", value: "true"),
            URLQueryItem(name: "maxResults", value: "20"),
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
                self.searchResults = localMatches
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
                let cleanDesc = item.snippet.description.flatMap {
                    $0.isEmpty ? nil : Self.decodeHTMLEntities($0)
                }
                return YouTubeVideoItem(
                    id: videoId,
                    title: Self.decodeHTMLEntities(item.snippet.title),
                    channelTitle: Self.decodeHTMLEntities(item.snippet.channelTitle),
                    thumbnailURL: thumb,
                    publishedAt: item.snippet.publishedAt,
                    channelId: item.snippet.channelId,
                    descriptionText: cleanDesc
                )
            }
            let combined = deduplicateVideos(mapped + localMatches)
            cache[cacheKey] = combined
            self.searchResults = combined
            self.errorMessage = combined.isEmpty ? "Không tìm thấy video phù hợp." : nil
            await fetchChannelAvatars(for: combined.compactMap(\.channelId))
        } catch {
            self.searchResults = localMatches
            if localMatches.isEmpty {
                self.errorMessage = "Lỗi mạng: \(error.localizedDescription)"
            }
        }
    }

    func recordPlay(_ item: YouTubeVideoItem) {
        var updated = history.filter { $0.id != item.id }
        updated.insert(item, at: 0)
        if updated.count > 40 {
            updated = Array(updated.prefix(40))
        }
        history = updated
        Self.saveStoredValue(updated, forKey: Keys.history)

        if let cat = item.category, !cat.isEmpty {
            categoryAffinity[cat, default: 0] += 1
            Self.saveStoredValue(categoryAffinity, forKey: Keys.affinity)
        }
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

    nonisolated static func formatViewCount(_ count: Int64) -> String {
        if count >= 1_000_000 {
            let m = Double(count) / 1_000_000.0
            let formatted = m >= 10 ? String(format: "%.0f", m) : String(format: "%.1f", m).replacingOccurrences(of: ".", with: ",")
            return "\(formatted) Tr lượt xem"
        }
        if count >= 1_000 {
            let k = Double(count) / 1_000.0
            return "\(Int(k.rounded())) N lượt xem"
        }
        return "\(count) lượt xem"
    }

    nonisolated static func formatRelativeTime(_ isoString: String) -> String {
        guard !isoString.isEmpty else { return "" }
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = fmt.date(from: isoString)
        if date == nil {
            fmt.formatOptions = [.withInternetDateTime]
            date = fmt.date(from: isoString)
        }
        guard let parsed = date else { return "" }
        let seconds = max(60, Int(Date().timeIntervalSince(parsed)))
        if seconds < 3600 {
            return "\(seconds / 60) phút trước"
        }
        if seconds < 86_400 {
            return "\(seconds / 3600) giờ trước"
        }
        let days = seconds / 86_400
        if days < 7 {
            return "\(days) ngày trước"
        }
        if days < 30 {
            return "\(days / 7) tuần trước"
        }
        if days < 365 {
            return "\(days / 30) tháng trước"
        }
        return "\(days / 365) năm trước"
    }

    nonisolated static func formatISO8601Duration(_ iso: String) -> String? {
        guard iso.hasPrefix("PT") else { return nil }
        let body = iso.dropFirst(2)
        var hours = 0
        var minutes = 0
        var seconds = 0
        var numberBuffer = ""

        for ch in body {
            if ch.isNumber {
                numberBuffer.append(ch)
            } else {
                let val = Int(numberBuffer) ?? 0
                numberBuffer = ""
                if ch == "H" {
                    hours = val
                } else if ch == "M" {
                    minutes = val
                } else if ch == "S" {
                    seconds = val
                }
            }
        }

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    nonisolated static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }

    private func recommendationScore(
        _ item: YouTubeVideoItem,
        targetCat: String?,
        targetChannel: String?
    ) -> Int {
        var score = categoryAffinity[item.category ?? "", default: 0] * 10
        if let targetCat, item.category == targetCat {
            score += 50
        }
        if let targetChannel, item.channelId == targetChannel {
            score += 30
        }
        if isSubscribed(channelId: item.channelId) {
            score += 25
        }
        return score
    }

    private func mergeAndRankFeed(buckets: [[YouTubeVideoItem]]) -> [YouTubeVideoItem] {
        guard !buckets.isEmpty else { return [] }
        let sortedBuckets = buckets.sorted { lhs, rhs in
            let lhsCat = lhs.first?.category ?? ""
            let rhsCat = rhs.first?.category ?? ""
            return categoryAffinity[lhsCat, default: 0] > categoryAffinity[rhsCat, default: 0]
        }
        let maxLen = sortedBuckets.map(\.count).max() ?? 0
        var interleaved: [YouTubeVideoItem] = []
        var seen: Set<String> = []

        for idx in 0..<maxLen {
            for bucket in sortedBuckets where idx < bucket.count {
                let candidate = bucket[idx]
                if seen.insert(candidate.id).inserted {
                    interleaved.append(candidate)
                }
            }
        }
        return Array(interleaved.prefix(60))
    }

    private func deduplicateVideos(_ items: [YouTubeVideoItem]) -> [YouTubeVideoItem] {
        var seen: Set<String> = []
        return items.filter { seen.insert($0.id).inserted }
    }

    private nonisolated static func fetchAtomChannelFeed(
        channelId: String,
        categoryName: String,
        fallbackChannelName: String
    ) async -> [YouTubeVideoItem] {
        var components = URLComponents(string: "https://www.youtube.com/feeds/videos.xml")
        components?.queryItems = [URLQueryItem(name: "channel_id", value: channelId)]
        guard let url = components?.url else {
            return []
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return []
            }
            return YouTubeAtomFeedParser.parse(
                data: data,
                categoryName: categoryName,
                fallbackChannelName: fallbackChannelName
            )
        } catch {
            return []
        }
    }

    private nonisolated static func fetchPopularVideos(apiKey: String) async -> [YouTubeVideoItem] {
        var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/videos")
        components?.queryItems = [
            URLQueryItem(name: "part", value: "snippet,contentDetails,statistics"),
            URLQueryItem(name: "chart", value: "mostPopular"),
            URLQueryItem(name: "regionCode", value: "VN"),
            URLQueryItem(name: "maxResults", value: "25"),
            URLQueryItem(name: "key", value: apiKey)
        ]
        guard let url = components?.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 10

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return []
            }
            let decoded = try JSONDecoder().decode(YouTubePopularVideosAPIResponse.self, from: data)
            return decoded.items.compactMap { item in
                guard isValidVideoID(item.id) else { return nil }
                let thumb = item.snippet.thumbnails.maxres?.url
                    ?? item.snippet.thumbnails.standard?.url
                    ?? item.snippet.thumbnails.high?.url
                    ?? item.snippet.thumbnails.medium?.url
                    ?? item.snippet.thumbnails.default?.url
                    ?? "https://i.ytimg.com/vi/\(item.id)/hqdefault.jpg"
                let views = item.statistics?.viewCount.flatMap { Int64($0) }.map { formatViewCount($0) }
                let dur = item.contentDetails?.duration.flatMap { formatISO8601Duration($0) }
                let cleanDesc = item.snippet.description.flatMap {
                    $0.isEmpty ? nil : decodeHTMLEntities($0)
                }
                return YouTubeVideoItem(
                    id: item.id,
                    title: decodeHTMLEntities(item.snippet.title),
                    channelTitle: decodeHTMLEntities(item.snippet.channelTitle),
                    thumbnailURL: thumb,
                    publishedAt: item.snippet.publishedAt,
                    channelId: item.snippet.channelId,
                    viewCountText: views,
                    durationText: dur,
                    category: mapCategoryName(categoryId: item.snippet.categoryId),
                    descriptionText: cleanDesc
                )
            }
        } catch {
            return []
        }
    }

    private nonisolated static func fetchChannelAvatarURLs(
        channelIds: [String],
        apiKey: String
    ) async -> [String: String] {
        guard !channelIds.isEmpty else { return [:] }
        var components = URLComponents(string: "https://www.googleapis.com/youtube/v3/channels")
        components?.queryItems = [
            URLQueryItem(name: "part", value: "snippet"),
            URLQueryItem(name: "id", value: channelIds.joined(separator: ",")),
            URLQueryItem(name: "key", value: apiKey)
        ]
        guard let url = components?.url else { return [:] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 8

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                return [:]
            }
            let decoded = try JSONDecoder().decode(YouTubeChannelsAPIResponse.self, from: data)
            var result: [String: String] = [:]
            for item in decoded.items {
                if let urlStr = item.snippet.thumbnails.medium?.url ?? item.snippet.thumbnails.default?.url {
                    result[item.id] = urlStr
                }
            }
            return result
        } catch {
            return [:]
        }
    }

    private nonisolated static func mapCategoryName(categoryId: String?) -> String {
        switch categoryId {
        case "10":
            return YouTubeFeedCategory.music.rawValue
        case "20":
            return YouTubeFeedCategory.gaming.rawValue
        case "25":
            return YouTubeFeedCategory.news.rawValue
        case "28":
            return YouTubeFeedCategory.tech.rawValue
        case "26", "27":
            return YouTubeFeedCategory.knowledge.rawValue
        default:
            return YouTubeFeedCategory.entertainment.rawValue
        }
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
