import Foundation
import AVFoundation
import MediaPlayer
import UIKit

/// Таймер сна: музыка плавно стихает и встаёт на паузу.
@MainActor
final class SleepTimer: ObservableObject {
    static let shared = SleepTimer()

    enum Mode: Equatable { case minutes(Int), endOfTrack }

    @Published private(set) var mode: Mode?
    /// Сколько осталось (nil — пока неизвестно, например длительность трека ещё не пришла).
    @Published private(set) var remaining: TimeInterval?

    private var end = Date()
    private var loop: Task<Void, Never>?

    func start(_ m: Mode) {
        cancel()
        mode = m
        if case .minutes(let n) = m {
            end = Date().addingTimeInterval(Double(n) * 60)
            remaining = Double(n) * 60
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }

    func cancel() {
        loop?.cancel()
        loop = nil
        mode = nil
        remaining = nil
        Player.shared.setSleepGain(1)
    }

    /// Трек закончился сам. true — таймер ждал именно этого, дальше играть не нужно.
    func consumeTrackEnd() -> Bool {
        guard mode == .endOfTrack else { return false }
        cancel()
        return true
    }

    /// Громкость (0...1) за `remaining` секунд до конца: на слух затухание ровное.
    nonisolated static func gain(remaining: TimeInterval, fade: TimeInterval) -> Float {
        guard fade > 0 else { return 1 }
        let x = Float(min(max(remaining / fade, 0), 1))
        return x * x
    }

    private func tick() {
        guard let mode else { return }
        let p = Player.shared
        let left: TimeInterval?
        let fade: TimeInterval
        switch mode {
        case .minutes:
            left = end.timeIntervalSinceNow
            fade = 20
        case .endOfTrack:
            left = p.duration > 0 && p.current?.isLive == false ? max(0, p.duration - p.currentTime) : nil
            fade = 8
        }
        // Публикуем раз в секунду, чтобы не дёргать интерфейс.
        if left.map({ Int($0) }) != remaining.map({ Int($0) }) { remaining = left }
        guard let left else { return }
        if left <= 0.6 {
            if mode == .endOfTrack, !p.isPlaying { return }
            finish()
        } else if p.isPlaying {
            p.setSleepGain(left <= fade ? Self.gain(remaining: left, fade: fade) : 1)
        }
    }

    private func finish() {
        loop?.cancel()
        loop = nil
        mode = nil
        remaining = nil
        let p = Player.shared
        p.setSleepGain(0)
        p.pause()
        p.saveState()
        // Громкость возвращаем уже в тишине.
        Task {
            try? await Task.sleep(for: .seconds(1))
            if mode == nil { p.setSleepGain(1) }
        }
    }
}

/// Затухание для Apple Music. Своей громкости у системного плеера нет, поэтому на последние
/// секунды плавно опускаем громкость телефона, а после паузы возвращаем её на место.
@MainActor
final class SystemFade {
    static let shared = SystemFade()
    private var view: MPVolumeView?
    private var base: Float?
    private var last: Float?
    private var userTouched = false

    private var slider: UISlider? { view?.subviews.compactMap { $0 as? UISlider }.first }

    func set(_ gain: Float) {
        if gain >= 1 { restore(); return }
        if view == nil {
            guard let w = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.windows.first }).first else { return }
            let v = MPVolumeView(frame: CGRect(x: -200, y: -200, width: 100, height: 20))
            v.alpha = 0.01
            v.isUserInteractionEnabled = false
            w.addSubview(v)
            view = v
        }
        guard let slider, !userTouched else { return }
        let now = AVAudioSession.sharedInstance().outputVolume
        if base == nil {
            guard now > 0.01 else { return }
            base = now
        }
        // Громкость поменяли кнопками — дальше не вмешиваемся.
        if let last, abs(now - last) > 0.13 { userTouched = true; return }
        let v = (base ?? now) * gain
        slider.value = v
        slider.sendActions(for: .valueChanged)
        last = v
    }

    private func restore() {
        guard view != nil else { return }
        if let base, !userTouched, let slider {
            slider.value = base
            slider.sendActions(for: .valueChanged)
        }
        view?.removeFromSuperview()
        view = nil
        base = nil
        last = nil
        userTouched = false
    }
}
