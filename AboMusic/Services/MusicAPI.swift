import Foundation

enum APIError: LocalizedError {
    case badResponse(Int)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .badResponse(let code): return "Сервер ответил кодом \(code)"
        case .message(let m): return m
        }
    }
}

/// Общие вспомогательные функции для разбора JSON без жёстких Codable-схем:
/// API меняются, и падать из-за одного нового поля не хочется.
enum JSON {
    static func string(_ v: Any?) -> String? {
        if let s = v as? String, !s.isEmpty { return s }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    static func double(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    static func url(_ v: Any?) -> URL? {
        guard let s = string(v) else { return nil }
        return URL(string: s)
    }

    static func fetch(_ url: URL, headers: [String: String] = [:]) async throws -> Any {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError.badResponse(http.statusCode)
        }
        return try JSONSerialization.jsonObject(with: data)
    }
}

// MARK: - Audius

/// Открытый каталог Audius: https://docs.audius.org
struct AudiusClient {
    static let appName = "AboMusic"
    private let base = URL(string: "https://api.audius.co/v1")!

    var headers: [String: String] = [:]

    private func makeURL(_ path: String, _ query: [String: String]) -> URL {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        var items = [URLQueryItem(name: "app_name", value: Self.appName)]
        items += query.map { URLQueryItem(name: $0.key, value: $0.value) }
        c.queryItems = items
        return c.url!
    }

    func search(_ query: String, limit: Int = 30) async throws -> [Track] {
        try await list(makeURL("tracks/search", ["query": query, "limit": "\(limit)"]))
    }

    /// time: week / month / year / allTime
    func trending(genre: String? = nil, time: String = "week") async throws -> [Track] {
        var q = ["time": time]
        if let genre, !genre.isEmpty { q["genre"] = genre }
        return try await list(makeURL("tracks/trending", q))
    }

    private func list(_ url: URL) async throws -> [Track] {
        let obj: Any
        do {
            obj = try await JSON.fetch(url, headers: headers)
        } catch APIError.badResponse(let code) where code == 403 || code == 429 {
            // Без ключа Audius режет часть запросов — одна повторная попытка, затем понятная подсказка.
            try await Task.sleep(for: .milliseconds(800))
            do {
                obj = try await JSON.fetch(url, headers: headers)
            } catch APIError.badResponse(let c) where c == 403 || c == 429 {
                throw APIError.message(headers.isEmpty
                    ? "Audius ограничивает запросы без ключа. Получи бесплатный ключ на api.audius.co/plans и вставь в Настройках."
                    : "Audius отклонил запрос (\(c)). Проверь ключ и токен в Настройках.")
            }
        }
        guard let dict = obj as? [String: Any] else { return [] }
        // Поиск иногда отдаёт data: [..], иногда data: { tracks: [..] }.
        let raw: [[String: Any]]
        if let arr = dict["data"] as? [[String: Any]] {
            raw = arr
        } else if let inner = dict["data"] as? [String: Any], let arr = inner["tracks"] as? [[String: Any]] {
            raw = arr
        } else {
            raw = []
        }
        return raw.compactMap(parse)
    }

    private func parse(_ d: [String: Any]) -> Track? {
        guard let id = JSON.string(d["id"]), let title = JSON.string(d["title"]) else { return nil }
        if let streamable = d["is_streamable"] as? Bool, !streamable { return nil }
        if let gated = d["is_stream_gated"] as? Bool, gated { return nil }
        let user = d["user"] as? [String: Any]
        let artwork = d["artwork"] as? [String: Any]
        let art = JSON.url(artwork?["480x480"]) ?? JSON.url(artwork?["1000x1000"]) ?? JSON.url(artwork?["150x150"])
        let stream = makeURL("tracks/\(id)/stream", [:])
        return Track(
            id: Track.makeID(.audius, id),
            source: .audius,
            sourceID: id,
            title: title,
            artist: JSON.string(user?["name"]) ?? JSON.string(user?["handle"]) ?? "Неизвестный артист",
            album: nil,
            duration: JSON.double(d["duration"]) ?? 0,
            artworkURL: art,
            streamURL: stream,
            // Офлайн — только если артист сам разрешил скачивание.
            downloadAllowed: (d["is_downloadable"] as? Bool) ?? false,
            genre: JSON.string(d["genre"]),
            mood: JSON.string(d["mood"]),
            bpm: JSON.double(d["bpm"]),
            localFileName: nil
        )
    }
}

// MARK: - Jamendo

/// Музыка под Creative Commons: https://developer.jamendo.com/v3.0
struct JamendoClient {
    var clientID: String
    private let base = URL(string: "https://api.jamendo.com/v3.0")!

