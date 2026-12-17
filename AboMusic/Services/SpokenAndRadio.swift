import Foundation

// MARK: - Интернет-радио: radio-browser.info (тысячи станций, любые жанры, без ключа)

struct RadioClient {
    /// Известные зеркала каталога (de1 устарел). Список обновляется с сервера: /json/servers.
    private static let seedHosts = [
        "de2.api.radio-browser.info", "fi1.api.radio-browser.info", "de1.api.radio-browser.info",
        "nl1.api.radio-browser.info", "at1.api.radio-browser.info", "all.api.radio-browser.info"
    ]
    private static let hostKey = "radio.workingHost"
    private static let listKey = "radio.hosts"

    private static var candidates: [String] {
        var list: [String] = []
        if let h = UserDefaults.standard.string(forKey: hostKey) { list.append(h) }
        list += (UserDefaults.standard.stringArray(forKey: listKey) ?? []).shuffled()
        list += seedHosts
        var seen = Set<String>()
        return list.filter { seen.insert($0).inserted }
    }

    /// Запрос к первому ответившему зеркалу; удачное запоминается, чтобы дальше идти сразу к нему.
    private func fetch(_ path: String, _ query: [String: String]) async throws -> [[String: Any]] {
        var lastError: Error = APIError.message("Каталог радио недоступен")
        for host in Self.candidates {
            var c = URLComponents()
            c.scheme = "https"
            c.host = host
            c.path = path
            c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            guard let url = c.url else { continue }
            do {
                var req = URLRequest(url: url, timeoutInterval: 8)
                req.setValue("AboMusic/1.0", forHTTPHeaderField: "User-Agent")
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw APIError.badResponse(http.statusCode)
                }
                let list = (try JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
                UserDefaults.standard.set(host, forKey: Self.hostKey)
                Self.refreshMirrors(using: host)
                return list
            } catch {
                lastError = error
                if UserDefaults.standard.string(forKey: Self.hostKey) == host {
                    UserDefaults.standard.removeObject(forKey: Self.hostKey)
                }
            }
        }
        throw APIError.message("Каталог радио недоступен: \(lastError.localizedDescription)")
    }

