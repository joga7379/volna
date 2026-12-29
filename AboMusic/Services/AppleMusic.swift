import Foundation
import MediaPlayer
import StoreKit

// MARK: - Каталог Apple Music (открытый поиск iTunes, без ключей)

/// Альбом Apple Music (в том числе аудиокниги и аудиоспектакли, изданные альбомами).
struct AMAlbum: Hashable, Identifiable {
    let id: String
    let title: String
    let artist: String
    let artworkURL: URL?
    let genre: String?
}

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

    /// Поиск альбомов. Для аудиокниг ищем по словам «аудиокнига», «аудиоспектакль» и т.п.
    func searchAlbums(_ term: String, limit: Int = 30) async throws -> [AMAlbum] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "album"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: "\(limit)")
        ]
        let obj = try await JSON.fetch(c.url!)
        let results = (obj as? [String: Any])?["results"] as? [[String: Any]] ?? []
        return results.compactMap { d in
            guard let id = JSON.string(d["collectionId"]), let title = JSON.string(d["collectionName"]) else { return nil }
            let art = (JSON.string(d["artworkUrl100"]) ?? "").replacingOccurrences(of: "100x100", with: "600x600")
            return AMAlbum(id: id, title: title, artist: JSON.string(d["artistName"]) ?? "",
                           artworkURL: URL(string: art), genre: JSON.string(d["primaryGenreName"]))
        }
    }

    /// Треки (главы) альбома по порядку.
    func albumTracks(_ album: AMAlbum) async throws -> [Track] {
        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
        c.queryItems = [
            URLQueryItem(name: "id", value: album.id),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: "200")
        ]
        let obj = try await JSON.fetch(c.url!)
        let results = (obj as? [String: Any])?["results"] as? [[String: Any]] ?? []
        let songs = results.filter { (JSON.string($0["wrapperType"]) ?? "") == "track" }
        let sorted = songs.sorted {
            let d0 = Int(JSON.double($0["discNumber"]) ?? 1), d1 = Int(JSON.double($1["discNumber"]) ?? 1)
            if d0 != d1 { return d0 < d1 }
            return (JSON.double($0["trackNumber"]) ?? 0) < (JSON.double($1["trackNumber"]) ?? 0)
        }
        return sorted.compactMap(track)
    }

    /// Данные каталога по номерам треков, пачками по 150.
    func details(ids: [String]) async -> [String: Track] {
        let groups = stride(from: 0, to: ids.count, by: 150).map { Array(ids[$0..<min($0 + 150, ids.count)]) }
        var out: [String: Track] = [:]
        await withTaskGroup(of: [Track].self) { g in
            for part in groups {
                g.addTask {
                    var c = URLComponents(string: "https://itunes.apple.com/lookup")!
                    c.queryItems = [URLQueryItem(name: "id", value: part.joined(separator: ",")),
                                    URLQueryItem(name: "country", value: country)]
                    let obj = try? await JSON.fetch(c.url!)
                    let results = (obj as? [String: Any])?["results"] as? [[String: Any]] ?? []
                    return results.compactMap(track)
                }
            }
            for await list in g { for t in list { out[t.sourceID] = t } }
        }
        return out
    }

    /// Русские аудиокниги и спектакли в каталоге Apple Music.
    func audiobookShelf() async -> [AMAlbum] {
        var out: [AMAlbum] = []
        var seen = Set<String>()
        for term in ["аудиокнига", "аудиоспектакль", "радиоспектакль", "читает автор"] {
            for a in (try? await searchAlbums(term, limit: 25)) ?? [] where seen.insert(a.id).inserted { out.append(a) }
        }
        return out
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
/// Системе отдаём сразу всю идущую подряд цепочку треков Apple Music — тогда они
/// переключаются и при заблокированном экране, когда приложение спит.
@MainActor
final class AppleMusicEngine {
    static let shared = AppleMusicEngine()

    private let mp = MPMusicPlayerController.applicationQueuePlayer
    private var started = false
    private var prepared = false
    private var token = 0
    private var lastIndex = 0
    private var lastTime: TimeInterval = 0
    private var lastDuration: TimeInterval = 0
    /// sourceID треков, отданных системному плееру.
    private(set) var run: [String] = []
    private(set) var active = false

    var onEnded: (@MainActor () -> Void)?
    var onChange: (@MainActor () -> Void)?
    var onError: (@MainActor (String) -> Void)?
    /// Система сама перешла на другой трек цепочки: (sourceID, сдвиг).
    var onAdvance: (@MainActor (String, Int) -> Void)?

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

    var isPlaying: Bool { active && prepared && mp.playbackState == .playing }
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

    func play(_ ids: [String], startAt: TimeInterval = 0, repeatOne: Bool = false) {
        guard let first = ids.first else { return }
        active = true
        started = false
        prepared = false
        token += 1
        let mine = token
        run = ids
        lastIndex = 0
        lastTime = 0
        lastDuration = 0
        if let pid = AMLibraryID.persistentID(first) {
            // Трек есть только в личной медиатеке (загружен с компьютера): каталожного номера у него нет.
            guard let item = AMLibrary.item(persistentID: pid) else {
                onError?("Apple Music: трек не найден в медиатеке")
                return
            }
            run = [first]
            mp.setQueue(with: MPMediaItemCollection(items: [item]))
        } else {
            mp.setQueue(with: ids)
        }
        mp.shuffleMode = .off
        mp.repeatMode = repeatOne ? .one : .none
        mp.prepareToPlay { [weak self] error in
            let msg = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.active, self.token == mine else { return }
                if let msg {
                    self.onError?("Apple Music: \(msg)")
                } else {
                    self.prepared = true
                    if startAt > 1 { self.mp.currentPlaybackTime = startAt }
                    self.mp.play()
                }
            }
        }
    }

    func setRepeatOne(_ on: Bool) { if active { mp.repeatMode = on ? .one : .none } }

    func pause() { if active { mp.pause() } }
    func resume() { if active { mp.play() } }

    func seek(to t: TimeInterval) {
        guard active else { return }
        mp.currentPlaybackTime = t
        lastTime = t
    }

    func stop() {
        guard active else { return }
        active = false
        prepared = false
        started = false
        token += 1
        run = []
        mp.stop()
    }

    /// Проверка перехода и окончания (вызывается и по уведомлениям, и по таймеру плеера).
    func checkEnded() {
        guard active, prepared, started else { return }
        let idx = AMQueueLogic.position(storeID: mp.nowPlayingItem?.playbackStoreID, reported: mp.indexOfNowPlayingItem,
                                        run: run, lastIndex: lastIndex)
        let t = time, d = duration
        let snap = AMQueueLogic.Snapshot(
            stopped: mp.playbackState == .stopped, paused: mp.playbackState == .paused,
            hasItem: mp.nowPlayingItem != nil, index: idx, time: t, duration: d)
        switch AMQueueLogic.step(snap, lastIndex: lastIndex, lastTime: lastTime, lastDuration: lastDuration, runCount: run.count) {
        case .ended:
            started = false
            onEnded?()
        case .moved(let to):
            let delta = to - lastIndex
            lastIndex = to
            lastTime = t
            lastDuration = d
            if run.indices.contains(to) { onAdvance?(run[to], delta) }
        case .none:
            lastTime = t
            if d > 0 { lastDuration = d }
        }
    }

    private func stateChanged() {
        guard active, prepared else { return }
        if mp.playbackState == .playing { started = true }
        checkEnded()
        guard active else { return }
        onChange?()
    }
}

