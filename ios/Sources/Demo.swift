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