    private func makeURL(_ path: String, _ query: [String: String]) -> URL {
        var c = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        var items = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "format", value: "json"),
            URLQueryItem(name: "audioformat", value: "mp32"),
            URLQueryItem(name: "imagesize", value: "300"),
            URLQueryItem(name: "include", value: "musicinfo")
        ]
        items += query.map { URLQueryItem(name: $0.key, value: $0.value) }
        c.queryItems = items
        return c.url!
    }

    func search(_ query: String, limit: Int = 30) async throws -> [Track] {
        try await list(makeURL("tracks/", ["search": query, "limit": "\(limit)", "order": "relevance"]))
    }

    func popular(tags: String? = nil, limit: Int = 30) async throws -> [Track] {
        var q = ["limit": "\(limit)", "order": "popularity_week"]
        if let tags, !tags.isEmpty { q["fuzzytags"] = tags }
        return try await list(makeURL("tracks/", q))
    }

    func newReleases(limit: Int = 30) async throws -> [Track] {
        try await list(makeURL("tracks/", ["limit": "\(limit)", "order": "releasedate_desc", "boost": "popularity_month"]))
    }

    func similar(to sourceID: String, limit: Int = 20) async throws -> [Track] {
        try await list(makeURL("tracks/similar/", ["id": sourceID, "limit": "\(limit)"]))
    }

    static let missingKeyMessage = "Jamendo не подключён: получи бесплатный client_id на devportal.jamendo.com и вставь его в Настройках."

    private func list(_ url: URL) async throws -> [Track] {
        guard !clientID.isEmpty else { throw APIError.message(Self.missingKeyMessage) }
        let obj = try await JSON.fetch(url)
        guard let dict = obj as? [String: Any] else { return [] }
        if let headers = dict["headers"] as? [String: Any],
           let status = JSON.string(headers["status"]), status != "success" {
            let msg = JSON.string(headers["error_message"]) ?? "ошибка Jamendo"
            if msg.lowercased().contains("suspended") || msg.lowercased().contains("client") {
                throw APIError.message("Jamendo отклонил client_id. Проверь его в Настройках (devportal.jamendo.com).")
            }
            throw APIError.message(msg)
        }
        let raw = dict["results"] as? [[String: Any]] ?? []
        return raw.compactMap(parse)
    }

    private func parse(_ d: [String: Any]) -> Track? {
        guard let id = JSON.string(d["id"]),
              let title = JSON.string(d["name"]),
              let audio = JSON.url(d["audio"]) else { return nil }
        let info = d["musicinfo"] as? [String: Any]
        let tags = info?["tags"] as? [String: Any]
        let genres = tags?["genres"] as? [String]
        let moods = tags?["vartags"] as? [String]
        let speed = JSON.string(info?["speed"])
        return Track(
            id: Track.makeID(.jamendo, id),
            source: .jamendo,
            sourceID: id,
            title: title,
            artist: JSON.string(d["artist_name"]) ?? "Неизвестный артист",
            album: JSON.string(d["album_name"]),
            duration: JSON.double(d["duration"]) ?? 0,
            artworkURL: JSON.url(d["image"]) ?? JSON.url(d["album_image"]),
            streamURL: audio,
            downloadAllowed: (d["audiodownload_allowed"] as? Bool) ?? false,
            genre: genres?.first,
            mood: moods?.first ?? speed.map { "темп: \($0)" },
            bpm: nil,
            localFileName: nil
        )
    }
}

// MARK: - Все источники сразу

