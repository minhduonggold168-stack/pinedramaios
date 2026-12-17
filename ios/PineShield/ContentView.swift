import SwiftUI

struct ContentView: View {
    @ObservedObject private var playback = VaultPlaybackManager.shared

    var body: some View {
        TabView {
            VaultView()
                .vaultMiniPlayerInset()
                .tabItem {
                    Label("Kho 100GB", systemImage: "externaldrive.fill.badge.icloud")
                }

            YouTubeLiteView()
                .vaultMiniPlayerInset()
                .tabItem {
                    Label("YouTube Lite", systemImage: "play.rectangle.fill")
                }

            DNSView()
                .vaultMiniPlayerInset()
                .tabItem {
                    Label("Lọc DNS", systemImage: "shield.checkered")
                }
        }
        .sheet(isPresented: $playback.isSheetPresented) {
            VaultPlayerSheet()
        }
    }
}

#Preview {
    ContentView()
}
