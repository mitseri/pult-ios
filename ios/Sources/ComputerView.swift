import SwiftUI
import UIKit
import PhotosUI
import QuickLook
import UniformTypeIdentifiers

// MARK: - Компьютер: экран, файлы, питание

struct ComputerView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var tab = CommandLine.arguments.contains("-pcfiles") ? 1 : CommandLine.arguments.contains("-pcpower") ? 2 : CommandLine.arguments.contains("-pcsys") ? 3 : 0

    var body: some View {
            VStack(spacing: 12) {
                Picker("", selection: $tab) {
                    Text("Экран").tag(0)
                    Text("Файлы").tag(1)
                    Text("Питание").tag(2)
                    Text("Система").tag(3)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                if !store.online && !store.demo { OfflineBanner().padding(.horizontal, 14) }
                Group {
                    switch tab {
                    case 0: ScreenPane()
                    case 1: FilesPane()
                    case 3: SystemPane()
                    default: PowerPane()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .padding(.top, 6)
            .background { GlassBackdrop(animated: false) }
            .navigationTitle("Компьютер")
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct PCOK: Decodable { var ok: Bool?; var path: String?; var pending: Bool? }

// MARK: Экран

private struct ScreenPane: View {
    @Environment(Store.self) private var store
    @State private var image: UIImage?
    @State private var control = false
    @State private var error: String?
    @State private var text = ""
    @State private var monitor = 1
    @State private var monitors = 1
    @State private var flash: CGPoint?
    @State private var rightNext = false
    @State private var zoom: CGFloat = 1
    @State private var zoomBase: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var panBase: CGSize = .zero
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.55))
                if let image {
                    GeometryReader { g in
                        let fit = fitRect(image.size, in: g.size)
                        Image(uiImage: image).resizable().interpolation(zoom > 1 ? .high : .medium)
                            .frame(width: fit.width, height: fit.height)
                            .overlay(alignment: .topLeading) {
                                if let f = flash {
                                    Circle().stroke(Color.pMint, lineWidth: 2 / zoom).frame(width: 26 / zoom, height: 26 / zoom)
                                        .position(f).transition(.scale.combined(with: .opacity))
                                }
                            }
                            .contentShape(Rectangle())
                            .gesture(SpatialTapGesture().onEnded { v in tap(v.location, fit, rightNext ? "right" : "left"); rightNext = false })
                            .scaleEffect(zoom)
                            .offset(pan)
                            .position(x: fit.midX, y: fit.midY)
                            .gesture(MagnifyGesture()
                                .onChanged { v in zoom = min(4, max(1, zoomBase * v.magnification)); clampPan(fit.size) }
                                .onEnded { _ in zoomBase = zoom; if zoom < 1.05 { resetZoom() } })
                            .simultaneousGesture(DragGesture(minimumDistance: 12)
                                .onChanged { v in
                                    guard zoom > 1 else { return }
                                    pan = CGSize(width: panBase.width + v.translation.width, height: panBase.height + v.translation.height)
                                    clampPan(fit.size)
                                }
                                .onEnded { _ in panBase = pan })
                    }
                    if zoom > 1 {
                        Button { withAnimation(.snappy) { resetZoom() } } label: {
                            Text("\(String(format: "%.1f", zoom))×").font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(Color.pText).padding(.horizontal, 10).frame(minHeight: 32)
                                .pGlassCapsule()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(8)
                        .accessibilityLabel("Сбросить увеличение")
                    }
                } else {
                    ProgressView().tint(Color.pFog)
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(control ? Color.pMint.opacity(0.7) : Color.white.opacity(0.1), lineWidth: control ? 1.5 : 1))
            .padding(.horizontal, 14)

            HStack(spacing: 10) {
                Toggle(isOn: Binding(get: { control }, set: { v in Task { await setControl(v) } })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Управлять").font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                        Text(control ? "Нажатие — клик, два пальца — зум" : "Смотреть · два пальца — зум").font(.caption).foregroundStyle(Color.pDim).lineLimit(1)
                    }
                }
                .tint(Color.pMint)
                if monitors > 1 {
                    Button { monitor = monitor % monitors + 1; image = nil; resetZoom() } label: {
                        Label("\(monitor)", systemImage: "display.2").font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered).tint(Color.pFog)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .pGlass(16)
            .padding(.horizontal, 14)

            if control {
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        TextField("Напечатать на компе", text: $text).focused($typing)
                            .submitLabel(.send).onSubmit { Task { await sendText() } }
                            .padding(.horizontal, 12).padding(.vertical, 9)
                            .pGlassCapsule()
                        Button { Task { await sendText() } } label: { Image(systemName: "arrow.up").font(.body.weight(.bold)).frame(width: 30, height: 30) }.accessibilityLabel("Напечатать")
                            .buttonStyle(.borderedProminent).tint(Color.pBlue).clipShape(Circle())
                            .disabled(text.isEmpty)
                    }
                    HStack(spacing: 8) {
                        key("Enter", 13); key("Esc", 27)
                        Button { Task { await post("/api/screen/key", ["vk": 8]) } } label: { Image(systemName: "delete.left") }
                            .buttonStyle(KeyStyle()).accessibilityLabel("Стереть")
                        Button { rightNext.toggle() } label: { Text("ПКМ").foregroundStyle(rightNext ? Color.pMint : Color.pText) }.buttonStyle(KeyStyle())
                            .accessibilityLabel(rightNext ? "Правый клик включён" : "Следующий клик — правый")
                        Button { Task { await wheel(-3) } } label: { Image(systemName: "chevron.up") }.buttonStyle(KeyStyle()).accessibilityLabel("Прокрутить вверх")
                        Button { Task { await wheel(3) } } label: { Image(systemName: "chevron.down") }.buttonStyle(KeyStyle()).accessibilityLabel("Прокрутить вниз")
                    }
                }
                .padding(.horizontal, 14)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let error { Text(error).font(.footnote).foregroundStyle(Color.pCoral).padding(.horizontal, 14).lineLimit(2) }
            Spacer(minLength: 0)
        }
        .animation(.snappy, value: control)
        .task { await loop() }
        .onDisappear { if control { Task { _ = try? await store.api.post("/api/screen/ctrl", ["on": false]) as PCOK } } }
    }

    private func key(_ t: String, _ vk: Int) -> some View {
        Button { Task { await post("/api/screen/key", ["vk": vk]) } } label: { Text(t).lineLimit(1) }.buttonStyle(KeyStyle())
    }

    private func resetZoom() { zoom = 1; zoomBase = 1; pan = .zero; panBase = .zero }

    private func clampPan(_ s: CGSize) {
        let mx = s.width * (zoom - 1) / 2, my = s.height * (zoom - 1) / 2
        pan = CGSize(width: min(mx, max(-mx, pan.width)), height: min(my, max(-my, pan.height)))
    }

    private func fitRect(_ s: CGSize, in box: CGSize) -> CGRect {
        guard s.width > 0, s.height > 0 else { return .zero }
        let k = min(box.width / s.width, box.height / s.height)
        let w = s.width * k, h = s.height * k
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    private func tap(_ p: CGPoint, _ r: CGRect, _ b: String) {
        guard control, r.width > 0 else { typing = false; return }
        // p — в координатах самой картинки
        let x = min(1, max(0, p.x / r.width)), y = min(1, max(0, p.y / r.height))
        withAnimation(.easeOut(duration: 0.2)) { flash = p }
        Task {
            await post("/api/screen/mouse", ["a": "click", "x": x, "y": y, "b": b, "m": monitor])
            try? await Task.sleep(for: .milliseconds(350))
            withAnimation { flash = nil }
        }
    }

    private func wheel(_ steps: Int) async {
        await post("/api/screen/mouse", ["a": "wheel", "x": 0.5, "y": 0.5, "dy": steps * 120, "m": monitor])
    }

    private func sendText() async {
        let t = text
        guard !t.isEmpty else { return }
        if store.demo { store.askPC = true; return }
        text = ""
        await post("/api/screen/text", ["text": t])
    }

    private func setControl(_ on: Bool) async {
        do {
            _ = try await store.api.post("/api/screen/ctrl", ["on": on]) as PCOK
            control = on
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func post(_ path: String, _ body: [String: Any]) async {
        do { _ = try await store.api.post(path, body) as PCOK; error = nil }
        catch {
            let m = (error as? APIError)?.message ?? error.localizedDescription
            if m.contains("Управление") { control = false; self.error = "Управление выключилось само — включи снова." }
            else { self.error = m }
        }
    }

    private func loop() async {
        if store.demo { image = Demo.desktop; control = CommandLine.arguments.contains("-ctrl"); return }
        if let s = try? await store.api.json("/api/screens") {
            monitors = max(1, (s["items"] as? [Any])?.count ?? 1)
            control = ((s["ctrl"] as? [String: Any])?["on"] as? Bool) ?? false
        }
        while !Task.isCancelled {
            do {
                let d = try await store.api.data("/api/screen?m=\(monitor)&w=1400&q=\(control ? 60 : 50)")
                let img = await Task.detached(priority: .userInitiated) { UIImage(data: d)?.preparingForDisplay() }.value
                if let img { image = img; error = nil }
            } catch {
                self.error = (error as? APIError)?.message ?? "Экран не пришёл"
            }
            try? await Task.sleep(for: .milliseconds(control ? 450 : 1200))
        }
    }
}

private struct KeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.semibold).monospaced())
            .foregroundStyle(Color.pText)
            .frame(maxWidth: .infinity, minHeight: 44)
            .pGlass(12, interactive: true)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

// MARK: Файлы

private struct FItem: Identifiable, Hashable {
    let name: String, path: String, dir: Bool, mb: Double
    var id: String { path }
}

/// «Файлы» из меню — тот же проводник, что и на вкладке «Компьютер».
struct FilesView: View {
    @Environment(Store.self) private var store

    var body: some View {
        VStack(spacing: 8) {
            if !store.online && !store.demo { OfflineBanner().padding(.horizontal, 14) }
            FilesPane().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(.top, 6)
        .background { GlassBackdrop(animated: false) }
        .navigationTitle("Файлы")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct FilesPane: View {
    @Environment(Store.self) private var store
    @State private var dir = ""
    @State private var up = ""
    @State private var title = "Места"
    @State private var items: [FItem] = []
    @State private var loading = false
    @State private var error: String?
    @State private var picked: FItem?
    @State private var moving: FItem?
    @State private var renaming: FItem?
    @State private var newName = ""
    @State private var trashing: FItem?
    @State private var making = false
    @State private var shared: URL?
    @State private var preview: URL?
    @State private var query = ""
    @State private var pickingPhotos = false
    @State private var pickingFile = false
    @State private var photos: [PhotosPickerItem] = []
    @State private var sending: String?

    private var found: [FItem] {
        query.isEmpty ? items : items.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if !dir.isEmpty {
                    Button { Task { await open(up) } } label: { Image(systemName: "chevron.left").font(.body.weight(.semibold)) }
                        .frame(width: 34, height: 34).pGlass(12, interactive: true)
                }
                Text(title).font(.headline).foregroundStyle(Color.pText).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if loading { ProgressView().controlSize(.small) }
                if !dir.isEmpty {
                    Menu {
                        Button { pickingPhotos = true } label: { Label("Фото или видео", systemImage: "photo") }
                        Button { pickingFile = true } label: { Label("Файл", systemImage: "doc") }
                    } label: { Image(systemName: "square.and.arrow.up").frame(width: 34, height: 34) }
                        .pGlass(12, interactive: true)
                        .disabled(sending != nil)
                        .accessibilityLabel("Загрузить с телефона в эту папку")
                    Button { newName = ""; making = true } label: { Image(systemName: "folder.badge.plus") }
                        .frame(width: 34, height: 34).pGlass(12, interactive: true)
                }
            }
            .padding(.horizontal, 14)

            if let error { Text(error).font(.footnote).foregroundStyle(Color.pCoral).padding(.horizontal, 14).lineLimit(2) }

            if let sending {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Отправляю: \(sending)").font(.footnote).foregroundStyle(Color.pFog).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
            }

            if items.count > 6 {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Color.pDim)
                    TextField("Найти в этой папке", text: $query)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().foregroundStyle(Color.pText)
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.pDim) }
                    }
                }
                .font(.subheadline)
                .padding(.horizontal, 12).padding(.vertical, 9)
                .pGlass(14)
                .padding(.horizontal, 14)
            }

            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(found) { f in
                        Button { if f.dir { Task { await open(f.path) } } else { picked = f } } label: { row(f) }
                            .buttonStyle(GlassPress())
                            .contextMenu { if !dir.isEmpty { menu(f) } }
                            .confirmationDialog(f.name, isPresented: Binding(get: { picked?.path == f.path }, set: { if !$0 { picked = nil } }), titleVisibility: .visible) {
                                menu(f)
                            }
                            .confirmationDialog("Убрать «\(f.name)» в Корзину на компе?", isPresented: Binding(get: { trashing?.path == f.path }, set: { if !$0 { trashing = nil } }), titleVisibility: .visible) {
                                Button("В корзину", role: .destructive) { Task { await act(["a": "trash", "p": f.path]) } }
                            }
                    }
                    if found.isEmpty && !loading { Text(query.isEmpty ? "Пусто" : "Не нашлось").font(.footnote).foregroundStyle(Color.pDim).padding(.top, 30) }
                }
                .padding(.horizontal, 14).padding(.bottom, moving == nil ? 16 : 80)
            }

            if let m = moving {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.right.doc.on.clipboard").foregroundStyle(Color.pBlue)
                    Text(m.name).font(.subheadline).foregroundStyle(Color.pText).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button("Отмена") { moving = nil }.font(.subheadline).foregroundStyle(Color.pFog)
                    Button("Сюда") { Task { await act(["a": "move", "p": m.path, "to": dir]); moving = nil } }
                        .font(.subheadline.weight(.bold)).disabled(dir.isEmpty)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
                .pGlass(18, tint: .pBlue)
                .padding(.horizontal, 14).padding(.bottom, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: moving)
        .task { if items.isEmpty { await open("") } }
        .alert("Новое имя", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Имя", text: $newName)
            Button("Отмена", role: .cancel) {}
            Button("Готово") { if let r = renaming { Task { await act(["a": "rename", "p": r.path, "name": newName]) } } }
        }
        .alert("Новая папка", isPresented: $making) {
            TextField("Название", text: $newName)
            Button("Отмена", role: .cancel) {}
            Button("Создать") { Task { await act(["a": "mkdir", "to": dir, "name": newName]) } }
        }
        .quickLookPreview($preview)
        .photosPicker(isPresented: $pickingPhotos, selection: $photos, maxSelectionCount: 10, matching: .any(of: [.images, .videos]))
        .onChange(of: photos) { _, picked in Task { await sendPhotos(picked) } }
        .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await sendFiles(urls) } }
        }
        .sheet(item: Binding(get: { shared.map { SharedFile(url: $0) } }, set: { shared = $0?.url })) { s in ShareSheet(url: s.url) }
    }

    @ViewBuilder private func menu(_ f: FItem) -> some View {
        if !f.dir { Button { Task { await download(f, look: true) } } label: { Label("Посмотреть", systemImage: "eye") } }
        Button { Task { await act(["a": "open", "p": f.path]) } } label: { Label("Открыть на компе", systemImage: "desktopcomputer") }
        if !f.dir { Button { Task { await download(f) } } label: { Label("Скачать на телефон", systemImage: "square.and.arrow.down") } }
        Button { newName = f.name; renaming = f } label: { Label("Переименовать", systemImage: "pencil") }
        Button { moving = f } label: { Label("Переместить", systemImage: "folder") }
        Button(role: .destructive) { trashing = f } label: { Label("В корзину", systemImage: "trash") }
    }

    private func row(_ f: FItem) -> some View {
        HStack(spacing: 12) {
            Image(systemName: f.dir ? "folder.fill" : icon(f.name))
                .font(.title3).foregroundStyle(f.dir ? Color.pBlue : Color.pFog).frame(width: 28)
            Text(f.name).font(.subheadline).foregroundStyle(Color.pText).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 6)
            if f.dir { Image(systemName: "chevron.right").font(.caption.weight(.bold)).foregroundStyle(Color.pDim) }
            else { Text(size(f.mb)).font(.caption.monospacedDigit()).foregroundStyle(Color.pDim).lineLimit(1).fixedSize() }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pGlass(14)
        .contentShape(RoundedRectangle(cornerRadius: 14))
    }

    private func icon(_ n: String) -> String {
        switch (n as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "heic", "webp", "gif": "photo"
        case "mp4", "mov", "mkv", "avi", "webm": "film"
        case "mp3", "wav", "m4a", "ogg", "flac": "waveform"
        case "pdf": "doc.richtext"
        case "zip", "rar", "7z": "doc.zipper"
        case "txt", "md", "docx", "doc": "doc.text"
        case "exe", "msi", "bat": "app.badge"
        default: "doc"
        }
    }

    private func size(_ mb: Double) -> String {
        mb >= 1024 ? String(format: "%.1f ГБ", mb / 1024) : mb >= 1 ? String(format: "%.1f МБ", mb) : "\(max(1, Int(mb * 1024))) КБ"
    }

    private func open(_ path: String) async {
        if path != dir { query = "" }
        if store.demo {
            dir = #"C:\Users\demo\Downloads"#; up = ""; title = "Загрузки"
            items = Demo.files.map { FItem(name: $0.0, path: $0.0, dir: $0.1, mb: $0.2) }
            return
        }
        loading = true
        defer { loading = false }
        do {
            let q = path.addingPercentEncoding(withAllowedCharacters: .pultSafe) ?? ""
            let d = try await store.api.json("/api/ls?dir=" + q)
            dir = d["dir"] as? String ?? ""
            up = d["up"] as? String ?? ""
            if dir.isEmpty {
                title = "Места"
                items = ((d["roots"] as? [[String: Any]]) ?? []).map { FItem(name: $0["name"] as? String ?? "", path: $0["path"] as? String ?? "", dir: true, mb: 0) }
            } else {
                title = (dir as NSString).lastPathComponent
                let ds = ((d["dirs"] as? [[String: Any]]) ?? []).map { FItem(name: $0["name"] as? String ?? "", path: $0["path"] as? String ?? "", dir: true, mb: 0) }
                let fs = ((d["files"] as? [[String: Any]]) ?? []).map { FItem(name: $0["name"] as? String ?? "", path: $0["path"] as? String ?? "", dir: false, mb: $0["mb"] as? Double ?? 0) }
                items = ds + fs
            }
            error = nil
        } catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func act(_ body: [String: Any]) async {
        do {
            _ = try await store.api.post("/api/fs", body) as PCOK
            error = nil
            await open(dir)
        } catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func sendPhotos(_ picked: [PhotosPickerItem]) async {
        guard !picked.isEmpty else { return }
        photos = []
        let to = dir
        let stamp = Int(Date().timeIntervalSince1970)
        var failed: String?
        for (i, it) in picked.enumerated() {
            let ext = it.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            let name = "iPhone_\(stamp)_\(i + 1).\(ext)"
            sending = name
            if let data = try? await it.loadTransferable(type: Data.self) {
                failed = await put(data, name, to) ?? failed
            } else { failed = "Не получилось взять фото из галереи" }
        }
        sending = nil
        await open(dir)
        if let failed { error = failed }
    }

    private func sendFiles(_ urls: [URL]) async {
        let to = dir
        var failed: String?
        for u in urls {
            sending = u.lastPathComponent
            let access = u.startAccessingSecurityScopedResource()
            let data = try? Data(contentsOf: u, options: .mappedIfSafe)
            if let data { failed = await put(data, u.lastPathComponent, to) ?? failed }
            else { failed = "Не получилось прочитать файл" }
            if access { u.stopAccessingSecurityScopedResource() }
        }
        sending = nil
        await open(dir)
        if let failed { error = failed }
    }

    /// Файл уезжает на комп и перекладывается в папку. Возвращает текст ошибки, если не вышло.
    private func put(_ data: Data, _ name: String, _ to: String) async -> String? {
        if store.demo { return nil }
        if data.count > 300 * 1024 * 1024 { return "«\(name)» больше 300 МБ — так не отправить" }
        do {
            let tmp = try await store.api.upload(data, name: name)
            _ = try await store.api.post("/api/fs", ["a": "put", "p": tmp, "to": to, "name": name]) as PCOK
            return nil
        } catch { return (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func download(_ f: FItem, look: Bool = false) async {
        loading = true
        defer { loading = false }
        do {
            let q = f.path.addingPercentEncoding(withAllowedCharacters: .pultSafe) ?? ""
            let d = try await store.api.data("/api/oldfile?p=" + q)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(f.name)
            try d.write(to: url, options: .atomic)
            if look { preview = url } else { shared = url }
        } catch { self.error = (error as? APIError)?.message ?? "Не скачалось" }
    }
}

private struct SharedFile: Identifiable { let url: URL; var id: String { url.path } }

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: Питание

private struct PowerPane: View {
    @Environment(Store.self) private var store
    @State private var ask: String?
    @AppStorage("powerUntil") private var until: Double = 0
    @State private var done: String?
    @State private var error: String?

    @Environment(\.dynamicTypeSize) private var typeSize
    private var cols: [GridItem] { Array(repeating: GridItem(.flexible(), spacing: 10), count: typeSize.isAccessibilitySize ? 1 : 2) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TimelineView(.periodic(from: .now, by: 1)) { t in
                    if until > t.date.timeIntervalSince1970 {
                        HStack(spacing: 10) {
                            Image(systemName: "timer").foregroundStyle(Color.pAmber)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Компьютер скоро выключится").font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                                Text(Date(timeIntervalSince1970: until), style: .timer).font(.caption.monospacedDigit()).foregroundStyle(Color.pDim)
                            }
                            Spacer(minLength: 4)
                            Button("Отменить") { Task { await power("cancel") } }
                                .font(.subheadline.weight(.bold)).buttonStyle(.borderedProminent).tint(Color.pAmber)
                        }
                        .padding(14).pGlass(16, tint: .pAmber)
                    }
                }
                section("Питание")
                LazyVGrid(columns: cols, spacing: 10) {
                    tile("lock.fill", "Заблокировать", "lock")
                    tile("moon.fill", "Сон", "sleep")
                    tile("arrow.clockwise", "Перезагрузить", "restart", danger: true)
                    tile("power", "Выключить", "off", danger: true)
                }
                section("Звук и музыка")
                LazyVGrid(columns: cols, spacing: 10) {
                    tile("speaker.wave.1.fill", "Тише", "vol-")
                    tile("speaker.wave.3.fill", "Громче", "vol+")
                    tile("speaker.slash.fill", "Без звука", "mute")
                    tile("playpause.fill", "Пауза / играть", "play")
                    tile("backward.fill", "Прошлый трек", "prev")
                    tile("forward.fill", "Следующий трек", "next")
                }
                if let done { Text(done).font(.footnote).foregroundStyle(Color.pMint) }
                if let error { Text(error).font(.footnote).foregroundStyle(Color.pCoral) }
            }
            .padding(.horizontal, 14).padding(.bottom, 20)
        }
    }

    private func section(_ t: String) -> some View {
        Text(t.uppercased()).font(.caption2.weight(.bold).monospaced()).foregroundStyle(Color.pDim).padding(.top, 4)
    }

    private func tile(_ icon: String, _ t: String, _ a: String, danger: Bool = false) -> some View {
        Button { if danger { ask = a } else { Task { await power(a) } } } label: {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: icon).font(.title3).foregroundStyle(danger ? Color.pCoral : Color.pText)
                Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText).lineLimit(2).minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 84, alignment: .topLeading)
            .pGlass(18, interactive: true)
        }
        .buttonStyle(GlassPress())
        .confirmationDialog(a == "off" ? "Выключить компьютер через минуту?" : "Перезагрузить компьютер через минуту?",
                            isPresented: Binding(get: { ask == a }, set: { if !$0 { ask = nil } }), titleVisibility: .visible) {
            Button(a == "off" ? "Выключить" : "Перезагрузить", role: .destructive) { Task { await power(a) } }
        } message: { Text("Пульт и все чаты на компе остановятся. Отменить можно в течение минуты.") }
    }

    private func power(_ a: String) async {
        do {
            let r = try await store.api.post("/api/power", ["a": a]) as PCOK
            if a == "cancel" { until = 0 } else if r.pending == true { until = Date().timeIntervalSince1970 + 60 }
            done = ["lock": "Заблокирован", "sleep": "Уходит в сон", "cancel": "Отменено", "off": "Выключится через минуту",
                    "restart": "Перезагрузится через минуту"][a]
            error = nil
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        } catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
    }
}