@MainActor
enum Catalog {
    static var audius: AudiusClient { AudiusClient(headers: AppSettings.shared.audiusHeaders) }
    static var jamendoEnabled: Bool { !AppSettings.shared.effectiveJamendoClientID.isEmpty }
    static var jamendo: JamendoClient { JamendoClient(clientID: AppSettings.shared.effectiveJamendoClientID) }
    static let radio = RadioClient()
    static let archive = ArchiveClient()
    static let appleMusic = AppleMusicClient()
    static var appleMusicEnabled: Bool { AppSettings.shared.appleMusicEnabled }
    static let podcasts = PodcastClient()
    static let books = LibriVoxClient()

    /// Ищет параллельно в Audius и Jamendo, смешивает результаты.
    /// Ошибка одного источника не ломает выдачу другого.
    static func search(_ query: String, sources: Set<TrackSource> = [.appleMusic, .audius, .jamendo]) async -> (tracks: [Track], errors: [String]) {
        let a = audius, j = jamendo
        async let aRes: Result<[Track], Error> = sources.contains(.audius)
            ? capture { try await a.search(query) } : .success([])
        let useJamendo = sources.contains(.jamendo) && jamendoEnabled
        async let jRes: Result<[Track], Error> = useJamendo
            ? capture { try await j.search(query) } : .success([])
        let am = appleMusic, useAM = appleMusicEnabled && sources.contains(.appleMusic)
        async let amRes: Result<[Track], Error> = useAM
            ? capture { try await am.search(query, limit: 25) } : .success([])
        let results = await [("Apple Music", amRes), ("Audius", aRes), ("Jamendo", jRes)]
        var lists: [[Track]] = []
        var errors: [String] = []
        for (name, r) in results {
            switch r {
            case .success(let t): lists.append(t)
            case .failure(let e): errors.append("\(name): \(e.localizedDescription)")
            }
        }
        return (Library.shared.visible(interleave(lists)), errors)
    }

    /// Похожие треки: для Jamendo — родной /tracks/similar, для Audius — тренды того же жанра.
    static func similar(to track: Track) async -> [Track] {
        switch track.source {
        case .jamendo:
            return (try? await jamendo.similar(to: track.sourceID)) ?? []
        case .audius:
            let list = (try? await audius.trending(genre: track.genre, time: "month")) ?? []
            return list.filter { $0.id != track.id }.shuffled()
        case .radio:
            return (try? await radio.byTag(track.genre ?? "music")) ?? []
        case .archive:
            return (try? await audius.trending(genre: track.genre, time: "month")) ?? []
        case .appleMusic:
            // Похожее: другие песни артиста и того же жанра в каталоге Apple Music.
            let byArtist = (try? await appleMusic.search(track.artist, limit: 25)) ?? []
            let byGenre = track.genre.map { g in Task { (try? await appleMusic.search(g, limit: 25)) ?? [] } }
            let genreList = await byGenre?.value ?? []
            return interleave([byArtist.shuffled(), genreList.shuffled()]).filter { $0.id != track.id }
        case .podcast, .audiobook:
            return []
        case .local:
            if let genre = track.genre {
                return (try? await jamendo.popular(tags: genre.lowercased())) ?? []
            }
            return (try? await audius.trending()) ?? []
        }
    }

    /// Перевод жанра Audius в тег Jamendo.
    static func jamendoTag(for genre: String) -> String {
        let g = genre.lowercased()
        if g.contains("hip") || g.contains("rap") || g.contains("trap") { return "hiphop" }
        if g.contains("lo-fi") || g.contains("lofi") { return "lounge" }
        if g.contains("r&b") || g.contains("soul") { return "rnb" }
        if g.contains("house") || g.contains("techno") || g.contains("electronic") || g.contains("dubstep") { return "electronic" }
        if g.contains("ambient") { return "ambient" }
        if g.contains("rock") || g.contains("alternative") { return "rock" }
        if g.contains("pop") { return "pop" }
        if g.contains("jazz") { return "jazz" }
        if g.contains("classical") { return "classical" }
        return g.replacingOccurrences(of: " ", with: "")
    }