/// Чистая логика переходов — отдельно, чтобы её можно было проверить тестами.
enum AMQueueLogic {
    struct Snapshot {
        var stopped: Bool
        var paused: Bool
        var hasItem: Bool
        var index: Int?
        var time: TimeInterval
        var duration: TimeInterval
    }

    /// Где система находится в цепочке. Номеру трека верим больше, чем позиции:
    /// недоступные в стране треки система выбрасывает, и позиции съезжают.
    static func position(storeID: String?, reported: Int, run: [String], lastIndex: Int) -> Int? {
        if let id = storeID, !id.isEmpty, id != "0" {
            if run.indices.contains(lastIndex), run[lastIndex] == id { return lastIndex }
            if let i = run.indices.first(where: { $0 > lastIndex && run[$0] == id }) { return i }
            if let i = run.indices.last(where: { $0 < lastIndex && run[$0] == id }) { return i }
        }
        return run.indices.contains(reported) ? reported : nil
    }

    enum Step: Equatable { case none, ended, moved(Int) }

    static func step(_ s: Snapshot, lastIndex: Int, lastTime: TimeInterval, lastDuration: TimeInterval, runCount: Int) -> Step {
        if s.stopped || !s.hasItem { return .ended }
        let isLast = lastIndex >= runCount - 1
        let wasNearEnd = lastDuration > 0 && lastTime >= lastDuration - 3
        // Цепочка доиграла: система встаёт на паузу и отматывает в начало.
        if s.paused, isLast {
            if (s.index ?? lastIndex) == lastIndex, s.duration > 0, s.time >= s.duration - 1 { return .ended }
            if wasNearEnd, s.time < 1 { return .ended }
        }
        if let i = s.index, i != lastIndex, i >= 0, i < runCount { return .moved(i) }
        return .none
    }

