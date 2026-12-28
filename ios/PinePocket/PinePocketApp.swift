import SwiftUI
import UIKit

@main
struct PinePocketApp: App {
    @UIApplicationDelegateAdaptor(PineRingAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    init() {
        let appearance = UITabBarAppearance()
        appearance.configureWithOpaqueBackground()
        appearance.backgroundColor = UIColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1.0)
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
