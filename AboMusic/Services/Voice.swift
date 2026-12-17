import Foundation
import AVFoundation
import Speech

/// Голос: распознавание речи (русский) и озвучка ответов ассистента.
@MainActor
final class Voice: NSObject, ObservableObject {
    static let shared = Voice()

    @Published private(set) var isListening = false
    @Published private(set) var transcript = ""
    @Published var error: String?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "ru-RU"))
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private let synth = AVSpeechSynthesizer()
    private var resumeMusicAfter = false
    private var onFinish: ((String) -> Void)?

    func requestPermissions() async -> Bool {
        let speech = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        let mic = await AVAudioApplication.requestRecordPermission()
        return speech && mic
    }

    /// Начать слушать. По окончании фраза уходит в onFinish.
    func start(onFinish: @escaping (String) -> Void) async {
        guard !isListening else { return }
        guard await requestPermissions() else {
            error = "Разреши микрофон и распознавание речи в Настройках iOS"
            return
        }
        guard let recognizer, recognizer.isAvailable else {
            error = "Распознавание речи сейчас недоступно"
            return
        }
        self.onFinish = onFinish
        transcript = ""
        error = nil

        // Приглушаем музыку на время команды.
        resumeMusicAfter = Player.shared.isPlaying
        Player.shared.pause()
        synth.stopSpeaking(at: .immediate)

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            self.error = "Не удалось включить микрофон"
            restoreSession()
            return
        }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        request = req

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable [weak req] buffer, _ in
            req?.append(buffer)
        }
        engine.prepare()
        do { try engine.start() } catch {
            self.error = "Микрофон занят"
            stop(send: false)
            return
        }
        isListening = true

        task = recognizer.recognitionTask(with: req) { @Sendable [weak self] result, err in
            let text = result?.bestTranscription.formattedString
            let final = result?.isFinal ?? false
            Task { @MainActor in
                guard let self else { return }
                if let text { self.transcript = text }
                if final || err != nil { self.stop(send: true) }
            }
        }
    }

    /// Остановить запись. send = отправить распознанный текст.
    func stop(send: Bool = true) {
        guard isListening || task != nil else { return }
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        isListening = false
        restoreSession()
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let callback = onFinish
        onFinish = nil
        if send, !text.isEmpty {
            callback?(text)
        } else if resumeMusicAfter {
            Player.shared.resume()
        }
        resumeMusicAfter = false
    }

    private func restoreSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? s.setActive(true)
    }

    func speak(_ text: String) {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "ru-RU")
        u.rate = AVSpeechUtteranceDefaultSpeechRate * 1.05
        synth.speak(u)
    }
}
