import SwiftUI

@main
struct PinePocketApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup {
            PinePocketRootView()
                .environmentObject(appState)
                .preferredColorScheme(.dark)
        }
    }
}
