import SwiftUI
import UIKit

enum PineTheme {
    static let bg = Color(red: 0.04, green: 0.04, blue: 0.05)
    static let surface = Color(red: 0.11, green: 0.11, blue: 0.13)
    static let pill = Color(red: 0.16, green: 0.16, blue: 0.18)
    static let crimson = Color(red: 1.0, green: 0.08, blue: 0.24)
    static let lavenderButton = Color(red: 0.78, green: 0.85, blue: 1.0)
    static let emerald = Color(red: 0.18, green: 0.84, blue: 0.45)
    static let subtleText = Color(white: 0.65)
    static let divider = Color.white.opacity(0.08)
    static let youtubeSpring = Animation.spring(response: 0.35, dampingFraction: 0.86)
}

enum PineHaptics {
    @MainActor
    static func light() {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred()
    }
}

@MainActor
final class AvatarImageCache {
    static let shared = AvatarImageCache()
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 120
    }

    func image(for urlString: String) -> UIImage? {
        cache.object(forKey: urlString as NSString)
    }

    func store(_ image: UIImage, for urlString: String) {
        cache.setObject(image, forKey: urlString as NSString)
    }

    func clear() {
        cache.removeAllObjects()
    }
}

struct ChannelAvatarView: View {
    let name: String
    var size: CGFloat = 38
    var imageURL: String? = nil

    @State private var loadedImage: UIImage?

    private static let palette: [(Color, Color)] = [
        (Color(red: 0.92, green: 0.25, blue: 0.35), Color(red: 0.65, green: 0.10, blue: 0.28)),
        (Color(red: 0.18, green: 0.52, blue: 0.96), Color(red: 0.10, green: 0.30, blue: 0.74)),
        (Color(red: 0.14, green: 0.74, blue: 0.52), Color(red: 0.05, green: 0.48, blue: 0.36)),
        (Color(red: 0.64, green: 0.34, blue: 0.95), Color(red: 0.42, green: 0.16, blue: 0.72)),
        (Color(red: 0.95, green: 0.52, blue: 0.16), Color(red: 0.74, green: 0.28, blue: 0.08)),
    ]

    private var colors: (Color, Color) {
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return Self.palette[sum % Self.palette.count]
    }

