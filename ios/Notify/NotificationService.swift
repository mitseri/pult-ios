import UserNotifications

/// Подменяет «Пульт / Готово» на название чата и начало ответа — расшифровывая их прямо на телефоне.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler done: @escaping (UNNotificationContent) -> Void) {
        guard let c = request.content.mutableCopy() as? UNMutableNotificationContent,
              let enc = c.userInfo["enc"] as? String, let m = PushBox.open(enc) else { return done(request.content) }
        if let t = m["t"], !t.isEmpty { c.title = t }
        if let s = m["s"], !s.isEmpty { c.subtitle = s }
        if let b = m["b"], !b.isEmpty { c.body = b }
        done(c)
    }
}
