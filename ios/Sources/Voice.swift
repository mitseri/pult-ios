import AVFoundation
import Speech
import SwiftUI

// Голосовые как в мессенджере: держишь кнопку — пишет, отпустил — готово,
// остаётся отправить. В чате видно само голосовое и расшифровку под ним.

struct VoiceNote: Codable, Identifiable, Equatable {
    var id: String
    var text: String
    var seconds: Double
    var levels: [Double]          // громкость для «волны», 0…1

    var url: URL { VoiceStore.dir.appendingPathComponent(id + ".m4a") }
}

/// Отправленные голосовые лежат только на телефоне: по тексту сообщения находим запись.
@Observable
final class VoiceStore {
    static let shared = VoiceStore()
    static let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private let key = "voiceNotes"
    private(set) var items: [VoiceNote]

    private init() {
        items = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([VoiceNote].self, from: $0) } ?? []
    }

    func add(_ note: VoiceNote) {
        items.removeAll { $0.id == note.id }
        items.append(note)
        while items.count > 200 { delete(items.removeFirst()) }
        if let d = try? JSONEncoder().encode(items) { UserDefaults.standard.set(d, forKey: key) }
    }

    func delete(_ note: VoiceNote) { try? FileManager.default.removeItem(at: note.url) }

    func match(_ text: String) -> VoiceNote? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return items.last { $0.text == t }
    }
}

@Observable
final class VoiceRecorder {
    var on = false
    var seconds: Double = 0
    var levels: [Double] = []
    private var rec: AVAudioRecorder?
    private var timer: Timer?
    private var id = ""

    /// nil — пишем; иначе текст для пользователя.
    func start() -> String? {
        switch AVAudioApplication.shared.recordPermission {
        case .undetermined:
            AVAudioApplication.requestRecordPermission { _ in }
            return "Разреши микрофон и зажми кнопку ещё раз."
        case .denied:
            return "Нет доступа к микрофону. Включи его в Настройках iPhone → Пульт."
        default: break
        }
        let s = AVAudioSession.sharedInstance()
        do {
            VoicePlayer.shared.stop()
            try s.setCategory(.record, mode: .default)
            try s.setAllowHapticsAndSystemSoundsDuringRecording(true)
            try s.setActive(true)
            id = UUID().uuidString
            let url = VoiceStore.dir.appendingPathComponent(id + ".m4a")
            rec = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000,
                                                           AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 16000])
            rec?.isMeteringEnabled = true
            // 16 кбит/с: 4 минуты ≈ 480 КБ, с запасом влезает в один кадр моста (1 МиБ после base64).
            guard rec?.record(forDuration: 240) == true else { return "Микрофон не включился." }
            on = true
            seconds = 0
            levels = []
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                guard let self, let r = self.rec, r.isRecording else { return }
                r.updateMeters()
                self.seconds = r.currentTime
                self.levels.append(max(0.06, min(1, Double(r.averagePower(forChannel: 0) + 50) / 50)))
            }
            return nil
        } catch {
            return "Микрофон: " + error.localizedDescription
        }
    }

    /// Остановить. Возвращает запись без расшифровки; слишком короткая или отменённая — nil.
    func stop(keep: Bool) -> VoiceNote? {
        guard on else { return nil }
        let length = max(seconds, rec?.currentTime ?? 0)
        rec?.stop()
        rec = nil
        timer?.invalidate()
        timer = nil
        on = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let note = VoiceNote(id: id, text: "", seconds: length, levels: Self.squeeze(levels, to: 32))
        guard keep, length >= 0.7 else {
            VoiceStore.shared.delete(note)
            return nil
        }
        return note
    }

    static func squeeze(_ a: [Double], to n: Int) -> [Double] {
        guard !a.isEmpty else { return Array(repeating: 0.1, count: n) }
        return (0..<n).map { i in
            let from = i * a.count / n
            let to = max(from + 1, (i + 1) * a.count / n)
            return a[from..<min(to, a.count)].max() ?? 0.1
        }
    }
}

/// Расшифровка прямо на телефоне. nil — не вышло, тогда распознаёт компьютер.
enum Transcriber {
    // nonisolated: Apple зовёт эти замыкания не из главного потока.
    nonisolated static func recognize(_ url: URL) async -> String? {
        let status = await withCheckedContinuation { (c: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
        }
        let locale = Locale(identifier: Locale.preferredLanguages.first ?? "ru-RU")
        guard status == .authorized,
              let r = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "ru-RU")),
              r.isAvailable else { return nil }
        let req = SFSpeechURLRecognitionRequest(url: url)
        req.shouldReportPartialResults = false
        req.addsPunctuation = true
        // Без распознавания на самом телефоне у Apple лимит около минуты.
        if r.supportsOnDeviceRecognition { req.requiresOnDeviceRecognition = true }
        let said: String? = await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            var done = false
            _ = r.recognitionTask(with: req) { result, error in
                if done { return }
                if let result, result.isFinal {
                    done = true
                    c.resume(returning: result.bestTranscription.formattedString)
                } else if error != nil {
                    done = true
                    c.resume(returning: nil)
                }
            }
        }
        withExtendedLifetime(r) {}
        let t = said?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? nil : t
    }
}

@Observable
final class VoicePlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = VoicePlayer()
    private(set) var playing: String?
    private var player: AVAudioPlayer?

    func toggle(_ note: VoiceNote) {
        if playing == note.id { stop(); return }
        stop()
        try? AVAudioSession.sharedInstance().setCategory(.playback)
        try? AVAudioSession.sharedInstance().setActive(true)
        guard let p = try? AVAudioPlayer(contentsOf: note.url) else { return }
        p.delegate = self
        player = p
        playing = note.id
        p.play()
    }

    func stop() {
        player?.stop()
        player = nil
        playing = nil
    }

    func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) { stop() }
}

/// Кнопка «играть», волна и длительность.
struct VoiceWave: View {
    let note: VoiceNote
    let color: Color

    var body: some View {
        HStack(spacing: 10) {
            Button { VoicePlayer.shared.toggle(note) } label: {
                Image(systemName: VoicePlayer.shared.playing == note.id ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 34))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(VoicePlayer.shared.playing == note.id ? "Пауза" : "Прослушать")
            HStack(alignment: .center, spacing: 2) {
                ForEach(Array(note.levels.enumerated()), id: \.offset) { _, v in
                    Capsule().frame(width: 2.5, height: max(3, v * 22))
                }
            }
            .frame(height: 24)
            .accessibilityHidden(true)
            Text(Self.clock(note.seconds)).font(.caption.monospacedDigit())
        }
        .foregroundStyle(color)
    }

    static func clock(_ s: Double) -> String { String(format: "%d:%02d", Int(s) / 60, Int(s) % 60) }
}

/// Голосовое в ленте: волна, под ней расшифровка.
struct VoiceBubble: View {
    let note: VoiceNote

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            VoiceWave(note: note, color: .pMeText)
            Text(note.text).textSelection(.enabled).foregroundStyle(Color.pMeText)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background { RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.pMe) }
    }
}
