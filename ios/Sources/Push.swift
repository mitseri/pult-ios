import Observation
import SwiftUI
import UserNotifications

/// Push-уведомления: «чат закончил задачу». Токен уходит на ПК (link.py), шлёт ретранслятор через APNs.
@MainActor @Observable
final class PushHub {
    static let shared = PushHub()
    var token: String?
    var tokenError: String?          // почему iOS не выдала токен — показываем в «Уведомлениях»
    var openChat: String?            // чат, который открыть по нажатию на уведомление
    var replyChat: String?           // ответ, набранный прямо в уведомлении: какой чат…
    var replyText: String?           // …и что отправить
    var draft: String?               // текст идеи для «Нового чата»
    var newTask: String?             // задача из Siri — открыть «Новый чат» с этим текстом

    /// Забрать ответ из уведомления, если он для этого чата.
    func takeReply(for chat: String) -> String? {
        guard replyChat == chat, let t = replyText, !t.isEmpty else { return nil }
        replyChat = nil; replyText = nil
        return t
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ app: UIApplication, didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        // Кнопки в уведомлении: ответить текстом или «Продолжай» одним нажатием.
        let reply = UNTextInputNotificationAction(identifier: "reply", title: "Ответить", options: [.foreground],
                                                  textInputButtonTitle: "Отправить", textInputPlaceholder: "Задача для Claude")
        let go = UNNotificationAction(identifier: "go", title: "Продолжай", options: [.foreground],
                                      icon: UNNotificationActionIcon(systemImageName: "arrow.right.circle"))
        let explain = UNNotificationAction(identifier: "explain", title: "Объясни проще", options: [.foreground],
                                           icon: UNNotificationActionIcon(systemImageName: "lightbulb"))
        let vybor = UNNotificationAction(identifier: "vybor", title: "Открыть выбор", options: [.foreground],
                                         icon: UNNotificationActionIcon(systemImageName: "hand.tap"))
        c.setNotificationCategories([
            UNNotificationCategory(identifier: "CHAT", actions: [reply, go, explain], intentIdentifiers: []),
            UNNotificationCategory(identifier: "VYBOR", actions: [vybor, reply], intentIdentifiers: []),
        ])
        return true
    }

    func application(_ app: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        let hex = token.map { String(format: "%02x", $0) }.joined()
        Task { @MainActor in PushHub.shared.token = hex; PushHub.shared.tokenError = nil }
    }

    func application(_ app: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        let why = error.localizedDescription
        Task { @MainActor in PushHub.shared.tokenError = why }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        // Пока Пульт открыт на экране — ни баннера, ни звука: ответ и так виден в чате.
        Task { @MainActor in
            done(UIApplication.shared.applicationState == .active ? [.badge] : [.banner, .sound, .list, .badge])
        }
    }

    func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        let chat = r.notification.request.content.userInfo["chat"] as? String
        let text: String? = switch r.actionIdentifier {
        case "go": "Продолжай"
        case "explain": "Объясни проще, разжуй по шагам: что сделано, зачем и что это значит для меня. Без жаргона."
        case "reply": (r as? UNTextInputNotificationResponse)?.userText
        default: nil
        }
        Task { @MainActor in
            if let chat, !chat.isEmpty {
                if let text { PushHub.shared.replyChat = chat; PushHub.shared.replyText = text }
                PushHub.shared.openChat = chat
            }
            done()
        }
    }
}
