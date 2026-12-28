import SwiftUI
import UIKit

final class PineRingAppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .portrait

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        Self.orientationLock
    }
}

/// Manages runtime orientation locking so the `PC` (PineDesk) tab enters landscape fullscreen cleanly.
@MainActor
final class OrientationManager: ObservableObject {
    static let shared = OrientationManager()

    @Published private(set) var isLandscapeLocked: Bool = false

    private init() {}

    func lockLandscape() {
        isLandscapeLocked = true
        PineRingAppDelegate.orientationLock = .landscapeRight
        applyGeometryUpdate(mask: .landscapeRight)
    }

    func unlockPortrait() {
        isLandscapeLocked = false
        PineRingAppDelegate.orientationLock = .portrait
        applyGeometryUpdate(mask: .portrait)
    }

    private func applyGeometryUpdate(mask: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let windowScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else {
            return
        }
        for window in windowScene.windows {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        let prefs = UIWindowScene.GeometryPreferences.iOS(interfaceOrientations: mask)
        windowScene.requestGeometryUpdate(prefs) { _ in }
    }
}
