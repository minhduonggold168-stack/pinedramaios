import AVFoundation
import AVKit
import SwiftUI

struct HardwareAVPlayerController: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.allowsPictureInPicturePlayback = true
        controller.canStartPictureInPictureAutomaticallyFromInline = true
        controller.updatesNowPlayingInfoCenter = true
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: ()) {
        uiViewController.player?.pause()
        uiViewController.player = nil
    }
}

struct VaultPlayerSheet: View {
    let video: VaultVideoItem
    let streamURL: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer

    init(video: VaultVideoItem, streamURL: URL) {
        self.video = video
        self.streamURL = streamURL
        _player = State(initialValue: AVPlayer(url: streamURL))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HardwareAVPlayerController(player: player)
                    .ignoresSafeArea(edges: .horizontal)
                    .background(Color.black)

                VStack(alignment: .leading, spacing: 6) {
                    Text(video.title)
                        .font(.headline)
                    HStack {
                        Label("Giải mã phần cứng AVPlayer · 0% QC", systemImage: "cpu")
                            .font(.caption)
                            .foregroundStyle(.green)
                        Spacer()
                        Text(VaultService.formatBytes(video.size))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground))
            }
            .navigationTitle("Trình phát PineVault")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Đóng") {
                        player.pause()
                        dismiss()
                    }
                }
            }
            .onAppear {
                player.play()
            }
            .onDisappear {
                player.pause()
            }
        }
    }
}

struct VerticalVaultFeedView: View {
    let videos: [VaultVideoItem]
    let streamURLResolver: (VaultVideoItem) -> URL?
    @Environment(\.dismiss) private var dismiss
    @State private var activeVideoID: String?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()

            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(videos) { video in
                        VerticalFeedPage(
                            video: video,
                            streamURL: streamURLResolver(video),
                            isActive: activeVideoID == video.id
                        )
                        .containerRelativeFrame([.horizontal, .vertical])
                        .id(video.id)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.paging)
            .scrollPosition(id: $activeVideoID)
            .ignoresSafeArea()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.white.opacity(0.9), .black.opacity(0.55))
                    .padding()
            }
            .accessibilityLabel("Đóng chế độ lướt dọc")
        }
        .onAppear {
            if activeVideoID == nil {
                activeVideoID = videos.first?.id
            }
        }
    }
}

private struct VerticalFeedPage: View {
    let video: VaultVideoItem
    let streamURL: URL?
    let isActive: Bool
    @State private var player: AVPlayer?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if isActive, let player {
                HardwareAVPlayerController(player: player)
            } else {
                Color.black
                ProgressView()
                    .tint(.white)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(video.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .shadow(radius: 4)
                Text("PineVault · \(VaultService.formatBytes(video.size)) · 0% QC")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                    .shadow(radius: 4)
            }
            .padding()
            .padding(.bottom, 56)
            .allowsHitTesting(false)
        }
        .onChange(of: isActive, initial: true) { _, nowActive in
            if nowActive {
                guard let streamURL else { return }
                let newPlayer = AVPlayer(url: streamURL)
                self.player = newPlayer
                newPlayer.play()
            } else {
                player?.pause()
                player = nil
            }
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}
