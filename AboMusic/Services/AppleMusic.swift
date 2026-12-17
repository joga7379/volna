import Foundation
import MediaPlayer
import StoreKit

// MARK: - Каталог Apple Music (открытый поиск iTunes, без ключей)

struct AppleMusicClient {
    var country = "ru"

    private func track(from d: [String: Any]) -> Track? {
        guard let id = JSON.string(d["trackId"]) ?? JSON.string(d["id"]),
              let title = JSON.string(d["trackName"]) ?? JSON.string(d["name"]) else { return nil }
        if let kind = JSON.string(d["kind"]), kind != "song", kind != "songs" { return nil }
        let art = (JSON.string(d["artworkUrl100"]) ?? "")
            .replacingOccurrences(of: "100x100", with: "600x600")
        let genre = JSON.string(d["primaryGenreName"]) ?? ((d["genres"] as? [[String: Any]])?.first.flatMap { JSON.string($0["name"]) })
        return Track(id: Track.makeID(.appleMusic, id), source: .appleMusic, sourceID: id, title: title,
                     artist: JSON.string(d["artistName"]) ?? "",
                     album: JSON.string(d["collectionName"]),
                     duration: (JSON.double(d["trackTimeMillis"]) ?? 0) / 1000,
                     artworkURL: URL(string: art), streamURL: nil, downloadAllowed: false,
                     genre: genre, mood: nil, bpm: nil, localFileName: nil)
    }

    func search(_ term: String, limit: Int = 40) async throws -> [Track] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: "\(limit)")
        ]
        let obj = try await JSON.fetch(c.url!)
        let results = (obj as? [String: Any])?["results"] as? [[String: Any]] ?? []
        return results.compactMap(track)
    }

    private func chartRaw(_ cc: String, limit: Int) async throws -> [[String: Any]] {
        let url = URL(string: "https://rss.applemarketingtools.com/api/v2/\(cc)/music/most-played/\(limit)/songs.json")!
        let obj = try await JSON.fetch(url)
        return ((obj as? [String: Any])?["feed"] as? [String: Any])?["results"] as? [[String: Any]] ?? []
    }

    /// Чарт самых прослушиваемых песен страны (ru — Россия, us — США, gb — Великобритания).
    func chart(_ cc: String, limit: Int = 50) async throws -> [Track] {
        try await chartRaw(cc, limit: limit).compactMap(track)
    }

    /// Новинки: песни из чартов, вышедшие за последние `days` дней, самые свежие сверху.
    func newReleases(countries: [String] = ["ru", "us"], days: Int = 60) async -> [Track] {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"
        let border = Date().addingTimeInterval(-Double(days) * 86400)
        var dated: [(Date, Track)] = []
        var seen = Set<String>()
        for cc in countries {
            guard let raw = try? await chartRaw(cc, limit: 100) else { continue }
            for d in raw {
                guard let s = JSON.string(d["releaseDate"]), let date = df.date(from: String(s.prefix(10))),
                      date >= border, let t = track(from: d), seen.insert(t.id).inserted else { continue }
                dated.append((date, t))
            }
        }
        return dated.sorted { $0.0 > $1.0 }.map(\.1)
    }
}

// MARK: - Воспроизведение через системный плеер iOS по подписке пользователя

/// Полные треки Apple Music играет системный плеер (applicationQueuePlayer):
/// нужен только доступ к медиатеке и подписка, ключи и MusicKit-настройки сертификата не требуются.
@MainActor
final class AppleMusicEngine {
    static let shared = AppleMusicEngine()

    private let mp = MPMusicPlayerController.applicationQueuePlayer
    private var started = false
    private var currentID: String?
    private(set) var active = false

    var onEnded: (@MainActor () -> Void)?
    var onChange: (@MainActor () -> Void)?
    var onError: (@MainActor (String) -> Void)?

    private init() {
        mp.beginGeneratingPlaybackNotifications()
        let nc = NotificationCenter.default
        nc.addObserver(forName: .MPMusicPlayerControllerPlaybackStateDidChange, object: mp, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stateChanged() }
        }
        nc.addObserver(forName: .MPMusicPlayerControllerNowPlayingItemDidChange, object: mp, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stateChanged() }
        }
    }

    var isPlaying: Bool { active && mp.playbackState == .playing }
    var time: TimeInterval {
        let t = mp.currentPlaybackTime
        return t.isFinite && t >= 0 ? t : 0
    }
    var duration: TimeInterval { mp.nowPlayingItem?.playbackDuration ?? 0 }

    /// Запрос доступа и проверка подписки. Возвращает текст ошибки или nil.
    static func authorize() async -> String? {
        let status: SKCloudServiceAuthorizationStatus = await withCheckedContinuation { c in
            SKCloudServiceController.requestAuthorization { c.resume(returning: $0) }
        }
        guard status == .authorized else {
            return "Нет доступа к Apple Music. Разреши его: Настройки iOS → АбоМьюзик → Медиа и Apple Music."
        }
        let caps: SKCloudServiceCapability = await withCheckedContinuation { c in
            SKCloudServiceController().requestCapabilities { caps, _ in c.resume(returning: caps) }
        }
        guard caps.contains(.musicCatalogPlayback) else {
            return "Для полных треков нужна активная подписка Apple Music на этом iPhone."
        }
        return nil
    }

    func play(storeID: String) {
        active = true
        started = false
        currentID = storeID
        mp.setQueue(with: [storeID])
        mp.prepareToPlay { [weak self] error in
            let msg = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.currentID == storeID else { return }
                if let msg {
                    self.onError?("Apple Music: \(msg)")
                } else {
                    self.mp.play()
                }
            }
        }
    }

    func pause() { if active { mp.pause() } }
    func resume() { if active { mp.play() } }

    func seek(to t: TimeInterval) {
        guard active else { return }
        mp.currentPlaybackTime = t
    }

    func stop() {
        guard active else { return }
        active = false
        currentID = nil
        mp.stop()
    }

    /// Проверка окончания трека (вызывается и по уведомлениям, и по таймеру плеера).
    func checkEnded() {
        guard active, started else { return }
        let d = duration
        let ended = mp.playbackState == .stopped
            || mp.nowPlayingItem == nil
            || (mp.playbackState == .paused && d > 0 && time >= d - 1.0)
        if ended {
            started = false
            onEnded?()
        }
    }

    private func stateChanged() {
        guard active else { return }
        if mp.playbackState == .playing { started = true }
        onChange?()
        checkEnded()
    }
}
