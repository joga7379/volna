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
    }

    /// Все треки, которые хоть раз попали в медиатеку (по id).
    @Published private(set) var tracks: [String: Track] = [:]
    @Published private(set) var favorites: [String] = []
    @Published private(set) var recents: [String] = []
    @Published private(set) var playlists: [Playlist] = []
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

    private func remember(_ t: Track) {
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
        list.forEach(remember)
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
                let (tmp, resp) = try await URLSession.shared.download(from: remote)
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw APIError.badResponse(http.statusCode)
                }
                let ext = Self.fileExtension(for: resp)
                let name = "\(t.source.rawValue)-\(t.sourceID).\(ext)"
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
                lastError = "Не удалось скачать «\(t.title)»: \(error.localizedDescription)"
            }
        }
    }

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

    // MARK: Хранение

    private func load() {
        guard let data = try? Data(contentsOf: stateURL),
              let s = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        tracks = s.tracks
        favorites = s.favorites
        recents = s.recents
        playlists = s.playlists
    }

    private func save() {
        let s = Snapshot(tracks: tracks, favorites: favorites, recents: recents, playlists: playlists)
        if let data = try? JSONEncoder().encode(s) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }
}
