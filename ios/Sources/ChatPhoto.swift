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

    /// Текст без строк, в которых только путь к картинке: вместо них ниже стоят сами фото.
    static func strip(_ text: String) -> String {
        let marks = CharacterSet(charactersIn: " \t`*•->")
        var lines = text.components(separatedBy: "\n").filter { line in
            let t = line.trimmingCharacters(in: marks)
            guard let p = paths(in: t).first else { return true }
            return t != p
        }
        if lines.count == text.components(separatedBy: "\n").count { return text }
        // Подпись к вложениям без самих путей не нужна.
        while let last = lines.last?.trimmingCharacters(in: .whitespaces),
              last.isEmpty || last.hasPrefix("Файлы (лежат на компе") || last == "Посмотри файлы." {
            lines.removeLast()
        }
        return lines.joined(separator: "\n").replacingOccurrences(of: "\n\n\n+", with: "\n\n", options: .regularExpression)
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
            } else {
                Label(path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? "фото", systemImage: "photo")
                    .font(.footnote).foregroundStyle(Color.pDim)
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
        // Только что отправленное фото комп ещё может не записать в переписку — пробуем несколько раз.
        for wait in [0, 2, 5, 10] {
            try? await Task.sleep(for: .seconds(wait))
            if Task.isCancelled { return }
            if let d = try? await store.api.data("/api/media?s=1&chat=\(c)&p=\(p)"), let im = UIImage(data: d) {
                Self.cache.setObject(im, forKey: key)
                image = im
                return
            }
        }
        gone = true          // файла уже нет на компе — остаётся его имя
    }
}

/// Фото на весь экран: увеличение пальцами и двойным касанием, «Поделиться», закрытие свайпом вниз или вверх.
struct PhotoFull: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var drag: CGFloat = 0

    var body: some View {
        ZoomImage(image: image, onDrag: { drag = $0 }, onEnd: { close in
            if close { dismiss() } else { withAnimation(.spring(duration: 0.3)) { drag = 0 } }
        })
            .ignoresSafeArea()
            .offset(y: drag)
            .background(Color.black.opacity(1 - min(abs(drag) / 400, 0.7)).ignoresSafeArea())
            .presentationBackground(.clear)
            .overlay(alignment: .top) {
                HStack {
                    Button { dismiss() } label: { Image(systemName: "xmark").padding(12).background(Circle().fill(.black.opacity(0.5))) }
                        .accessibilityLabel("Закрыть")
                    Spacer()
                    ShareLink(item: Image(uiImage: image), preview: SharePreview("Фото", image: Image(uiImage: image))) {
                        Image(systemName: "square.and.arrow.up").padding(12).background(Circle().fill(.black.opacity(0.5)))
                    }
                }
                .font(.title3.weight(.semibold)).foregroundStyle(.white).padding(.horizontal, 12)
            }
    }
}

/// Родное увеличение iOS (UIScrollView): тянется за пальцами, двигается одним пальцем.
private struct ZoomImage: UIViewRepresentable {
    let image: UIImage
    let onDrag: (CGFloat) -> Void
    let onEnd: (Bool) -> Void

    func makeUIView(context: Context) -> ZoomScroll { ZoomScroll(image: image) }
    func updateUIView(_ view: ZoomScroll, context: Context) {
        view.onDrag = onDrag
        view.onEnd = onEnd
    }
}

private final class ZoomScroll: UIScrollView, UIScrollViewDelegate {
    private let picture: UIImageView
    private var laid = CGSize.zero
    private let swipe = UIPanGestureRecognizer()
    var onDrag: (CGFloat) -> Void = { _ in }
    var onEnd: (Bool) -> Void = { _ in }

    init(image: UIImage) {
        picture = UIImageView(image: image)
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 8
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        addSubview(picture)
        let tap = UITapGestureRecognizer(target: self, action: #selector(double))
        tap.numberOfTapsRequired = 2
        addGestureRecognizer(tap)
        swipe.addTarget(self, action: #selector(swiped))
        swipe.maximumNumberOfTouches = 1
        addGestureRecognizer(swipe)
        panGestureRecognizer.require(toFail: swipe)
    }

    /// Свайп закрытия — только когда фото не увеличено и палец идёт по вертикали; иначе работает обычная прокрутка.
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === swipe else { return super.gestureRecognizerShouldBegin(g) }
        let v = swipe.velocity(in: window)
        return zoomScale <= 1.01 && abs(v.y) > abs(v.x)
    }

    @objc private func swiped(_ g: UIPanGestureRecognizer) {
        // Считаем относительно окна: сама картинка в это время едет за пальцем.
        let y = g.translation(in: window).y
        switch g.state {
        case .changed: onDrag(y)
        case .ended: onEnd(abs(y) > 110 || abs(g.velocity(in: window).y) > 900)
        case .cancelled, .failed: onEnd(false)
        default: break
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = picture.image?.size ?? .zero
        if bounds.size != laid, size.width > 0, size.height > 0, bounds.width > 0 {
            laid = bounds.size
            zoomScale = 1
            let k = min(bounds.width / size.width, bounds.height / size.height)
            picture.frame = CGRect(x: 0, y: 0, width: size.width * k, height: size.height * k)
            contentSize = picture.frame.size
        }
        let x = max(0, (bounds.width - contentSize.width) / 2)
        let y = max(0, (bounds.height - contentSize.height) / 2)
        contentInset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { setNeedsLayout() }

    @objc private func double(_ g: UITapGestureRecognizer) {
        if zoomScale > 1 { setZoomScale(1, animated: true); return }
        let p = g.location(in: picture)
        let w = bounds.width / 3, h = bounds.height / 3
        zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
    }
}