    /// «Радар новинок»: свежие релизы Jamendo + то, что взлетело на Audius за неделю.
    static func newReleases() async -> [Track] {
        let a = audius, j = jamendo, am = appleMusic, useJ = jamendoEnabled, useAM = appleMusicEnabled
        async let aa: [Track] = (try? await a.trending(time: "week")) ?? []
        async let jj: [Track] = useJ ? ((try? await j.newReleases()) ?? []) : []
        async let mm: [Track] = useAM ? await am.newReleases() : []
        // Apple Music первым: там мейнстрим-новинки.
        return Library.shared.visible(interleave([await mm, await jj, await aa]))
    }

    /// Микс по жанру из обоих каталогов.
    static func mix(genre: String) async -> [Track] {
        let a = audius, j = jamendo, ia = archive, tag = jamendoTag(for: genre), useJ = jamendoEnabled
        async let aa: [Track] = (try? await a.trending(genre: genre, time: "month")) ?? []
        async let jj: [Track] = useJ ? ((try? await j.popular(tags: tag)) ?? []) : []
        async let arch: [Track] = archiveSample(ia, tag: tag)
        return Library.shared.visible(interleave([await aa, await jj, await arch]).shuffled())
    }

    /// Несколько треков из популярных альбомов архива по жанру.
    nonisolated static func archiveSample(_ ia: ArchiveClient, tag: String) async -> [Track] {
        guard let albums = try? await ia.albums(genre: tag) else { return [] }
        var out: [Track] = []
        for album in albums.shuffled().prefix(3) {
            if let t = try? await ia.tracks(of: album) { out += t.shuffled().prefix(5) }
        }
        return out
    }

    /// Станция по артисту: похожие треки + другие треки этого артиста.
    static func station(seed: Track) async -> [Track] {
        let a = audius, j = jamendo, name = seed.artist
        async let similarTracks = similar(to: seed)
        async let byArtistA: [Track] = seed.source == .audius ? ((try? await a.search(name, limit: 15)) ?? []) : []
        async let byArtistJ: [Track] = seed.source == .jamendo ? ((try? await j.search(name, limit: 15)) ?? []) : []
        let mine = (await byArtistA + byArtistJ).filter { $0.artist == name }
        let mixed = interleave([await similarTracks, mine.shuffled()])
        return Library.shared.visible([seed] + mixed.filter { $0.id != seed.id })
    }

    /// «Открытия недели»: свежее по любимым жанрам, без уже знакомых треков.
    static func discovery() async -> [Track] {
        let lib = Library.shared
        let known = Set(lib.recents + lib.favorites)
        var genres = Array(lib.topGenres.prefix(3))
        if genres.isEmpty { genres = ["Hip-Hop/Rap", "Electronic"] }
        var lists: [[Track]] = []
        if appleMusicEnabled {
            // Apple Music: другие песни любимых артистов + свежие чарты, которых ты ещё не слышал.
            let am = appleMusic
            var amList: [Track] = []
            for a in lib.topArtists.prefix(4) {
                amList += ((try? await am.search(a.name, limit: 15)) ?? []).shuffled().prefix(4)
            }
            amList += ((try? await am.chart("ru", limit: 50)) ?? []).shuffled().prefix(8)
            amList += ((try? await am.chart("us", limit: 50)) ?? []).shuffled().prefix(6)
            lists.append(amList.shuffled())
        }
        for g in genres { lists.append(await mix(genre: g)) }
        return Array(interleave(lists).filter { !known.contains($0.id) }.prefix(40))
    }

    private static func capture(_ op: () async throws -> [Track]) async -> Result<[Track], Error> {
        do { return .success(try await op()) } catch { return .failure(error) }
    }

    static func interleave(_ lists: [[Track]]) -> [Track] {
        var out: [Track] = []
        var seen = Set<String>()
        let maxLen = lists.map(\.count).max() ?? 0
        for i in 0..<maxLen {
            for l in lists where i < l.count {
                if seen.insert(l[i].id).inserted { out.append(l[i]) }
            }
        }
        return out
    }
}
