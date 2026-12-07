import Observation
import SwiftUI
import UserNotifications

/// Push-уведомления: «чат закончил задачу». Токен уходит на ПК (link.py), шлёт ретранслятор через APNs.
@MainActor @Observable
final class PushHub {
    static let shared = PushHub()
    var token: String?
    var openChat: String?            // чат, который открыть по нажатию на уведомление
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ app: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ app: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in PushHub.shared.token = hex }
    }

    func application(_ app: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .sound, .list])
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let chat = r.notification.request.content.userInfo["chat"] as? String
        Task { @MainActor in
            if let chat, !chat.isEmpty { PushHub.shared.openChat = chat }
            done()
        }
    }
}
