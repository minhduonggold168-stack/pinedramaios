import SwiftUI
import UIKit

@main
struct PinePocketApp: App {
    @StateObject private var appState = AppState()

    init() {
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1.0)
        UITabBar.appearance().standardAppearance = appearance
        UITabBar.appearance().scrollEdgeAppearance = appearance
    }

    var body: some Scene {
        WindowGroup {
            PinePocketRootView()
                .environmentObject(appState)
                .preferredColorScheme(.dark)
        }
    }
}
