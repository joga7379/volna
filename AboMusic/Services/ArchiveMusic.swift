import Foundation

/// Internet Archive: огромный бесплатный архив нетлейблов и музыки под Creative Commons. Ключ не нужен.
struct ArchiveAlbum: Hashable, Identifiable {
    let id: String          // identifier на archive.org
    let title: String
    let creator: String
    var artworkURL: URL? { URL(string: "https://archive.org/services/img/\(id)") }
}

struct ArchiveClient {
    /// Коллекции с музыкой: нетлейблы, открытые аудио, концертные записи.
    private let musicScope = "mediatype:audio AND collection:(netlabels OR opensource_audio OR audio_music OR etree)"

    private func search(_ q: String, rows: Int = 30) async throws -> [ArchiveAlbum] {
        var c = URLComponents(string: "https://archive.org/advancedsearch.php")!
        c.queryItems = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "fl[]", value: "identifier"),
            URLQueryItem(name: "fl[]", value: "title"),
            URLQueryItem(name: "fl[]", value: "creator"),
            URLQueryItem(name: "sort[]", value: "downloads desc"),
            URLQueryItem(name: "rows", value: "\(rows)"),
            URLQueryItem(name: "output", value: "json")
        ]
        let obj = try await JSON.fetch(c.url!)
        let docs = ((obj as? [String: Any])?["response"] as? [String: Any])?["docs"] as? [[String: Any]] ?? []
        return docs.compactMap { d in
            guard let id = JSON.string(d["identifier"]) else { return nil }
            let title = JSON.string(d["title"]) ?? id
            let creator = (d["creator"] as? [String])?.first ?? JSON.string(d["creator"]) ?? "Internet Archive"
            return ArchiveAlbum(id: id, title: title, creator: creator)
        }
    }

    func albums(matching text: String) async throws -> [ArchiveAlbum] {
        let safe = text.replacingOccurrences(of: "\"", with: "")
        return try await search("(\(safe)) AND \(musicScope)")
    }

    func albums(genre: String) async throws -> [ArchiveAlbum] {
        let tag = genre.lowercased().replacingOccurrences(of: "\"", with: "")
        return try await search("subject:(\"\(tag)\") AND collection:(netlabels OR opensource_audio) AND mediatype:audio", rows: 24)
    }

    /// Треки альбома: MP3-файлы из метаданных, по номеру трека.
    func tracks(of album: ArchiveAlbum) async throws -> [Track] {
        let obj = try await JSON.fetch(URL(string: "https://archive.org/metadata/\(album.id)")!)
        let files = (obj as? [String: Any])?["files"] as? [[String: Any]] ?? []
        let meta = (obj as? [String: Any])?["metadata"] as? [String: Any]
        let genre = (meta?["subject"] as? [String])?.first ?? JSON.string(meta?["subject"])
        let mp3 = files.filter { f in
            let fmt = (JSON.string(f["format"]) ?? "").lowercased()
            let name = (JSON.string(f["name"]) ?? "").lowercased()
            return name.hasSuffix(".mp3") && (fmt.contains("mp3"))
        }
        // Если есть и оригинал, и производная копия — берём один файл на трек.
        var seen = Set<String>()
        let unique = mp3.filter { f in
            let key = (JSON.string(f["title"]) ?? JSON.string(f["name"]) ?? "").lowercased()
            return seen.insert(key).inserted
        }
        let sorted = unique.sorted { a, b in
            let ta = Int((JSON.string(a["track"]) ?? "").split(separator: "/").first ?? "") ?? Int.max
            let tb = Int((JSON.string(b["track"]) ?? "").split(separator: "/").first ?? "") ?? Int.max
            if ta != tb { return ta < tb }
            return (JSON.string(a["name"]) ?? "") < (JSON.string(b["name"]) ?? "")
        }
        return sorted.prefix(150).compactMap { f in
            guard let name = JSON.string(f["name"]) else { return nil }
            var allowed = CharacterSet.urlPathAllowed
            allowed.remove(charactersIn: "?#")
            guard let enc = name.addingPercentEncoding(withAllowedCharacters: allowed),
                  let url = URL(string: "https://archive.org/download/\(album.id)/\(enc)") else { return nil }
            let title = JSON.string(f["title"]) ?? (name as NSString).deletingPathExtension
            let sid = "\(album.id)/\(name)"
            return Track(id: Track.makeID(.archive, sid), source: .archive, sourceID: sid, title: title,
                         artist: JSON.string(f["creator"]) ?? JSON.string(f["artist"]) ?? album.creator,
                         album: album.title, duration: Self.seconds(JSON.string(f["length"])),
                         artworkURL: album.artworkURL, streamURL: url, downloadAllowed: true,
                         genre: genre, mood: nil, bpm: nil, localFileName: nil)
        }
    }

    private static func seconds(_ s: String?) -> Double {
        guard let s else { return 0 }
        if let d = Double(s) { return d }
        return s.split(separator: ":").compactMap { Double($0) }.reduce(0) { $0 * 60 + $1 }
    }
}