    /// Раз в сутки обновляем список живых зеркал.
    private static func refreshMirrors(using host: String) {
        let key = "radio.mirrorsAt"
        let last = UserDefaults.standard.double(forKey: key)
        guard Date().timeIntervalSince1970 - last > 86400 else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
        Task.detached {
            guard let url = URL(string: "https://\(host)/json/servers"),
                  let (data, _) = try? await URLSession.shared.data(from: url),
                  let arr = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return }
            let names = arr.compactMap { $0["name"] as? String }.filter { $0.hasSuffix("radio-browser.info") }
            if !names.isEmpty { UserDefaults.standard.set(Array(Set(names)), forKey: listKey) }
        }
    }

    private var base: [String: String] {
        ["hidebroken": "true", "order": "clickcount", "reverse": "true", "limit": "40"]
    }

    func top(countryCode: String? = nil) async throws -> [Track] {
        var q = base
        if let countryCode { q["countrycode"] = countryCode }
        return try await fetch("/json/stations/search", q).compactMap(parse)
    }

    func byTag(_ tag: String) async throws -> [Track] {
        var q = base
        q["tag"] = tag.lowercased()
        return try await fetch("/json/stations/search", q).compactMap(parse)
    }

    /// Популярные станции страны с заданными тегами (все теги должны совпасть).
    func top(countryCode: String, tags: String) async throws -> [Track] {
        var q = base
        q["countrycode"] = countryCode
        q["tagList"] = tags
        return try await fetch("/json/stations/search", q).compactMap(parse)
    }

    /// Хиты: российские поп-станции.
    func hitsRussia() async throws -> [Track] {
        try await top(countryCode: "RU", tags: "pop")
    }

    /// Хиты Запада: топ-40 США и хиты Великобритании.
    func hitsWest() async throws -> [Track] {
        async let us = (try? await top(countryCode: "US", tags: "top 40")) ?? []
        async let gb = (try? await top(countryCode: "GB", tags: "hits")) ?? []
        let a = await us, b = await gb
        var list: [Track] = []
        for i in 0..<max(a.count, b.count) {
            if i < a.count { list.append(a[i]) }
            if i < b.count { list.append(b[i]) }
        }
        if list.isEmpty { throw APIError.message("Станции не найдены") }
        return list
    }

    func search(_ name: String) async throws -> [Track] {
        var q = base
        q["name"] = name
        return try await fetch("/json/stations/search", q).compactMap(parse)
    }

    private func parse(_ d: [String: Any]) -> Track? {
        guard let id = JSON.string(d["stationuuid"]),
              let name = JSON.string(d["name"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              let stream = JSON.url(d["url_resolved"]) ?? JSON.url(d["url"]) else { return nil }
        // Пропускаем станции, которые каталог пометил как неработающие или с битым сертификатом.
        if let ok = d["lastcheckok"] as? Int, ok == 0 { return nil }
        if let bad = d["ssl_error"] as? Int, bad == 1 { return nil }
        // http-потоки разрешены для медиа (NSAllowsArbitraryLoadsForMedia), прочие схемы — нет.
        guard stream.scheme == "https" || stream.scheme == "http" else { return nil }
        let tags = (JSON.string(d["tags"]) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let country = JSON.string(d["country"]) ?? ""
        var art = JSON.url(d["favicon"])
        if art?.scheme != "https" { art = nil }
        return Track(
            id: Track.makeID(.radio, id),
            source: .radio,
            sourceID: id,
            title: name,
            artist: [tags.prefix(2).joined(separator: ", "), country].filter { !$0.isEmpty }.joined(separator: " · ").ifEmpty("Радио"),
            album: nil,
            duration: 0,
            artworkURL: art,
            streamURL: stream,
            downloadAllowed: false,
            genre: tags.first,
            mood: nil,
            bpm: nil,
            localFileName: nil,
            quality: Self.quality(codec: JSON.string(d["codec"]), bitrate: JSON.double(d["bitrate"]))
        )
    }

    static func quality(codec: String?, bitrate: Double?) -> String? {
        let c = (codec ?? "").uppercased().replacingOccurrences(of: "+", with: "")
        let b = Int(bitrate ?? 0)
        if c.isEmpty && b == 0 { return nil }
        if c.contains("FLAC") { return "Lossless · FLAC" }
        if b > 0 { return "\(c.isEmpty ? "Поток" : c) · \(b) кбит/с" }
        return c
    }
}

// MARK: - Подкасты: открытый каталог Apple (поиск + выпуски), без ключа

struct PodcastShow: Hashable, Identifiable {
    let id: String
    let title: String
    let author: String
    let artworkURL: URL?
    let feedURL: URL?
}

struct PodcastClient {
    var country = "ru"

    func search(_ term: String) async throws -> [PodcastShow] {
        var c = URLComponents(string: "https://itunes.apple.com/search")!
        c.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "entity", value: "podcast"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: "30")
        ]
        let obj = try await JSON.fetch(c.url!)
        let results = (obj as? [String: Any])?["results"] as? [[String: Any]] ?? []
        return results.compactMap { d in
            guard let id = JSON.string(d["collectionId"]), let title = JSON.string(d["collectionName"]) else { return nil }
            return PodcastShow(
                id: id,
                title: title,
                author: JSON.string(d["artistName"]) ?? "",
                artworkURL: JSON.url(d["artworkUrl600"]) ?? JSON.url(d["artworkUrl100"]),
                feedURL: JSON.url(d["feedUrl"])
            )
        }
    }

    /// Топ подкастов страны (чарт Apple). Если чарт недоступен — поиск по общему слову.
    func top() async -> [PodcastShow] {
        if let url = URL(string: "https://rss.applemarketingtools.com/api/v2/\(country)/podcasts/top/30/podcasts.json"),
           let obj = try? await JSON.fetch(url),
           let feed = (obj as? [String: Any])?["feed"] as? [String: Any],
           let results = feed["results"] as? [[String: Any]], !results.isEmpty {
            // В чарте нет feedUrl — его подтянем при открытии шоу.
            return results.compactMap { d in
                guard let id = JSON.string(d["id"]), let title = JSON.string(d["name"]) else { return nil }
                let art = JSON.string(d["artworkUrl100"]).map { $0.replacingOccurrences(of: "100x100", with: "600x600") }
                return PodcastShow(id: id, title: title, author: JSON.string(d["artistName"]) ?? "",
                                   artworkURL: art.flatMap { URL(string: $0) }, feedURL: nil)
            }
        }
        return (try? await search("подкаст")) ?? []
    }

    /// Выпуски шоу: сначала каталог Apple, при неудаче — RSS-лента.
    func episodes(of show: PodcastShow) async throws -> [Track] {
        var c = URLComponents(string: "https://itunes.apple.com/lookup")!
        c.queryItems = [
            URLQueryItem(name: "id", value: show.id),
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "entity", value: "podcastEpisode"),
            URLQueryItem(name: "country", value: country),
            URLQueryItem(name: "limit", value: "100")
        ]
        var feed = show.feedURL
        if let obj = try? await JSON.fetch(c.url!),
           let results = (obj as? [String: Any])?["results"] as? [[String: Any]] {
            if feed == nil { feed = results.first.flatMap { JSON.url($0["feedUrl"]) } }
            let eps: [Track] = results.compactMap { d in
                guard (JSON.string(d["wrapperType"]) ?? "") == "podcastEpisode",
                      let id = JSON.string(d["trackId"]),
                      let title = JSON.string(d["trackName"]),
                      let audio = JSON.url(d["episodeUrl"]) else { return nil }
                return episode(id: id, title: title, audio: audio,
                               duration: (JSON.double(d["trackTimeMillis"]) ?? 0) / 1000,
                               art: JSON.url(d["artworkUrl600"]) ?? show.artworkURL, show: show)
            }
            if !eps.isEmpty { return eps }
        }
        guard let feed else { throw APIError.message("У подкаста нет открытой ленты") }
        return try await RSSParser.episodes(feed: feed, show: show).map { e in
            episode(id: e.guid, title: e.title, audio: e.audio, duration: e.duration, art: e.image ?? show.artworkURL, show: show)
        }
    }

    private func episode(id: String, title: String, audio: URL, duration: Double, art: URL?, show: PodcastShow) -> Track {
        Track(id: Track.makeID(.podcast, id), source: .podcast, sourceID: id, title: title,
              artist: show.title, album: show.author, duration: duration, artworkURL: art,
              streamURL: audio, downloadAllowed: true, genre: "Podcast", mood: nil, bpm: nil, localFileName: nil)
    }
}

