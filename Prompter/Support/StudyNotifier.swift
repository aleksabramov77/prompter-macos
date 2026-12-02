import Foundation
import UserNotifications

/// Напоминание о тренировке. Клик по нему открывает вкладку «Тренировка».
final class StudyNotifier: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let categoryID = "study-reminder"
    var onOpen: (@MainActor () -> Void)?

    private var center: UNUserNotificationCenter { .current() }

    func activate() {
        center.delegate = self
    }

    func requestAccess() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    func send(title: String, body: String) async {
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            guard await requestAccess() else { return }
        } else if settings.authorizationStatus == .denied {
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = Self.categoryID
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        try? await center.add(request)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.notification.request.content.categoryIdentifier == Self.categoryID else { return }
        await MainActor.run { onOpen?() }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