    /// Подряд идущие треки Apple Music, начиная с текущего.
    static func run(queue: [Track], from index: Int, limit: Int = 100) -> [String] {
        guard queue.indices.contains(index), queue[index].source == .appleMusic else { return [] }
        if AMLibraryID.persistentID(queue[index].sourceID) != nil { return [queue[index].sourceID] }
        return queue[index...].prefix(limit)
            .prefix { $0.source == .appleMusic && AMLibraryID.persistentID($0.sourceID) == nil }
            .map(\.sourceID)
    }

    /// Куда встать в нашей очереди после перехода системы. nil — очередь успели поменять, нужен перезапуск.
    static func target(queue: [Track], index: Int, movedTo id: String, delta: Int) -> Int? {
        let i = index + delta
        guard queue.indices.contains(i), queue[i].source == .appleMusic, queue[i].sourceID == id else { return nil }
        return i
    }
}

/// Идентификаторы треков, которых нет в каталоге: «lib-<persistentID>».
enum AMLibraryID {
    static func make(_ pid: UInt64) -> String { "lib-\(pid)" }
    static func persistentID(_ sourceID: String) -> UInt64? {
        guard sourceID.hasPrefix("lib-") else { return nil }
        return UInt64(sourceID.dropFirst(4))
    }
}

/// Плейлист из медиатеки Apple Music. id 0 — все песни медиатеки.
struct AMPlaylist: Hashable, Identifiable {
    let id: UInt64
    let name: String
    let count: Int
}

/// Личная медиатека Apple Music пользователя.
enum AMLibrary {
    static let maxTracks = 1500

    static var allowed: Bool { MPMediaLibrary.authorizationStatus() == .authorized }

    /// Плейлисты пользователя (без папок и пустых).
    static func playlists() async -> [AMPlaylist] {
        guard allowed else { return [] }
        return await Task.detached(priority: .userInitiated) {
            var out: [AMPlaylist] = []
            let all = MPMediaQuery.songs().items?.count ?? 0
            if all > 0 { out.append(AMPlaylist(id: 0, name: "Вся медиатека", count: min(all, maxTracks))) }
            for c in MPMediaQuery.playlists().collections ?? [] {
                guard let p = c as? MPMediaPlaylist, p.count > 0 else { continue }
                if (p.value(forProperty: "isFolder") as? Bool) == true { continue }
                out.append(AMPlaylist(id: p.persistentID, name: p.name ?? "Плейлист", count: min(p.count, maxTracks)))
            }
            return out
        }.value
    }

    /// Треки плейлиста; обложки и жанры добираются из каталога.
    static func tracks(of playlist: AMPlaylist) async -> [Track] {
        guard allowed else { return [] }
        let base: [Track] = await Task.detached(priority: .userInitiated) {
            let items: [MPMediaItem]
            if playlist.id == 0 {
                items = (MPMediaQuery.songs().items ?? []).sorted { $0.dateAdded > $1.dateAdded }
            } else {
                let q = MPMediaQuery.playlists()
                q.addFilterPredicate(MPMediaPropertyPredicate(value: NSNumber(value: playlist.id), forProperty: MPMediaPlaylistPropertyPersistentID))
                items = q.collections?.first?.items ?? []
            }
            var seen = Set<String>()
            return items.prefix(maxTracks).compactMap(track).filter { seen.insert($0.id).inserted }
        }.value
        let ids = base.map(\.sourceID).filter { AMLibraryID.persistentID($0) == nil }
        let info = await Catalog.appleMusic.details(ids: Array(ids.prefix(900)))
        return base.map { t in
            guard let d = info[t.sourceID] else { return t }
            var x = t
            x.artworkURL = d.artworkURL
            x.genre = t.genre ?? d.genre
            return x
        }
    }

    private static func track(_ i: MPMediaItem) -> Track? {
        guard let title = i.title, !title.isEmpty else { return nil }
        let store = i.playbackStoreID
        let id = store.isEmpty || store == "0" ? AMLibraryID.make(i.persistentID) : store
        return Track(id: Track.makeID(.appleMusic, id), source: .appleMusic, sourceID: id, title: title,
                     artist: i.artist ?? i.albumArtist ?? "", album: i.albumTitle, duration: i.playbackDuration,
                     artworkURL: nil, streamURL: nil, downloadAllowed: false,
                     genre: i.genre, mood: nil, bpm: nil, localFileName: nil)
    }

    static func item(persistentID: UInt64) -> MPMediaItem? {
        guard MPMediaLibrary.authorizationStatus() == .authorized else { return nil }
        let q = MPMediaQuery.songs()
        q.addFilterPredicate(MPMediaPropertyPredicate(value: NSNumber(value: persistentID), forProperty: MPMediaItemPropertyPersistentID))
        return q.items?.first
    }
}