// MARK: - Права чата: управление компом

struct ChatAccessView: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let chatID: String
    @State private var full = false
    @State private var mail = false
    @State private var send = false
    @State private var accounts: [String] = []
    @State private var newAcc = ""
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                toggle("cursorarrow.rays", "Полное управление", "Claude сам нажимает, печатает и открывает программы на компе. Видно плашку «Claude работает за компьютером».", $full, "full")
                toggle("envelope.badge", "Вход по почте", "Сам берёт коды входа из твоей почты.", $mail, "mail")
                toggle("paperplane", "Отправка сообщений", "По твоей просьбе сам отправит письмо или сообщение в Telegram, WhatsApp. Текст, который пишет сам, сначала покажет.", $send, "send")
                accountsBox
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "hand.raised.fill").foregroundStyle(Color.pAmber)
                    Text("Оплату, удаление, сообщения от твоего имени и пароли — всегда спросит. Остановить: «Стоп» в чате или мышь в левый верхний угол экрана.")
                        .font(.footnote).foregroundStyle(Color.pFog).fixedSize(horizontal: false, vertical: true)
                }
                .padding(14).pGlass(16)
                if let error { Text(error).font(.footnote).foregroundStyle(Color.pCoral) }
            }
            .padding(14)
          }
            .background { GlassBackdrop(animated: false) }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Доступ к компьютеру")
            .navigationBarTitleDisplayMode(.inline)
            .task { await load() }
    }

    private func toggle(_ icon: String, _ t: String, _ d: String, _ v: Binding<Bool>, _ key: String) -> some View {
        Toggle(isOn: Binding(get: { v.wrappedValue }, set: { n in v.wrappedValue = n; Task { await save(key, n) } })) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon).font(.title3).foregroundStyle(v.wrappedValue ? Color.pMint : Color.pFog).frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text(t).font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                    Text(d).font(.caption).foregroundStyle(Color.pDim).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(Color.pMint).disabled(!loaded)
        .padding(14).pGlass(16)
    }

    /// Аккаунты, в которые чат может заходить сам (через сохранённые в Chrome пароли и коды из почты).
    private var accountsBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "person.badge.key").font(.title3).foregroundStyle(accounts.isEmpty ? Color.pFog : Color.pMint).frame(width: 28)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Вход в аккаунты").font(.subheadline.weight(.semibold)).foregroundStyle(Color.pText)
                    Text("Сам заходит в эти сервисы: пароль из Chrome, «Войти через Google», код из почты. Пароль сам не набирает, капчу зовёт тебя.")
                        .font(.caption).foregroundStyle(Color.pDim).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(accounts, id: \.self) { a in
                HStack {
                    Text(a).font(.subheadline).foregroundStyle(Color.pText)
                    Spacer()
                    Button { accounts.removeAll { $0 == a }; Task { await save("accounts", false) } } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Color.pDim)
                    }
                    .accessibilityLabel("Убрать " + a)
                }
                .padding(.leading, 40)
            }
            HStack(spacing: 8) {
                TextField("Gmail, Telegram, TikTok…", text: $newAcc)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onSubmit(addAcc)
                    .padding(.horizontal, 12).padding(.vertical, 8).pGlassCapsule()
                Button("Добавить", action: addAcc).font(.footnote.weight(.semibold))
                    .disabled(newAcc.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.leading, 40)
        }
        .disabled(!loaded)
        .padding(14).pGlass(16)
    }

    private func addAcc() {
        let a = newAcc.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty, !accounts.contains(a), accounts.count < 20 else { return }
        accounts.append(String(a.prefix(60))); newAcc = ""
        Task { await save("accounts", true) }
    }

    private func load() async {
        if store.demo { full = true; loaded = true; return }
        do {
            let d = try await store.api.json("/api/prefs?chat=" + chatID)
            let p = d["prefs"] as? [String: Any] ?? [:]
            full = p["full"] as? Bool ?? false
            mail = p["mail"] as? Bool ?? false
            send = p["send"] as? Bool ?? false
            accounts = p["accounts"] as? [String] ?? []
            loaded = true
        } catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func save(_ key: String, _ v: Bool) async {
        do { _ = try await store.api.post("/api/prefs", ["chat": chatID, "prefs": ["full": full, "mail": mail, "send": send, "accounts": accounts]]) as PCOK; error = nil }
        catch {
            switch key { case "full": full = !v; case "mail": mail = !v; case "send": send = !v; default: break }
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}