    private var initial: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "P" }
        return String(first).uppercased()
    }

    private var sanitizedURL: String? {
        guard let raw = imageURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https" else {
            return nil
        }
        return url.absoluteString
    }

    private var monogramCircle: some View {
        ZStack {
            Circle()
                .fill(
                    LinearGradient(
                        colors: [colors.0, colors.1],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Text(initial)
                .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
    }

    var body: some View {
        Group {
            if let displayImage = loadedImage ?? sanitizedURL.flatMap({ AvatarImageCache.shared.image(for: $0) }) {
                Image(uiImage: displayImage)
                    .resizable()
                    .scaledToFill()
            } else {
                monogramCircle
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .task(id: sanitizedURL) {
            guard let targetURL = sanitizedURL else {
                loadedImage = nil
                return
            }
            if let cached = AvatarImageCache.shared.image(for: targetURL) {
                loadedImage = cached
                return
            }
            guard let url = URL(string: targetURL) else { return }
            do {
                let (data, response) = try await URLSession.shared.data(from: url)
                guard !Task.isCancelled,
                      let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let uiImage = UIImage(data: data) else {
                    return
                }
                AvatarImageCache.shared.store(uiImage, for: targetURL)
                loadedImage = uiImage
            } catch {
                // Keep monogram fallback cleanly.
            }
        }
    }
}

struct YouTubeFeedCard: View {
    let item: YouTubeVideoItem
    @ObservedObject var service: YouTubeService
    let onTap: () -> Void
    let onSaveToPlaylist: (YouTubeVideoItem) -> Void

    private var subtitleLine: String {
        var parts: [String] = [item.channelTitle]
        if let views = item.viewCountText, !views.isEmpty {
            parts.append(views)
        }
        let rel = YouTubeService.formatRelativeTime(item.publishedAt)
        if !rel.isEmpty {
            parts.append(rel)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .bottomTrailing) {
                Rectangle()
                    .fill(PineTheme.surface)
                    .aspectRatio(16.0 / 9.0, contentMode: .fit)
                    .overlay {
                        AsyncImage(url: URL(string: item.thumbnailURL)) { phase in
                            switch phase {
                            case .success(let image):
                                image
                                    .resizable()
                                    .scaledToFill()
                            default:
                                PineTheme.surface
                            }
                        }
                    }
                    .clipped()

                if let dur = item.durationText, !dur.isEmpty {
                    Text(dur)
                        .font(.system(size: 11, weight: .bold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Color.black.opacity(0.82))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .padding(8)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTap)

            HStack(alignment: .top, spacing: 12) {
                ChannelAvatarView(
                    name: item.channelTitle,
                    size: 38,
                    imageURL: service.avatarURL(for: item.channelId) ?? item.channelAvatarURL
                )
                .onTapGesture(perform: onTap)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    Text(subtitleLine)
                        .font(.system(size: 12.5))
                        .foregroundStyle(PineTheme.subtleText)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)

                Menu {
                    Button {
                        service.playNextInQueue(item)
                    } label: {
                        Label("Phát tiếp theo", systemImage: "text.insert")
                    }

                    Button {
                        service.enqueue(item)
                    } label: {
                        Label("Thêm vào Xem sau", systemImage: "clock")
                    }

                    Button {
                        onSaveToPlaylist(item)
                    } label: {
                        Label("Lưu vào Playlist", systemImage: "folder.badge.plus")
                    }

                    Button {
                        service.toggleFavorite(item)
                    } label: {
                        Label(
                            service.isFavorite(item) ? "Bỏ video đã thích" : "Thích video",
                            systemImage: service.isFavorite(item) ? "heart.slash" : "heart"
                        )
                    }

                    if let cid = item.channelId, !cid.isEmpty {
                        Button {
                            service.toggleSubscription(channelId: cid, name: item.channelTitle)
                        } label: {
                            Label(
                                service.isSubscribed(channelId: cid) ? "Hủy đăng ký kênh" : "Đăng ký kênh",
                                systemImage: service.isSubscribed(channelId: cid) ? "bell.slash" : "bell"
                            )
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(PineTheme.subtleText)
                        .rotationEffect(.degrees(90))
                        .frame(width: 30, height: 32)
                        .contentShape(Rectangle())
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)
        }
        .background(PineTheme.bg)
    }
}

struct YouTubePlayerSheet: View {
    @Binding var activeVideo: YouTubeVideoItem?
    @ObservedObject var service: YouTubeService
    @ObservedObject var playerController: YouTubePlayerController
    @State private var isMinimized = false

    var body: some View {
        YouTubeWatchOverlay(
            activeVideo: $activeVideo,
            isMinimized: $isMinimized,
            service: service,
            playerController: playerController,
            bottomDockClearance: 16
        )
    }
}

struct AddToPlaylistSheet: View {
    let video: YouTubeVideoItem
    @ObservedObject var service: YouTubeService
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""

    var body: some View {
        NavigationStack {
            List {
                Section("Tạo nhanh Playlist mới") {
                    HStack {
                        TextField("Tên playlist...", text: $newName)
                        Button("Tạo & Thêm") {
                            if let created = service.createPlaylist(name: newName) {
                                service.add(video, toPlaylist: created.id)
                                newName = ""
                                dismiss()
                            }
                        }
                        .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }

                Section("Chọn Playlist có sẵn") {
                    if service.playlists.isEmpty {
                        Text("Chưa có Playlist nào.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(service.playlists) { playlist in
                            Button {
                                service.add(video, toPlaylist: playlist.id)
                                dismiss()
                            } label: {
                                HStack {
                                    Text(playlist.name)
                                    Spacer()
                                    if playlist.items.contains(where: { $0.id == video.id }) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                    } else {
                                        Text("\(playlist.items.count) video")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Lưu vào Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Đóng") {
                        dismiss()
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

struct YouTubeLiteView: View {
    @StateObject private var service = YouTubeService()
    @StateObject private var playerController = YouTubePlayerController()
    @State private var activeVideo: YouTubeVideoItem?
    @State private var isMinimized = false
    @State private var videoToSave: YouTubeVideoItem?

    var body: some View {
        ZStack {
            NavigationStack {
                ScrollView {
                    LazyVStack(spacing: 18) {
                        ForEach(service.homeFeed) { item in
                            YouTubeFeedCard(
                                item: item,
                                service: service,
                                onTap: {
                                    VaultPlaybackManager.shared.pause()
                                    isMinimized = false
                                    service.recordPlay(item)
                                    activeVideo = item
                                },
                                onSaveToPlaylist: { videoToSave = $0 }
                            )
                        }
                    }
                }
                .background(PineTheme.bg)
                .navigationTitle("YouTube Lite")
                .sheet(item: $videoToSave) { video in
                    AddToPlaylistSheet(video: video, service: service)
                }
                .task {
                    await service.loadHomeFeed()
                }
            }

            YouTubeWatchOverlay(
                activeVideo: $activeVideo,
                isMinimized: $isMinimized,
                service: service,
                playerController: playerController,
                bottomDockClearance: 16
            )
        }
        .preferredColorScheme(.dark)
    }
}
