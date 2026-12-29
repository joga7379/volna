import Foundation
import AVFoundation

/// Медиатека: избранное, история, плейлисты, офлайн-файлы. Всё хранится в JSON в папке приложения.
@MainActor
final class Library: ObservableObject {
    static let shared = Library()

    struct Playlist: Codable, Identifiable, Hashable {
        var id = UUID()
        var name: String
        var trackIDs: [String]
    }

    private struct Snapshot: Codable {
        var tracks: [String: Track]
        var favorites: [String]
        var recents: [String]
        var playlists: [Playlist]
        var hidden: [String]?
        var positions: [String: Double]?
    }

    /// Все треки, которые хоть раз попали в медиатеку (по id).
    @Published private(set) var tracks: [String: Track] = [:]
    @Published private(set) var favorites: [String] = []
    @Published private(set) var recents: [String] = []
    @Published private(set) var playlists: [Playlist] = []
    /// Треки, которые пользователь скрыл («Не показывать»): не попадают в миксы и радио.
    @Published private(set) var hidden: Set<String> = []
    /// Где остановился в подкастах и аудиокнигах (id → секунды).
    private(set) var positions: [String: Double] = [:]
    /// Прогресс загрузок: id трека → 0...1.
    @Published private(set) var downloads: [String: Double] = [:]
    @Published var lastError: String?

    let musicDir: URL
    private let stateURL: URL

