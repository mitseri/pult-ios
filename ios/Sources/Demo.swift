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
    ]

    static let projects: [Project] = [
        Project(cwd: "C:/work/sites", name: "Сайты"),
        Project(cwd: "C:/work/docs", name: "Документы"),
        Project(cwd: "C:/work/bots", name: "Боты"),
    ]
}
