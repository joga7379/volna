import Foundation
import AVFoundation
import MediaPlayer
import UIKit
import CoreMedia
import AudioToolbox

/// Время воспроизведения отдельно от плеера: оно меняется дважды в секунду,
/// и на него подписаны только полоса прогресса и таймеры — остальной интерфейс не перерисовывается.
@MainActor
final class PlaybackProgress: ObservableObject {
    @Published var currentTime: TimeInterval = 0
    @Published var duration: TimeInterval = 0
}

@MainActor
final class Player: ObservableObject {
    static let shared = Player()

    enum RepeatMode: String { case off, all, one }

    @Published private(set) var queue: [Track] = []
    @Published private(set) var index: Int = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    let progress = PlaybackProgress()
    private(set) var currentTime: TimeInterval = 0 {
        didSet { if progress.currentTime != currentTime { progress.currentTime = currentTime } }
    }
    private(set) var duration: TimeInterval = 0 {
        didSet { if progress.duration != duration { progress.duration = duration } }
    }
    @Published var shuffle = false
    @Published var repeatMode: RepeatMode = .off
    @Published var error: String?
    /// Что сейчас играет: id подборки/плейлиста (для кнопки Play на её экране).
    @Published private(set) var contextID: String?
    /// Качество текущего потока: кодек и битрейт («MP3 · 320 кбит/с», «Lossless · FLAC 44,1 кГц»).
    @Published private(set) var quality: String?
    private var qualityTask: Task<Void, Never>?
    /// Скорость для подкастов и книг.
    @Published var spokenRate: Float = 1.0 {
        didSet { applyRate() }
    }

    private var loadedTrack: Track?
    private var pendingSeek: Double?
    private var lastSavedAt: TimeInterval = 0

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: [Track] { queue.indices.contains(index + 1) ? Array(queue[(index + 1)...]) : [] }

    private let player = AVPlayer()
    /// Apple Music играет системный плеер; пока он активен, AVPlayer молчит.
    private let am = AppleMusicEngine.shared
    private var usingAM = false
    private var amTimer: Timer?
    private var timeObserver: Any?
    private var itemObservers: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private var artworkTask: Task<Void, Never>?
    private var autoplayTask: Task<Void, Never>?

