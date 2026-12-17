import SwiftUI

@main
struct PinePlayLiteApp: App {
    var body: some Scene {
        WindowGroup {
            PinePlayLiteRootView()
        }
    }
}

private struct PinePlayLiteRootView: View {
    @ObservedObject private var playback = VaultPlaybackManager.shared

    var body: some View {
        TabView {
            VaultView()
                .vaultMiniPlayerInset()
                .tabItem {
                    Label("Kho Video", systemImage: "externaldrive.fill.badge.icloud")
                }

            YouTubeLiteView()
                .vaultMiniPlayerInset()
                .tabItem {
                    Label("YouTube Lite", systemImage: "play.rectangle.fill")
                }
        }
        .sheet(isPresented: $playback.isSheetPresented) {
            VaultPlayerSheet()
        }
    }
}
