import Foundation
import UserNotifications

/// Lightweight local notification helper used to alert when a PineDesk PC background job finishes.
enum LocalNotificationService {
    static func requestPermissionIfNeeded() {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
    }

    static func notifyJobCompleted(title: String, body: String, identifier: String = UUID().uuidString) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.4, repeats: false)
        let request = UNNotificationRequest(identifier: "pinering.job.\(identifier)", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
