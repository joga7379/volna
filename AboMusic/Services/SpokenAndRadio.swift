import Foundation

// MARK: - Интернет-радио: radio-browser.info (тысячи станций, любые жанры, без ключа)

struct RadioClient {
    private let hosts = ["https://de1.api.radio-browser.info", "https://nl1.api.radio-browser.info", "https://at1.api.radio-browser.info"]

    private func fetch(_ path: String, _ query: [String: String]) async throws -> [[String: Any]] {
        var lastError: Error = APIError.message("Радио недоступно")
        for host in hosts.shuffled() {
            var c = URLComponents(string: host + path)!
            c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
            do {
                let obj = try await JSON.fetch(c.url!, headers: ["User-Agent": "AboMusic/1.0"])
                return obj as? [[String: Any]] ?? []
            } catch { lastError = error }
        }
        throw lastError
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

    func search(_ name: String) async throws -> [Track] {
        var q = base
        q["name"] = name
        return try await fetch("/json/stations/search", q).compactMap(parse)
    }

    private func parse(_ d: [String: Any]) -> Track? {
        guard let id = JSON.string(d["stationuuid"]),
              let name = JSON.string(d["name"])?.trimmingCharacters(in: .whitespacesAndNewlines),
              let stream = JSON.url(d["url_resolved"]) ?? JSON.url(d["url"]) else { return nil }
        // Только https: iOS по умолчанию блокирует http-потоки.
        guard stream.scheme == "https" else { return nil }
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
            localFileName: nil
        )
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
