import UIKit
import Foundation

/// Пример данных для режима -demo (скриншоты сборки, проверка вида без компа).
enum Demo {
    static let now = Date().timeIntervalSince1970

    static let chats: [ChatItem] = [
        ChatItem(id: "c1", last_sid: "s1", title: "Сайт студии", project: "Сайты", pin: 1, last_at: now - 40,
                 last_text: "Собираю страницу услуг, осталось проверить телефонную вёрстку.", last_who: "claude", read_at: now - 600),
        ChatItem(id: "c2", last_sid: "s2", title: "Отчёт за ноябрь", project: "Документы", last_at: now - 900,
                 last_text: "Какой формат удобнее: таблица или PDF?", last_who: "claude", read_at: now - 2000, state: "waiting_user"),
        ChatItem(id: "c3", last_sid: "s3", title: "Бот для заказов", project: "Боты", last_at: now - 7200,
                 last_text: "Добавь кнопку «Повторить заказ».", last_who: "me", read_at: now - 7000),
        ChatItem(id: "c4", last_sid: "s4", title: "Разбор логов сервера", project: "Сервер", last_at: now - 90000,
                 last_text: "Не смог подключиться к базе, нужен пароль.", last_who: "claude", read_at: now - 80000, state: "error"),
        ChatItem(id: "c5", last_sid: "s5", title: "Музыка для ролика", project: "Видео", last_at: now - 200000,
                 last_text: "Подобрал три трека, ссылки в папке.", last_who: "claude", read_at: now - 190000),
    ]

    static let feed: [FeedItem] = [
        FeedItem(k: "1", who: "me", at: now - 400, text: "Сделай страницу услуг для сайта студии, как в макете."),
        FeedItem(k: "2", who: "tool", at: now - 380, items: ["Читаю макет", "Правлю services.html"], count: 2),
        FeedItem(k: "3", who: "claude", at: now - 300, text: "Готово: **страница услуг** с тремя блоками и ценами. Проверил на телефоне — всё ровно.\n\n```choices\n{\"q\": \"Что дальше?\", \"options\": [\"Добавить отзывы\", \"Выложить на сайт\"]}\n```"),
        FeedItem(k: "4", who: "me", at: now - 60, text: "Добавить отзывы"),
        FeedItem(k: "5", who: "tool", at: now - 40, items: ["Ищу отзывы в папке", "Правлю reviews.html"], count: 2),
        FeedItem(k: "6", who: "claude", at: now - 20, text: "Собрал три варианта блока отзывов, выбери на странице.\n\n```vybor\n{\"id\": \"reviews\", \"title\": \"Блок отзывов\"}\n```"),
    ]

    static let vybor: VyPage = {
        typealias O = VyPage.Opt
        var p = VyPage()
        p.title = "Блок отзывов"
        p.intro = "Как показать отзывы на странице услуг?"
        p.questions = [
            .init(id: "q1", q: "Вид блока", multi: false, options: [
                O(id: "a", t: "Карусель", d: "Одна карточка за раз, листается пальцем.", img: false),
                O(id: "b", t: "Сетка 2×2", d: "Четыре отзыва сразу, без движения.", img: false),
                O(id: "c", t: "Цитата дня", d: "Один крупный отзыв, меняется при заходе.", img: false),
            ]),
            .init(id: "q2", q: "Что показать рядом", multi: true, options: [
                O(id: "a", t: "Фото клиента", d: "", img: false),
                O(id: "b", t: "Оценку звёздами", d: "", img: false),
                O(id: "c", t: "Дату", d: "", img: false),
            ]),
        ]
        return p
    }()

    static let rules: [Rule] = [
        Rule(id: "u-1", title: "Отвечай по-русски, коротко", text: "Отвечай по-русски. Коротко, без вступлений.", all: true, projects: [], chats: []),
        Rule(id: "u-2", title: "Копия перед правками", text: "Перед изменением файлов делай резервную копию.", all: false, projects: ["Сайт студии"], chats: []),
        Rule(id: "u-3", title: "Без лишних вопросов", text: "Действуй сам, спрашивай только перед удалением и оплатой.", all: false, projects: [], chats: []),
    ]

    static let projects: [Project] = [
        Project(cwd: "C:/work/sites", name: "Сайты"),
        Project(cwd: "C:/work/docs", name: "Документы"),
        Project(cwd: "C:/work/bots", name: "Боты"),
    ]
}

extension Demo {
    static let files: [(String, Bool, Double)] = [
        ("Проекты", true, 0), ("Скриншоты", true, 0), ("Отчёт за ноябрь — финальная версия для клиента.pdf", false, 2.4),
        ("видео_монтаж_v3.mp4", false, 812), ("logo.png", false, 0.3), ("setup.exe", false, 64), ("заметки.txt", false, 0.01)
    ]

    /// Условный рабочий стол для скриншотов раздела «Компьютер».
    static let desktop: UIImage = {
        let size = CGSize(width: 1600, height: 900)
        return UIGraphicsImageRenderer(size: size).image { ctx in
            let c = ctx.cgContext
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                               colors: [UIColor(hex: 0x1d2633).cgColor, UIColor(hex: 0x10141b).cgColor] as CFArray, locations: [0, 1])!
            c.drawLinearGradient(g, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [])
            UIColor(white: 0.08, alpha: 0.9).setFill()
            c.fill(CGRect(x: 0, y: size.height - 56, width: size.width, height: 56))
            let win = UIBezierPath(roundedRect: CGRect(x: 220, y: 120, width: 980, height: 600), cornerRadius: 14)
            UIColor(hex: 0x232a35).setFill(); win.fill()
            UIColor(hex: 0x2c3442).setFill()
            UIBezierPath(roundedRect: CGRect(x: 220, y: 120, width: 980, height: 52), byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: 14, height: 14)).fill()
            for (i, w) in [620, 840, 540, 760, 480, 700].enumerated() {
                UIColor(white: 1, alpha: i == 0 ? 0.55 : 0.18).setFill()
                UIBezierPath(roundedRect: CGRect(x: 260, y: 210 + i * 56, width: w, height: 18), cornerRadius: 9).fill()
            }
            for i in 0..<4 {
                UIColor(white: 1, alpha: 0.16).setFill()
                UIBezierPath(roundedRect: CGRect(x: 40, y: 60 + i * 120, width: 84, height: 84), cornerRadius: 18).fill()
            }
        }
    }()
}
