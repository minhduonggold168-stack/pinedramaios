import SwiftUI

struct ContentView: View {
    var body: some View {
        TabView {
            VaultView()
                .tabItem {
                    Label("Kho 100GB", systemImage: "externaldrive.fill.badge.icloud")
                }

            YouTubeLiteView()
                .tabItem {
                    Label("YouTube Lite", systemImage: "play.rectangle.fill")
                }

            DNSView()
                .tabItem {
                    Label("Lọc DNS", systemImage: "shield.checkered")
                }
        }
    }
}

#Preview {
    ContentView()
}
