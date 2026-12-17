import Foundation
import AVFoundation
import MediaPlayer
import UIKit

@MainActor
final class Player: ObservableObject {
    static let shared = Player()

    enum RepeatMode: String { case off, all, one }

    @Published private(set) var queue: [Track] = []
    @Published private(set) var index: Int = 0
    @Published private(set) var isPlaying = false
    @Published private(set) var isBuffering = false
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var duration: TimeInterval = 0
    @Published var shuffle = false
    @Published var repeatMode: RepeatMode = .off
    @Published var error: String?

    var current: Track? { queue.indices.contains(index) ? queue[index] : nil }
    var upNext: [Track] { queue.indices.contains(index + 1) ? Array(queue[(index + 1)...]) : [] }

    private let player = AVPlayer()
    private var timeObserver: Any?
    private var itemObservers: [NSKeyValueObservation] = []
    private var endObserver: NSObjectProtocol?
    private var artworkTask: Task<Void, Never>?
    private var autoplayTask: Task<Void, Never>?

    private init() {
        configureSession()
        configureRemoteCommands()
        player.automaticallyWaitsToMinimizeStalling = true
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.currentTime = time.seconds.isFinite ? time.seconds : 0
                if let d = self.player.currentItem?.duration.seconds, d.isFinite, d > 0 { self.duration = d }
            }
        }
        itemObservers.append(player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            let status = p.timeControlStatus
            Task { @MainActor in
                self?.isPlaying = status == .playing
                self?.isBuffering = status == .waitingToPlayAtSpecifiedRate
                self?.updateNowPlaying()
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
    func play(_ tracks: [Track], startAt start: Int = 0) {
        guard !tracks.isEmpty else { return }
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

    func play(_ track: Track) { play([track]) }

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
        if player.currentItem == nil, current != nil { loadCurrent(autoplay: true); return }
        isPlaying ? player.pause() : player.play()
    }

    func pause() { player.pause() }
    func resume() { if current != nil { player.play() } }

    func next(userInitiated: Bool = true) {
        if !userInitiated, repeatMode == .one {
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
            player.pause()
            seek(to: 0)
        }
    }

    func previous() {
        if currentTime > 3 || index == 0 { seek(to: 0); return }
        index -= 1
        loadCurrent(autoplay: true)
    }

    func seek(to seconds: TimeInterval) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        currentTime = seconds
        updateNowPlaying()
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
            let more = await Catalog.similar(to: seed).filter { !existing.contains($0.id) }.prefix(15)
            guard !Task.isCancelled else { return }
            if more.isEmpty {
                if thenAdvance { player.pause(); seek(to: 0) }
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
        let url: URL
        if let file = Library.shared.fileURL(for: track) {
            url = file
        } else if let remote = track.streamURL {
            url = remote
        } else {
            error = "Файл «\(track.title)» не найден"
            return
        }
        error = nil
        currentTime = 0
        duration = track.duration
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 30
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.next(userInitiated: false) }
        }
        let statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            let failed = it.status == .failed
            let msg = it.error?.localizedDescription
            Task { @MainActor in
                guard failed, let self else { return }
                self.error = "Не удалось воспроизвести: \(msg ?? "ошибка потока")"
                // Пропускаем битый трек, чтобы музыка не останавливалась.
                if self.index + 1 < self.queue.count { self.next() }
            }
        }
        itemObservers = Array(itemObservers.prefix(1)) + [statusObs]
        player.replaceCurrentItem(with: item)
        if autoplay { player.play() }
        Library.shared.markPlayed(track)
        updateNowPlaying()
        loadArtwork(for: track)

        // Радио: заранее подгружаем похожие, когда в очереди остался последний трек.
        if AppSettings.shared.autoplaySimilar, repeatMode == .off, index == queue.count - 1 {
            extendWithSimilar(seed: track)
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