    private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        musicDir = docs.appendingPathComponent("Music", isDirectory: true)
        stateURL = docs.appendingPathComponent("library.json")
        try? FileManager.default.createDirectory(at: musicDir, withIntermediateDirectories: true)
        load()
    }

    // MARK: Списки

    func track(_ id: String) -> Track? { tracks[id] }

    var favoriteTracks: [Track] { favorites.compactMap { tracks[$0] } }
    var recentTracks: [Track] { recents.compactMap { tracks[$0] } }
    var offlineTracks: [Track] {
        tracks.values.filter(\.isOffline).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
    var localTracks: [Track] { offlineTracks.filter { $0.source == .local } }

    func tracks(in playlist: Playlist) -> [Track] { playlist.trackIDs.compactMap { tracks[$0] } }

    /// Подменяет трек из сети сохранённой версией (если она есть).
    func resolved(_ t: Track) -> Track { tracks[t.id]?.isOffline == true ? tracks[t.id]! : t }

    func fileURL(for t: Track) -> URL? {
        guard let name = resolved(t).localFileName else { return nil }
        let url = musicDir.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    // MARK: Изменения

    func remember(_ t: Track) {
        if let existing = tracks[t.id], existing.localFileName != nil, t.localFileName == nil {
            var merged = t
            merged.localFileName = existing.localFileName
            tracks[t.id] = merged
        } else {
            tracks[t.id] = t
        }
    }

    func isFavorite(_ t: Track) -> Bool { favorites.contains(t.id) }

    func toggleFavorite(_ t: Track) {
        remember(t)
        if let i = favorites.firstIndex(of: t.id) { favorites.remove(at: i) } else { favorites.insert(t.id, at: 0) }
        save()
    }

    func markPlayed(_ t: Track) {
        remember(t)
        recents.removeAll { $0 == t.id }
        recents.insert(t.id, at: 0)
        if recents.count > 200 { recents.removeLast(recents.count - 200) }
        save()
    }

    @discardableResult
    func createPlaylist(_ name: String, tracks list: [Track] = []) -> Playlist {
        for t in list { remember(t) }
        let p = Playlist(name: name, trackIDs: list.map(\.id))
        playlists.insert(p, at: 0)
        save()
        return p
    }

    func add(_ t: Track, to playlistID: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        remember(t)
        if !playlists[i].trackIDs.contains(t.id) { playlists[i].trackIDs.append(t.id) }
        save()
    }

    func remove(trackID: String, from playlistID: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].trackIDs.removeAll { $0 == trackID }
        save()
    }

    func deletePlaylist(_ id: UUID) {
        playlists.removeAll { $0.id == id }
        save()
    }

    func renamePlaylist(_ id: UUID, to name: String) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].name = name
        save()
    }

    func movePlaylistTracks(_ id: UUID, from: IndexSet, to: Int) {
        guard let i = playlists.firstIndex(where: { $0.id == id }) else { return }
        playlists[i].trackIDs.move(fromOffsets: from, toOffset: to)
        save()
    }

    func removeTracks(_ ids: Set<String>, from playlistID: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        playlists[i].trackIDs.removeAll { ids.contains($0) }
        save()
    }

    func add(_ list: [Track], to playlistID: UUID) {
        guard let i = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        for t in list {
            remember(t)
            if !playlists[i].trackIDs.contains(t.id) { playlists[i].trackIDs.append(t.id) }
        }
        save()
    }

    func remember(_ list: [Track]) {
        for t in list { remember(t) }
        save()
    }

    // MARK: Позиции прослушивания

    func position(for t: Track) -> Double { positions[t.id] ?? 0 }

    /// Сохраняем позицию; дослушанное (последние 30 секунд) сбрасываем.
    func savePosition(_ seconds: Double, for t: Track, duration: Double) {
        guard t.isSpoken else { return }
        if duration > 0, seconds > duration - 30 { positions[t.id] = nil } else { positions[t.id] = seconds }
        save()
    }

    /// Подкасты и книги, которые начаты, но не дослушаны.
    var inProgress: [Track] {
        recentTracks.filter { $0.isSpoken && (positions[$0.id] ?? 0) > 15 }
    }

    // MARK: Скрытые

    func isHidden(_ t: Track) -> Bool { hidden.contains(t.id) }

    func hide(_ t: Track) {
        hidden.insert(t.id)
        save()
    }

    func unhide(_ t: Track) {
        hidden.remove(t.id)
        save()
    }

    func visible(_ list: [Track]) -> [Track] { list.filter { !hidden.contains($0.id) } }

    // MARK: Вкусы (для миксов и станций)

    /// Жанры по убыванию частоты в избранном (вес 3) и истории (вес 1).
    var topGenres: [String] {
        var score: [String: Int] = [:]
        for t in favoriteTracks where !t.isSpoken && !t.isLive { if let g = t.genre, !g.isEmpty { score[g, default: 0] += 3 } }
        for t in recentTracks.prefix(100) where !t.isSpoken && !t.isLive { if let g = t.genre, !g.isEmpty { score[g, default: 0] += 1 } }
        // При равных очках — по алфавиту, чтобы порядок не прыгал.
        return score.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    struct ArtistSeed: Identifiable {
        let name: String
        let seed: Track
        var id: String { name }
    }

    /// Артисты, которых слушают чаще всего, с примером трека для запуска станции.
    var topArtists: [ArtistSeed] {
        var score: [String: Int] = [:]
        var seed: [String: Track] = [:]
        for t in favoriteTracks where !t.isSpoken && !t.isLive {
            score[t.artist, default: 0] += 3
            if seed[t.artist] == nil { seed[t.artist] = t }
        }
        for t in recentTracks.prefix(100) where !t.isSpoken && !t.isLive {
            score[t.artist, default: 0] += 1
            if seed[t.artist] == nil { seed[t.artist] = t }
        }
        let ranked = score.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { $0.key }
        return ranked.compactMap { name in seed[name].map { ArtistSeed(name: name, seed: $0) } }
    }

    // MARK: Офлайн

    func download(_ t: Track) {
        guard t.source != .local, !resolved(t).isOffline, downloads[t.id] == nil else { return }
        guard t.downloadAllowed, let remote = t.streamURL else {
            lastError = "Автор «\(t.title)» не разрешил скачивание"
            return
        }
        remember(t)
        downloads[t.id] = 0
        Task {
            do {
                var req = URLRequest(url: remote)
                if t.source == .audius {
                    for (k, v) in AppSettings.shared.audiusHeaders { req.setValue(v, forHTTPHeaderField: k) }
                }
                let id = t.id
                let (tmp, resp) = try await Downloader.shared.download(req, key: id) { p in
                    Task { @MainActor in
                        if Library.shared.downloads[id] != nil { Library.shared.downloads[id] = p }
                    }
                }
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    try? FileManager.default.removeItem(at: tmp)
                    throw APIError.badResponse(http.statusCode)
                }
                let ext = Self.fileExtension(for: resp)
                let name = Downloader.fileName(source: t.source.rawValue, id: t.sourceID, ext: ext)
                let dest = musicDir.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: tmp, to: dest)
                var saved = tracks[t.id] ?? t
                saved.localFileName = name
                tracks[t.id] = saved
                downloads[t.id] = nil
                save()
            } catch {
                downloads[t.id] = nil
                if (error as? URLError)?.code == .cancelled { return }
                lastError = "Не удалось скачать «\(t.title)»: \(error.localizedDescription)"
            }
        }
    }

    func cancelDownload(_ t: Track) { Downloader.shared.cancel(t.id) }

    func removeDownload(_ t: Track) {
        guard var saved = tracks[t.id], let name = saved.localFileName else { return }
        try? FileManager.default.removeItem(at: musicDir.appendingPathComponent(name))
        if saved.source == .local {
            tracks[t.id] = nil
            favorites.removeAll { $0 == t.id }
            recents.removeAll { $0 == t.id }
            for i in playlists.indices { playlists[i].trackIDs.removeAll { $0 == t.id } }
        } else {
            saved.localFileName = nil
            tracks[t.id] = saved
        }
        save()
    }

    var offlineBytes: Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: musicDir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Импорт своих файлов (из «Файлов», iCloud Drive, AirDrop).
    func importFiles(_ urls: [URL]) async {
        for src in urls {
            let scoped = src.startAccessingSecurityScopedResource()
            defer { if scoped { src.stopAccessingSecurityScopedResource() } }
            let uid = UUID().uuidString
            let ext = src.pathExtension.isEmpty ? "mp3" : src.pathExtension.lowercased()
            let name = "local-\(uid).\(ext)"
            let dest = musicDir.appendingPathComponent(name)
            do {
                try FileManager.default.copyItem(at: src, to: dest)
            } catch {
                lastError = "Не удалось импортировать \(src.lastPathComponent)"
                continue
            }
            let meta = await Self.readMetadata(dest)
            let t = Track(
                id: Track.makeID(.local, uid),
                source: .local,
                sourceID: uid,
                title: meta.title ?? src.deletingPathExtension().lastPathComponent,
                artist: meta.artist ?? "Мои файлы",
                album: meta.album,
                duration: meta.duration,
                artworkURL: nil,
                streamURL: nil,
                downloadAllowed: false,
                genre: nil,
                mood: nil,
                bpm: nil,
                localFileName: name
            )
            tracks[t.id] = t
        }
        save()
    }

    private static func readMetadata(_ url: URL) async -> (title: String?, artist: String?, album: String?, duration: TimeInterval) {
        let asset = AVURLAsset(url: url)
        var title: String?, artist: String?, album: String?
        var duration: TimeInterval = 0
        if let d = try? await asset.load(.duration) { duration = d.seconds.isFinite ? d.seconds : 0 }
        if let items = try? await asset.load(.commonMetadata) {
            for item in items {
                guard let key = item.commonKey, let value = try? await item.load(.stringValue) else { continue }
                switch key {
                case .commonKeyTitle: title = value
                case .commonKeyArtist: artist = value
                case .commonKeyAlbumName: album = value
                default: break
                }
            }
        }
        return (title, artist, album, duration)
    }

    private static func fileExtension(for resp: URLResponse) -> String {
        switch resp.mimeType?.lowercased() {
        case "audio/mp4", "audio/x-m4a", "audio/aac": return "m4a"
        case "audio/ogg": return "ogg"
        case "audio/flac", "audio/x-flac": return "flac"
        case "audio/wav", "audio/x-wav": return "wav"
        default: return "mp3"
        }
    }

    // MARK: Резервная копия

    func makeBackup() -> BackupFile {
        // Берём только нужные треки: те, на которые кто-то ссылается.
        let used = Set(favorites + recents + playlists.flatMap(\.trackIDs) + Array(hidden) + Array(positions.keys))
        let s = AppSettings.shared
        return BackupFile(tracks: tracks.filter { used.contains($0.key) }, favorites: favorites, recents: recents,
                          playlists: playlists, hidden: Array(hidden), positions: positions,
                          settings: .init(appleMusicEnabled: s.appleMusicEnabled, autoplaySimilar: s.autoplaySimilar, speakReplies: s.speakReplies,
                                          crossfade: s.crossfade, eqEnabled: s.eqEnabled, eqGains: s.eqGains),
                          stats: PlayStats.shared.store)
    }

    /// Добавляет данные из копии к текущим, ничего не удаляя.
    @discardableResult
    func restore(_ b: BackupFile) -> BackupFile.Summary {
        var sum = BackupFile.Summary()
        var lost = Set<String>()
        for (id, t) in b.tracks where tracks[id] == nil {
            var x = t
            if let name = t.localFileName, !FileManager.default.fileExists(atPath: musicDir.appendingPathComponent(name).path) {
                if t.source == .local { lost.insert(id); continue }
                x.localFileName = nil
            }
            tracks[id] = x
        }
        sum.missingFiles = lost.count
        func fresh(_ ids: [String], _ have: [String]) -> [String] {
            let h = Set(have)
            var seen = Set<String>()
            return ids.filter { !h.contains($0) && tracks[$0] != nil && seen.insert($0).inserted }
        }
        let fav = fresh(b.favorites, favorites)
        favorites += fav
        sum.favorites = fav.count
        let rec = Array(fresh(b.recents, recents).prefix(max(0, 200 - recents.count)))
        recents += rec
        sum.recents = rec.count
        for p in b.playlists {
            if let i = playlists.firstIndex(where: { $0.id == p.id }) {
                playlists[i].trackIDs += fresh(p.trackIDs, playlists[i].trackIDs)
            } else {
                playlists.append(Playlist(id: p.id, name: p.name, trackIDs: fresh(p.trackIDs, [])))
                sum.playlists += 1
            }
        }
        hidden.formUnion(b.hidden)
        positions.merge(b.positions) { mine, _ in mine }
        if let s = b.settings {
            AppSettings.shared.appleMusicEnabled = AppSettings.shared.appleMusicEnabled || s.appleMusicEnabled
            AppSettings.shared.autoplaySimilar = s.autoplaySimilar
            AppSettings.shared.speakReplies = s.speakReplies
            if let c = s.crossfade { AppSettings.shared.crossfade = min(max(c, 0), 12) }
            if let g = s.eqGains, g.count == EQ.frequencies.count { AppSettings.shared.eqGains = g }
            if let e = s.eqEnabled { AppSettings.shared.eqEnabled = e }
        }
        if let st = b.stats { PlayStats.shared.merge(st) }
        save()
        return sum
    }

    // MARK: Хранение

    private func load() {
        guard let data = try? Data(contentsOf: stateURL) else { return }
        guard let s = try? JSONDecoder().decode(Snapshot.self, from: data) else {
            // Файл не прочитался: откладываем его в сторону, чтобы новая медиатека его не затёрла.
            let bad = stateURL.deletingLastPathComponent().appendingPathComponent("library-damaged-\(Int(Date().timeIntervalSince1970)).json")
            try? data.write(to: bad)
            return
        }
        tracks = s.tracks
        favorites = s.favorites
        recents = s.recents
        playlists = s.playlists
        hidden = Set(s.hidden ?? [])
        positions = s.positions ?? [:]
    }

    private func save() {
        let s = Snapshot(tracks: tracks, favorites: favorites, recents: recents, playlists: playlists, hidden: Array(hidden), positions: positions)
        if let data = try? JSONEncoder().encode(s) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }
}