/// Мини-разборщик RSS-лент подкастов (встроенный XMLParser, без сторонних библиотек).
final class RSSParser: NSObject, XMLParserDelegate {
    struct Episode { var guid = "", title = "", audio: URL!, duration: Double = 0, image: URL? }

    private var items: [Episode] = []
    private var current: Episode?
    private var text = ""

    static func episodes(feed: URL, show: PodcastShow) async throws -> [Episode] {
        let (data, _) = try await URLSession.shared.data(from: feed)
        let p = RSSParser()
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.parse()
        return Array(p.items.prefix(100))
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName q: String?, attributes a: [String: String] = [:]) {
        text = ""
        if name == "item" { current = Episode() }
        guard current != nil else { return }
        if name == "enclosure", let u = a["url"].flatMap { URL(string: $0) } { current?.audio = u }
        if name == "itunes:image", let u = a["href"].flatMap { URL(string: $0) } { current?.image = u }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName q: String?) {
        guard current != nil else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "title": if current?.title.isEmpty == true { current?.title = t }
        case "guid": current?.guid = t
        case "itunes:duration": current?.duration = Self.seconds(t)
        case "item":
            if var e = current, e.audio != nil {
                if e.guid.isEmpty { e.guid = e.audio.absoluteString }
                items.append(e)
            }
            current = nil
        default: break
        }
    }

    static func seconds(_ s: String) -> Double {
        let parts = s.split(separator: ":").compactMap { Double($0) }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}

