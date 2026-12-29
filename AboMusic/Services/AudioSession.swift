import AVFoundation

/// Режимы аудиосессии. Для Apple Music сессия «смешиваемая»: она не перебивает системный плеер.
@MainActor
enum AudioSessionMode {
    static func usePlayer(activate: Bool) {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, policy: .longFormAudio)
        if activate { try? s.setActive(true) }
    }

    static func useAppleMusic() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? s.setActive(true)
    }

    static func useMicrophone() throws {
        let s = AVAudioSession.sharedInstance()
        try s.setCategory(.playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetooth])
        try s.setActive(true)
    }

    /// Отпускаем микрофон, чтобы система могла вернуть звук плееру.
    static func releaseMicrophone() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Тишина на фоне, пока играет Apple Music. Музыку играет система, и без этого iOS усыпляет
/// приложение: не срабатывают таймер сна, статистика и переход к трекам других источников.
@MainActor
final class KeepAlive {
    static let shared = KeepAlive()
    private var player: AVAudioPlayer?

    func start() {
        if player == nil {
            player = try? AVAudioPlayer(data: Self.silence())
            player?.numberOfLoops = -1
            player?.volume = 0
        }
        if player?.isPlaying == false { player?.play() }
    }

    func stop() { player?.pause() }

    /// Секунда тишины в формате WAV (8 кГц, моно, 16 бит).
    static func silence() -> Data { WAV.make(samples: [Int16](repeating: 0, count: 8000), rate: 8000) }
}

enum WAV {
    static func make(samples: [Int16], rate: UInt32) -> Data {
        var d = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        d.append(contentsOf: Array("RIFF".utf8)); u32(36 + bytes); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(bytes)
        samples.withUnsafeBytes { d.append(contentsOf: $0) }
        return d
    }
}
