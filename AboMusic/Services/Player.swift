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
    @Published var shuffle = false { didSet { scheduleSave() } }
    @Published var repeatMode: RepeatMode = .off {
        didSet { if usingAM { am.setRepeatOne(repeatMode == .one) }; scheduleSave() }
    }
    @Published var error: String?
    /// Что сейчас играет: id подборки/плейлиста (для кнопки Play на её экране).
    @Published private(set) var contextID: String?
    /// Качество текущего потока: кодек и битрейт («MP3 · 320 кбит/с», «Lossless · FLAC 44,1 кГц»).
    @Published private(set) var quality: String?
    private var qualityTask: Task<Void, Never>?
    /// Скорость для подкастов и книг.
    @Published var spokenRate: Float = 1.0 {
        didSet { applyRate(); scheduleSave() }
    }

    private var loadedTrack: Track?
    private var pendingSeek: Double?
    private var lastSavedAt: TimeInterval = 0

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: [Track] { queue.indices.contains(index + 1) ? Array(queue[(index + 1)...]) : [] }

    private var player = AVPlayer()
    /// Предыдущий трек, который дозвучивает во время плавного перехода.
    private var tail: AVPlayer?
    private var fadeTask: Task<Void, Never>?
    private var fadeIn: Float = 1
    private var fadeOut: Float = 1
    /// Обработчики эквалайзера у загруженных треков.
    private struct EQLink { weak var item: AVPlayerItem?; let kernel: EQKernel }
    private var eqLinks: [EQLink] = []
    /// Apple Music играет системный плеер; пока он активен, AVPlayer молчит.
    private let am = AppleMusicEngine.shared
    private(set) var usingAM = false
    /// Музыка на паузе только из-за голосовой команды — вернём, как отпустим микрофон.
    private var heldForVoice = false
    private var wasPlayingBeforeInterruption = false
    private var amTimer: Timer?
    private var timeObserver: (player: AVPlayer, token: Any)?
    private var itemObservers: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private var artworkTask: Task<Void, Never>?
    private var autoplayTask: Task<Void, Never>?

    private init() {
        configureSession()
        configureRemoteCommands()
        am.onAdvance = { [weak self] id, delta in self?.amMoved(to: id, delta: delta) }
        am.onEnded = { [weak self] in self?.next(userInitiated: false) }
        am.onChange = { [weak self] in self?.syncAM() }
        am.onError = { [weak self] msg in
            guard let self else { return }
            self.error = msg
            self.isBuffering = false
        }
        attachObservers()
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, !self.usingAM,
                      let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                if type == .began {
                    self.wasPlayingBeforeInterruption = self.isPlaying
                } else if self.wasPlayingBeforeInterruption {
                    // Возвращаем только то, что играло до звонка, а не поставленное на паузу вручную.
                    self.wasPlayingBeforeInterruption = false
                    if let optRaw, AVAudioSession.InterruptionOptions(rawValue: optRaw).contains(.shouldResume) {
                        self.resume()
                    }
                }
            }
        }
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.persistPosition(); self?.saveState(); PlayStats.shared.save() }
            }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncAM() }
        }
        restoreState()
    }

    /// Категорию ставим заранее, а включаем сессию только при запуске музыки:
    /// иначе простое открытие приложения глушило бы чужой звук.
    private func configureSession() { AudioSessionMode.usePlayer(activate: false) }

    // MARK: Память: очередь и место в треке переживают перезапуск

    struct SavedState: Codable {
        var queue: [Track]
        var index: Int
        var time: Double
        var contextID: String?
        var shuffle: Bool
        var repeatMode: String
        var rate: Float
    }

    private static let stateURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("player.json")
    private var saveTask: Task<Void, Never>?
    private var restoring = false
    /// С какого места начать трек, который восстановлен, но ещё не загружен.
    private(set) var restoredTime: Double?
    private var needsLoad: Bool { !usingAM && player.currentItem == nil && current != nil }

    func makeState() -> SavedState {
        // Очень длинную очередь храним вокруг текущего трека.
        let from = max(0, index - 50)
        let to = min(queue.count, index + 300)
        let part = queue.isEmpty ? [] : Array(queue[from..<to])
        let time = (current?.isLive ?? true) ? 0 : (restoredTime ?? currentTime)
        return SavedState(queue: part, index: index - from, time: time,
                          contextID: contextID, shuffle: shuffle, repeatMode: repeatMode.rawValue, rate: spokenRate)
    }

    func saveState() {
        saveTask?.cancel()
        saveTask = nil
        guard let data = try? JSONEncoder().encode(makeState()) else { return }
        try? data.write(to: Self.stateURL, options: .atomic)
    }

    private func scheduleSave() {
        guard !restoring else { return }
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            saveState()
        }
    }

    private func restoreState() {
        guard let data = try? Data(contentsOf: Self.stateURL),
              let s = try? JSONDecoder().decode(SavedState.self, from: data) else { return }
        apply(s)
    }

    /// Показываем сохранённый трек на паузе; звук и сеть не трогаем, пока не нажмут Play.
    func apply(_ s: SavedState) {
        guard s.queue.indices.contains(s.index) else { return }
        restoring = true
        defer { restoring = false }
        stopAMIfNeeded()
        endCrossfade()
        player.replaceCurrentItem(with: nil)
        loadedTrack = nil
        queue = s.queue
        index = s.index
        contextID = s.contextID
        shuffle = s.shuffle
        repeatMode = RepeatMode(rawValue: s.repeatMode) ?? .off
        spokenRate = s.rate
        isPlaying = false
        isBuffering = false
        duration = s.queue[s.index].duration
        currentTime = s.time
        restoredTime = s.time
        quality = s.queue[s.index].quality
    }

    // MARK: Наблюдение за AVPlayer

    /// Вешаем наблюдателей на текущий AVPlayer (при плавном переходе он меняется).
    private func attachObservers() {
        if let old = timeObserver { old.player.removeTimeObserver(old.token) }
        let p = player
        p.automaticallyWaitsToMinimizeStalling = true
        let token = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, !self.usingAM, self.player.currentItem != nil else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
                if self.isPlaying, let t = self.current { PlayStats.shared.tick(t) }
                if abs(self.currentTime - self.lastSavedAt) > 10 {
                    self.lastSavedAt = self.currentTime
                    self.persistPosition()
                    self.scheduleSave()
                }
                self.crossfadeIfNeeded()
            }
        }
        timeObserver = (p, token)
        itemObservers = [p.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in
                guard let self, !self.usingAM, p === self.player else { return }
                self.isPlaying = status == .playing
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate
                self.updateNowPlaying()
            }
        }]
    }

    // MARK: Плавный переход

    /// Можно ли свести два трека. Треки одного альбома не сводим: там часто нет пауз по замыслу.
    nonisolated static func canCrossfade(from a: Track, to b: Track, duration: Double, seconds: Double) -> Bool {
        guard seconds > 0, duration > seconds * 3 else { return false }
        for t in [a, b] where t.source == .appleMusic || t.isLive || t.isSpoken { return false }
        if let x = a.album, !x.isEmpty, x == b.album { return false }
        return true
    }

    private func crossfadeIfNeeded() {
        let seconds = Double(AppSettings.shared.crossfade)
        guard seconds > 0, tail == nil, isPlaying, repeatMode != .one, SleepTimer.shared.mode != .endOfTrack, let now = current else { return }
        let left = duration - currentTime
        guard left <= seconds, left > 1 else { return }
        let to = index + 1 < queue.count ? index + 1 : (repeatMode == .all ? 0 : -1)
        guard queue.indices.contains(to), to != index,
              Self.canCrossfade(from: now, to: queue[to], duration: duration, seconds: seconds) else { return }

        persistPosition()
        let old = player
        tail = old
        fadeIn = 0
        fadeOut = 1
        player = AVPlayer()
        player.volume = 0
        attachObservers()
        index = to
        loadCurrent(autoplay: true, crossfading: true)
        fadeTask = Task { [weak self] in
            let begin = Date()
            var heard: Date?
            while let self, !Task.isCancelled {
                let now = Date()
                if heard == nil, self.player.timeControlStatus == .playing { heard = now }
                let out = min(now.timeIntervalSince(begin) / left, 1)
                let up = heard.map { min(now.timeIntervalSince($0) / max(seconds * 0.7, 1), 1) } ?? 0
                // Равная мощность: громкость в середине не проваливается.
                self.fadeOut = Float(cos(out * .pi / 2))
                self.fadeIn = Float(sin(up * .pi / 2))
                self.applyVolume()
                if out >= 1, self.tail != nil { self.dropTail() }
                if out >= 1, up >= 1 { break }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }

    private func dropTail() {
        tail?.pause()
        tail?.replaceCurrentItem(with: nil)
        tail = nil
    }

    private func endCrossfade() {
        fadeTask?.cancel()
        fadeTask = nil
        dropTail()
        fadeIn = 1
        applyVolume()
    }

    private func applyVolume() {
        player.volume = sleepGain * fadeIn
        tail?.volume = sleepGain * fadeOut
    }

    // MARK: Эквалайзер

    func equalizerChanged() {
        let s = AppSettings.shared
        let gains = s.eqEnabled ? s.eqGains : [Double](repeating: 0, count: EQ.frequencies.count)
        for l in eqLinks { l.kernel.set(gains) }
        if let item = player.currentItem, item.status == .readyToPlay { attachEqualizer(item) }
    }

    /// Обработку подключаем, только когда эквалайзер включён: без него звук идёт прежним путём.
    private func attachEqualizer(_ item: AVPlayerItem) {
        let s = AppSettings.shared
        guard s.eqEnabled, !EQ.isFlat(s.eqGains), !eqLinks.contains(where: { $0.item === item }) else { return }
        let kernel = EQKernel()
        kernel.set(s.eqGains)
        eqLinks.removeAll { $0.item == nil }
        eqLinks.append(EQLink(item: item, kernel: kernel))
        Task {
            guard let track = try? await item.asset.loadTracks(withMediaType: .audio).first else { return }
            item.audioMix = EQTap.mix(for: track, kernel: kernel)
        }
    }

    // MARK: Таймер сна

    private var sleepGain: Float = 1

    func setSleepGain(_ g: Float) {
        guard g != sleepGain else { return }
        sleepGain = g
        applyVolume()
        if usingAM || g >= 1 { SystemFade.shared.set(g) }
    }

    // MARK: Голосовая команда

    func beginVoiceHold() {
        guard isPlaying || isBuffering else { return }
        pause()
        KeepAlive.shared.stop()
        heldForVoice = true
    }

    /// Возвращаем обычную сессию и, если музыка играла, продолжаем её.
    func endVoiceHold() {
        AudioSessionMode.releaseMicrophone()
        if usingAM { AudioSessionMode.useAppleMusic() } else { AudioSessionMode.usePlayer(activate: heldForVoice) }
        guard heldForVoice else { return }
        heldForVoice = false
        resume()
    }

    // MARK: Управление

    /// Запустить список с указанного трека.
    func play(_ tracks: [Track], startAt start: Int = 0, context: String? = nil) {
        let tracks = Library.shared.visible(tracks)
        guard !tracks.isEmpty else { return }
        autoplayTask?.cancel()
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
            endCrossfade()
            player.replaceCurrentItem(with: nil)
            index = 0
            isPlaying = false
            updateNowPlaying()
            scheduleSave()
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
        scheduleSave()
    }

    func enqueue(_ tracks: [Track]) {
        if queue.isEmpty { play(tracks); return }
        queue.append(contentsOf: tracks)
        scheduleSave()
    }

    func removeFromQueue(at offsets: IndexSet) {
        // offsets относятся к upNext
        let absolute = IndexSet(offsets.map { $0 + index + 1 })
        queue.remove(atOffsets: absolute)
        scheduleSave()
    }

    func moveInQueue(from: IndexSet, to: Int) {
        var next = upNext
        next.move(fromOffsets: from, toOffset: to)
        queue = Array(queue[...index]) + next
        scheduleSave()
    }

    func clearUpNext() {
        guard !queue.isEmpty else { return }
        queue = Array(queue[...index])
        scheduleSave()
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
        if needsLoad { loadCurrent(autoplay: true, startAt: restoredTime); return }
        if isPlaying { pause() } else { resume() }
    }

    func pause() {
        heldForVoice = false
        defer { scheduleSave() }
        if usingAM { am.pause(); return }
        endCrossfade()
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
        // Пока трек готовится, приложение тоже нельзя усыплять.
        if isPlaying || isBuffering { KeepAlive.shared.start() } else { KeepAlive.shared.stop() }
        if isPlaying, let t = current { PlayStats.shared.tick(t) }
        if abs(currentTime - lastSavedAt) > 10 { lastSavedAt = currentTime; scheduleSave() }
    }

    /// Система сама переключила трек Apple Music (в том числе с экрана блокировки).
    private func amMoved(to id: String, delta: Int) {
        guard usingAM else { return }
        guard let i = AMQueueLogic.target(queue: queue, index: index, movedTo: id, delta: delta) else {
            // Очередь успели поменять — включаем то, что стоит следующим у нас.
            next(userInitiated: false)
            return
        }
        index = i
        let t = queue[i]
        loadedTrack = t
        currentTime = 0
        lastSavedAt = 0
        duration = t.duration
        Library.shared.markPlayed(t)
        scheduleSave()
        if delta > 0, SleepTimer.shared.consumeTrackEnd() { pause(); return }
        if AppSettings.shared.autoplaySimilar, repeatMode == .off, index == queue.count - 1 {
            extendWithSimilar(seed: t)
        }
    }

    private func startAM(_ track: Track, at start: Double = 0) {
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
        AudioSessionMode.useAppleMusic()
        KeepAlive.shared.start()
        Task {
            if let err = await AppleMusicEngine.authorize() {
                guard self.current?.id == track.id, self.usingAM else { return }
                self.error = err
                self.isBuffering = false
                KeepAlive.shared.stop()
                return
            }
            guard self.usingAM, self.current?.id == track.id else { return }
            self.am.play(AMQueueLogic.run(queue: self.queue, from: self.index), startAt: start, repeatOne: self.repeatMode == .one)
        }
    }

    private func stopAMIfNeeded() {
        guard usingAM else { return }
        usingAM = false
        amTimer?.invalidate()
        amTimer = nil
        am.stop()
        KeepAlive.shared.stop()
    }

    private func persistPosition() {
        guard let t = loadedTrack, t.isSpoken, currentTime > 0 else { return }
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
        heldForVoice = false
        if usingAM { am.resume(); return }
        if needsLoad { loadCurrent(autoplay: true, startAt: restoredTime); return }
        AudioSessionMode.usePlayer(activate: true)
        player.play()
    }

    func next(userInitiated: Bool = true) {
        if !userInitiated, SleepTimer.shared.consumeTrackEnd() {
            pause()
            seek(to: 0)
            return
        }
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
        if needsLoad {
            // Трек восстановлен, но не загружен: просто запоминаем новое место.
            restoredTime = seconds
            currentTime = seconds
            scheduleSave()
            return
        }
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
            scheduleSave()
            if thenAdvance { index += 1; loadCurrent(autoplay: true) }
        }
    }

    // MARK: Загрузка трека

    private func loadCurrent(autoplay: Bool, startAt: Double? = nil, crossfading: Bool = false) {
        guard let raw = current else { return }
        if !crossfading { endCrossfade() }
        let track = Library.shared.resolved(raw)
        heldForVoice = false
        restoredTime = nil
        defer { scheduleSave() }
        if track.source == .appleMusic {
            persistPosition()
            error = nil
            currentTime = startAt ?? 0
            lastSavedAt = currentTime
            duration = track.duration
            loadedTrack = track
            qualityTask?.cancel()
            // Apple Music по умолчанию стримит AAC 256 кбит/с; Lossless — если включён в настройках Музыки.
            quality = "AAC · Apple Music"
            guard autoplay else {
                stopAMIfNeeded()
                player.replaceCurrentItem(with: nil)
                loadedTrack = nil
                restoredTime = 0
                isPlaying = false
                return
            }
            startAM(track, at: startAt ?? 0)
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
        // Продолжение после перезапуска точнее сохранённой позиции книги.
        if let startAt, startAt > 1, !track.isLive { pendingSeek = startAt }
        AudioSessionMode.usePlayer(activate: autoplay)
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
                if ready, it === self.player.currentItem {
                    self.probeQuality(of: it)
                    self.attachEqualizer(it)
                }
                guard failed, it === self.player.currentItem else { return }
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