    private init() {
        configureSession()
        configureRemoteCommands()
        am.onEnded = { [weak self] in self?.next(userInitiated: false) }
        am.onChange = { [weak self] in self?.syncAM() }
        am.onError = { [weak self] msg in
            guard let self else { return }
            self.error = msg
            self.isBuffering = false
        }
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
                if abs(self.currentTime - self.lastSavedAt) > 10 { self.persistPosition() }
            }
        }
        itemObservers.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in
                guard let self, !self.usingAM else { return }
                self.isPlaying = status == .playing
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate
                self.updateNowPlaying()
            }
        })
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                if type == .ended, let optRaw,
                   AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume) {
                    self?.player.play()
                }
            }
        }
    }

    private func configureSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, policy: .longFormAudio)
        try? s.setActive(true)
    }

    // MARK: Управление

    /// Запустить список с указанного трека.
    func play(_ tracks: [Track], startAt start: Int = 0, context: String? = nil) {
        let tracks = Library.shared.visible(tracks)
        guard !tracks.isEmpty else { return }
        contextID = context
        var list = tracks
        var startIndex = min(max(start, 0), tracks.count - 1)
        if shuffle {
            let first = list.remove(at: startIndex)
            list.shuffle()
            list.insert(first, at: 0)
            startIndex = 0
        }
        queue = list
        index = startIndex
        loadCurrent(autoplay: true)
    }

    func play(_ track: Track) {
        Library.shared.unhide(track)
        play([track])
    }

    /// Скрыть текущий трек («Не показывать») и сразу перейти к следующему.
    func hideCurrent() {
        guard let t = current else { return }
        Library.shared.hide(t)
        queue.remove(at: index)
        if queue.isEmpty {
            stopAMIfNeeded()
            player.replaceCurrentItem(with: nil)
            index = 0
            updateNowPlaying()
            return
        }
        if index >= queue.count {
            // Скрыли последний трек очереди: дописываем похожие или останавливаемся.
            index = queue.count - 1
            pause()
            if AppSettings.shared.autoplaySimilar {
                extendWithSimilar(seed: t, thenAdvance: true)
            } else {
                loadCurrent(autoplay: false)
            }
            return
        }
        loadCurrent(autoplay: true)
    }

    /// Запустить готовую станцию (первый трек — затравка).
    func playStation(_ tracks: [Track], context: String) {
        let wasShuffle = shuffle
        shuffle = false
        play(tracks, context: context)
        shuffle = wasShuffle
    }

    func playNext(_ t: Track) {
        if queue.isEmpty { play(t); return }
        queue.insert(t, at: index + 1)
    }

    func enqueue(_ tracks: [Track]) {
        if queue.isEmpty { play(tracks); return }
        queue.append(contentsOf: tracks)
    }

    func removeFromQueue(at offsets: IndexSet) {
        // offsets относятся к upNext
        let absolute = IndexSet(offsets.map { $0 + index + 1 })
        queue.remove(atOffsets: absolute)
    }

    func moveInQueue(from: IndexSet, to: Int) {
        var next = upNext
        next.move(fromOffsets: from, toOffset: to)
        queue = Array(queue[...index]) + next
    }

    func clearUpNext() {
        guard !queue.isEmpty else { return }
        queue = Array(queue[...index])
    }

    func jump(toUpNext offset: Int) {
        let i = index + 1 + offset
        guard queue.indices.contains(i) else { return }
        index = i
        loadCurrent(autoplay: true)
    }

    func togglePlay() {
        if usingAM {
            if isPlaying { am.pause() } else { am.resume() }
            return
        }
        if player.currentItem == nil, current != nil { loadCurrent(autoplay: true); return }
        isPlaying ? player.pause() : player.play()
    }

    func pause() {
        if usingAM { am.pause(); return }
        player.pause()
        persistPosition()
    }

    // MARK: Apple Music

    private func syncAM() {
        guard usingAM else { return }
        isPlaying = am.isPlaying
        if am.isPlaying { isBuffering = false }
        currentTime = am.time
        if am.duration > 0 { duration = am.duration }
    }

    private func startAM(_ track: Track) {
        player.pause()
        player.replaceCurrentItem(with: nil)
        usingAM = true
        isBuffering = true
        amTimer?.invalidate()
        amTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.usingAM else { return }
                self.syncAM()
                self.am.checkEnded()
            }
        }
        let id = track.sourceID
        Task {
            if let err = await AppleMusicEngine.authorize() {
                self.error = err
                self.isBuffering = false
                return
            }
            guard self.current?.id == track.id else { return }
            self.am.play(storeID: id)
        }
    }

    private func stopAMIfNeeded() {
        guard usingAM else { return }
        usingAM = false
        amTimer?.invalidate()
        amTimer = nil
        am.stop()
    }

    private func persistPosition() {
        guard let t = loadedTrack, t.isSpoken, currentTime > 0 else { return }
        lastSavedAt = currentTime
        Library.shared.savePosition(currentTime, for: t, duration: duration)
    }

    private func applyRate() {
        let r: Float = (current?.isSpoken ?? false) ? spokenRate : 1.0
        player.defaultRate = r
        if isPlaying { player.rate = r }
    }

    func cycleSpokenRate() {
        let steps: [Float] = [1.0, 1.25, 1.5, 1.75, 2.0, 0.8]
        let i = steps.firstIndex(of: spokenRate) ?? 0
        spokenRate = steps[(i + 1) % steps.count]
    }
    func resume() {
        guard current != nil else { return }
        if usingAM { am.resume() } else { player.play() }
    }

    func next(userInitiated: Bool = true) {
        if !userInitiated, repeatMode == .one {
            if usingAM, let t = current { startAM(t); return }
            seek(to: 0); player.play(); return
        }
        if index + 1 < queue.count {
            index += 1
            loadCurrent(autoplay: true)
        } else if repeatMode == .all, !queue.isEmpty {
            index = 0
            loadCurrent(autoplay: true)
        } else if AppSettings.shared.autoplaySimilar, let seed = current {
            extendWithSimilar(seed: seed, thenAdvance: true)
        } else {
            pause()
            seek(to: 0)
        }
    }

    func previous() {
        if currentTime > 3 || index == 0 { seek(to: 0); return }
        index -= 1
        loadCurrent(autoplay: true)
    }

    func seek(to seconds: TimeInterval) {
        if usingAM {
            am.seek(to: seconds)
            currentTime = seconds
            return
        }
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = seconds
        updateNowPlaying()
    }

    func skip(by seconds: TimeInterval) {
        let target = max(0, min(currentTime + seconds, max(duration - 1, 0)))
        seek(to: target)
    }

    func cycleRepeat() {
        switch repeatMode {
        case .off: repeatMode = .all
        case .all: repeatMode = .one
        case .one: repeatMode = .off
        }
    }

    /// Дописать в конец очереди похожие треки («радио»).
    func extendWithSimilar(seed: Track, thenAdvance: Bool = false) {
        autoplayTask?.cancel()
        autoplayTask = Task {
            let existing = Set(queue.map(\.id))
            let more = await Catalog.similar(to: seed).filter { !existing.contains($0.id) && !Library.shared.isHidden($0) }.prefix(15)
            guard !Task.isCancelled else { return }
            if more.isEmpty {
                if thenAdvance { pause(); seek(to: 0) }
                return
            }
            queue.append(contentsOf: more)
            if thenAdvance { index += 1; loadCurrent(autoplay: true) }
        }
    }

    // MARK: Загрузка трека

    private func loadCurrent(autoplay: Bool) {
        guard let raw = current else { return }
        let track = Library.shared.resolved(raw)
        if track.source == .appleMusic {
            persistPosition()
            error = nil
            currentTime = 0
            duration = track.duration
            loadedTrack = track
            qualityTask?.cancel()
            // Apple Music по умолчанию стримит AAC 256 кбит/с; Lossless — если включён в настройках Музыки.
            quality = "AAC · Apple Music"
            startAM(track)
            Library.shared.markPlayed(track)
            if AppSettings.shared.autoplaySimilar, repeatMode == .off, index == queue.count - 1 {
                extendWithSimilar(seed: track)
            }
            return
        }
        stopAMIfNeeded()
        let url: URL
        if let file = Library.shared.fileURL(for: track) {
            url = file
        } else if let remote = track.streamURL {
            url = remote
        } else {
            error = "Файл «\(track.title)» не найден"
            return
        }
        persistPosition()
        qualityTask?.cancel()
        quality = track.quality
        error = nil
        currentTime = 0
        lastSavedAt = 0
        duration = track.duration
        loadedTrack = track
        let resume = track.isSpoken ? Library.shared.position(for: track) : 0
        pendingSeek = resume > 15 ? resume : nil
        let headers = AppSettings.shared.audiusHeaders
        let item: AVPlayerItem
        if track.source == .audius, !url.isFileURL, !headers.isEmpty {
            // Ключ Audius нужен и для потока.
            item = AVPlayerItem(asset: AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers]))
        } else {
            item = AVPlayerItem(url: url)
        }
        item.preferredForwardBufferDuration = 30
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.next(userInitiated: false) }
        }
        let statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            let failed = it.status == .failed
            let ready = it.status == .readyToPlay
            let msg = it.error?.localizedDescription
            Task { @MainActor in
                guard let self else { return }
                if ready, let s = self.pendingSeek {
                    self.pendingSeek = nil
                    self.seek(to: s)
                }
                if ready { self.probeQuality(of: it) }
                guard failed else { return }
                self.error = "Не удалось воспроизвести: \(msg ?? "ошибка потока")"
                // Пропускаем битый трек, чтобы музыка не останавливалась.
                if self.index + 1 < self.queue.count { self.next() }
            }
        }
        itemObservers = Array(itemObservers.prefix(1)) + [statusObs]
        player.replaceCurrentItem(with: item)
        applyRate()
        if autoplay { player.play() }
        Library.shared.markPlayed(track)
        updateNowPlaying()
        loadArtwork(for: track)

        // Радио: заранее подгружаем похожие, когда в очереди остался последний трек.
        if AppSettings.shared.autoplaySimilar, repeatMode == .off, !track.isSpoken, index == queue.count - 1 {
            extendWithSimilar(seed: track)
        }
    }

    // MARK: Качество

    /// Определяем кодек, частоту и битрейт по реальному потоку.
    private func probeQuality(of item: AVPlayerItem) {
        let fallback = current?.quality
        qualityTask?.cancel()
        qualityTask = Task {
            let asset = item.asset
            guard let tr = try? await asset.loadTracks(withMediaType: .audio).first else {
                if self.quality == nil { self.quality = fallback ?? Self.accessLogQuality(item) }
                return
            }
            let rate = (try? await tr.load(.estimatedDataRate)) ?? 0
            let fmts = (try? await tr.load(.formatDescriptions)) ?? []
            guard !Task.isCancelled else { return }
            var codec = ""
            var sampleRate: Double = 0
            var bits: UInt32 = 0
            if let f = fmts.first {
                let sub = CMFormatDescriptionGetMediaSubType(f)
                codec = Self.codecName(sub)
                if let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee {
                    sampleRate = asbd.mSampleRate
                    bits = asbd.mBitsPerChannel
                }
            }
            let lossless = ["FLAC", "ALAC", "WAV", "AIFF"].contains(codec)
            var parts: [String] = []
            if lossless {
                parts.append("Lossless")
                var spec = codec
                if bits > 0 { spec += " \(bits) бит" }
                if sampleRate > 0 { spec += " / " + Self.khz(sampleRate) }
                parts.append(spec)
            } else {
                if !codec.isEmpty { parts.append(codec) }
                let kbps = Int((rate / 1000).rounded())
                if kbps > 0 { parts.append("\(kbps) кбит/с") }
                else if sampleRate > 0 { parts.append(Self.khz(sampleRate)) }
            }
            let text = parts.joined(separator: " · ")
            self.quality = text.isEmpty ? (fallback ?? Self.accessLogQuality(item)) : text
        }
    }

    private static func khz(_ hz: Double) -> String {
        let k = hz / 1000
        return k == k.rounded() ? "\(Int(k)) кГц" : String(format: "%.1f кГц", k).replacingOccurrences(of: ".", with: ",")
    }

    private static func accessLogQuality(_ item: AVPlayerItem) -> String? {
        guard let e = item.accessLog()?.events.last else { return nil }
        let b = e.indicatedBitrate > 0 ? e.indicatedBitrate : e.observedBitrate
        return b > 0 ? "\(Int(b / 1000)) кбит/с" : nil
    }

    private static func codecName(_ t: FourCharCode) -> String {
        switch t {
        case kAudioFormatMPEGLayer3: return "MP3"
        case kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEG4AAC_LD: return "AAC"
        case kAudioFormatFLAC: return "FLAC"
        case kAudioFormatAppleLossless: return "ALAC"
        case kAudioFormatLinearPCM: return "WAV"
        case kAudioFormatOpus: return "Opus"
        default: return ""
        }
    }

    // MARK: Экран блокировки и пульт

    private var artwork: MPMediaItemArtwork?

    private func loadArtwork(for track: Track) {
        artwork = nil
        artworkTask?.cancel()
        guard let url = track.artworkURL else { return }
        artworkTask = Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data), !Task.isCancelled else { return }
            artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
            updateNowPlaying()
        }
    }

    private func updateNowPlaying() {
        // Для Apple Music экран блокировки ведёт системный плеер.
        if usingAM { return }
        guard let t = current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: t.title,
            MPMediaItemPropertyArtist: t.artist,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
        ]
        if let album = t.album { info[MPMediaItemPropertyAlbumTitle] = album }
        if t.isLive {
            info[MPNowPlayingInfoPropertyIsLiveStream] = true
            info[MPMediaItemPropertyPlaybackDuration] = nil
        }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func configureRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }; return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }; return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlay() }; return .success
        }
        c.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.next() }; return .success
        }
        c.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.previous() }; return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            MainActor.assumeIsolated { self?.seek(to: e.positionTime) }
            return .success
        }
    }
}
