import SwiftUI

/// Короткая презентация при первом запуске без компа. Потом — демо-чаты для примера.
struct IntroView: View {
    var done: () -> Void
    @State private var page = 0

    private struct Page { var icon: String; var tint: Color; var title: String; var text: String }
    private let pages: [Page] = [
        Page(icon: "bubble.left.and.bubble.right", tint: .pBlue, title: "Все чаты Claude — в телефоне",
             text: "Чаты Claude Code с твоего компьютера в одном списке: какой работает, какой ждёт ответа. Пиши, отвечай кнопками, запускай новые."),
        Page(icon: "desktopcomputer", tint: .pMint, title: "Компьютер под рукой",
             text: "Смотри экран компа, управляй им, открывай и скачивай файлы — откуда угодно."),
        Page(icon: "bell.badge", tint: .pAmber, title: "Не нужно сидеть и ждать",
             text: "Пуш придёт, когда Claude закончил или ждёт твоего решения. Ответить можно прямо из уведомления."),
        Page(icon: "qrcode.viewfinder", tint: .pBlue, title: "Как подключить",
             text: "Поставь бесплатную программу «Пульт» на Windows или Mac и отсканируй QR-код. Пока можно посмотреть пример с придуманными чатами."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if page < pages.count - 1 {
                    Button("Пропустить") { done() }.font(.callout).foregroundStyle(Color.pDim)
                }
            }
            .frame(height: 44).padding(.horizontal, 20)
            TabView(selection: $page) {
                ForEach(pages.indices, id: \.self) { i in
                    let p = pages[i]
                    VStack(spacing: 22) {
                        Spacer()
                        Image(systemName: p.icon)
                            .font(.system(size: 54, weight: .regular))
                            .foregroundStyle(p.tint)
                            .frame(width: 120, height: 120)
                            .pGlass(32, tint: p.tint)
                        Text(p.title).font(.title.bold()).foregroundStyle(Color.pText).multilineTextAlignment(.center)
                        Text(p.text).font(.body).foregroundStyle(Color.pFog).multilineTextAlignment(.center)
                        Spacer()
                    }
                    .padding(.horizontal, 28)
                    .tag(i)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            VStack(spacing: 12) {
                if page < pages.count - 1 {
                    Button { withAnimation { page += 1 } } label: {
                        Text("Дальше").frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button { done() } label: {
                        Text("Посмотреть пример").frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        UIApplication.shared.open(URL(string: "https://pult-site.laau-site.workers.dev/download")!)
                    } label: {
                        Label("Скачать программу для компа", systemImage: "arrow.down.circle")
                            .frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 24).padding(.bottom, 24)
        }
        .background(Color.pBg.ignoresSafeArea())
    }
}
