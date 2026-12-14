import SwiftUI

private struct ChatIDKey: EnvironmentKey { static let defaultValue = "" }

extension EnvironmentValues {
    var chatID: String {
        get { self[ChatIDKey.self] }
        set { self[ChatIDKey.self] = newValue }
    }
}

/// Картинка, путь к которой назван в сообщении: вместо пути показываем само фото.
struct ChatPhoto: View {
    let path: String
    @Environment(Store.self) private var store
    @Environment(\.chatID) private var chatID
    @State private var image: UIImage?
    @State private var full = false
    @State private var gone = false

    private static let cache = NSCache<NSString, UIImage>()
    private static let pattern = try! NSRegularExpression(
        pattern: #"(?:[A-Za-z]:\\|/Users/|/home/)[^<>|*?":\n\r`]+?\.(?:png|jpe?g|webp|gif)(?![A-Za-z0-9])"#,
        options: .caseInsensitive)

    static func paths(in text: String) -> [String] {
        var out: [String] = []
        for m in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let r = Range(m.range, in: text) else { continue }
            let p = String(text[r])
            if !out.contains(p) { out.append(p) }
        }
        return Array(out.prefix(12))
    }

    var body: some View {
        Group {
            if let image {
                Button { full = true } label: {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxWidth: 260, maxHeight: 340, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(GlassPress())
            } else if !gone && !store.demo {
                ProgressView().frame(width: 120, height: 90)
                    .background(Color.pPanel.opacity(0.94), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .task(id: chatID + path) { await load() }
        .fullScreenCover(isPresented: $full) {
            if let image { PhotoFull(image: image) }
        }
    }

    private func load() async {
        let key = (chatID + "|" + path) as NSString
        if let c = Self.cache.object(forKey: key) { image = c; return }
        guard !store.demo, !chatID.isEmpty,
              let c = chatID.addingPercentEncoding(withAllowedCharacters: .pultSafe),
              let p = path.addingPercentEncoding(withAllowedCharacters: .pultSafe) else { return }
        if let d = try? await store.api.data("/api/media?s=1&chat=\(c)&p=\(p)"), let im = UIImage(data: d) {
            Self.cache.setObject(im, forKey: key)
            image = im
        } else if !Task.isCancelled {
            gone = true          // файла уже нет на компе — остаётся путь в тексте
        }
    }
}

/// Фото на весь экран: увеличение пальцами, «Поделиться».
private struct PhotoFull: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        GeometryReader { g in
            ScrollView([.horizontal, .vertical], showsIndicators: false) {
                Image(uiImage: image).resizable().scaledToFit()
                    .frame(width: g.size.width * max(1, zoom * pinch), height: g.size.height * max(1, zoom * pinch))
            }
            .gesture(MagnificationGesture()
                .updating($pinch) { v, s, _ in s = v }
                .onEnded { zoom = min(5, max(1, zoom * $0)) })
            .onTapGesture(count: 2) { withAnimation(.snappy) { zoom = zoom > 1 ? 1 : 2.5 } }
        }
        .background(Color.black.ignoresSafeArea())
        .overlay(alignment: .top) {
            HStack {
                Button { dismiss() } label: { Image(systemName: "xmark").padding(12) }
                Spacer()
                ShareLink(item: Image(uiImage: image), preview: SharePreview("Фото", image: Image(uiImage: image))) {
                    Image(systemName: "square.and.arrow.up").padding(12)
                }
            }
            .font(.title3.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 8)
        }
    }
}