// MARK: - Аудиокниги: LibriVox (общественное достояние, тысячи книг, без ключа)

struct AudiobookRef: Hashable, Identifiable {
    let id: String
    let title: String
    let author: String
    let artworkURL: URL?
    let language: String
}

struct LibriVoxClient {
    private let base = "https://librivox.org/api/feed/audiobooks/"

    private func books(_ query: [String: String]) async throws -> [[String: Any]] {
        var c = URLComponents(string: base)!
        var q = query
        q["format"] = "json"
        q["extended"] = "1"
        c.queryItems = q.map { URLQueryItem(name: $0.key, value: $0.value) }
        let obj = try await JSON.fetch(c.url!)
        return (obj as? [String: Any])?["books"] as? [[String: Any]] ?? []
    }

    private func ref(_ d: [String: Any]) -> AudiobookRef? {
        guard let id = JSON.string(d["id"]), let title = JSON.string(d["title"]) else { return nil }
        let authors = (d["authors"] as? [[String: Any]] ?? []).map {
            [JSON.string($0["first_name"]), JSON.string($0["last_name"])].compactMap { $0 }.joined(separator: " ")
        }
        return AudiobookRef(id: id, title: title,
                            author: authors.joined(separator: ", ").ifEmpty("Неизвестный автор"),
                            artworkURL: JSON.url(d["coverart_jpg"]) ?? JSON.url(d["coverart_thumbnail"]),
                            language: JSON.string(d["language"]) ?? "")
    }

    func search(_ term: String) async throws -> [AudiobookRef] {
        async let byTitle = books(["title": "^" + term, "limit": "20"])
        async let byAuthor = books(["author": term, "limit": "20"])
        let all = ((try? await byTitle) ?? []) + ((try? await byAuthor) ?? [])
        var seen = Set<String>()
        return all.compactMap(ref).filter { seen.insert($0.id).inserted }
    }

    /// Свежие поступления каталога.
    func latest() async throws -> [AudiobookRef] {
        let list = try await books(["limit": "40", "since": "\(Int(Date().addingTimeInterval(-60 * 86400).timeIntervalSince1970))"])
        return list.compactMap(ref).reversed()
    }

    func russian() async throws -> [AudiobookRef] {
        try await books(["limit": "60", "offset": "0", "language": "Russian"]).compactMap(ref).filter { $0.language.lowercased().contains("russian") }
    }

    func chapters(of book: AudiobookRef) async throws -> [Track] {
        guard let d = try await books(["id": book.id]).first else { return [] }
        let sections = d["sections"] as? [[String: Any]] ?? []
        return sections.compactMap { s in
            guard let sid = JSON.string(s["id"]), let url = JSON.url(s["listen_url"]) else { return nil }
            let n = JSON.string(s["section_number"]) ?? ""
            let title = JSON.string(s["title"]) ?? "Глава \(n)"
            return Track(id: Track.makeID(.audiobook, sid), source: .audiobook, sourceID: sid,
                         title: n.isEmpty ? title : "\(n). \(title)", artist: book.author, album: book.title,
                         duration: JSON.double(s["playtime"]) ?? 0, artworkURL: book.artworkURL,
                         streamURL: url, downloadAllowed: true, genre: "Audiobook", mood: nil, bpm: nil, localFileName: nil)
        }
    }
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}
