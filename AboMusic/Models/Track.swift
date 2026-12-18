import Foundation

/// Откуда трек.
enum TrackSource: String, Codable, CaseIterable, Identifiable {
    case audius
    case jamendo
    case appleMusic
    case archive
    case radio
    case podcast
    case audiobook
    case local

    var id: String { rawValue }

    var title: String {
        switch self {
        case .audius: return "Audius"
        case .jamendo: return "Creative Commons"   // старый источник, оставлен для совместимости сохранённых данных
        case .appleMusic: return "Apple Music"
        case .archive: return "Internet Archive"
        case .radio: return "Радио"
        case .podcast: return "Подкаст"
        case .audiobook: return "LibriVox"
        case .local: return "Мои файлы"
        }
    }
}

/// Единая модель трека для всех источников.
struct Track: Codable, Identifiable, Hashable {
    /// Уникальный id вида "audius:abc", "appleMusic:123", "local:uuid".
    var id: String
    var source: TrackSource
    var sourceID: String
    var title: String
    var artist: String
    var album: String?
    var duration: TimeInterval
    var artworkURL: URL?
    /// Адрес потока (для local — nil, файл лежит в папке приложения).
    var streamURL: URL?
    /// Можно ли сохранить для офлайна (решает правообладатель/артист).
    var downloadAllowed: Bool
    var genre: String?
    var mood: String?
    var bpm: Double?
    /// Имя файла в папке приложения, если трек скачан или импортирован.
    var localFileName: String?
    /// Известное заранее качество потока (например, у радио: «MP3 · 128 кбит/с»).
    var quality: String? = nil

    var isOffline: Bool { localFileName != nil }
    /// Прямой эфир (радио): без перемотки и длительности.
    var isLive: Bool { source == .radio }
    /// Подкаст или аудиокнига: запоминаем позицию, доступна скорость.
    var isSpoken: Bool { source == .podcast || source == .audiobook }

    static func makeID(_ source: TrackSource, _ sourceID: String) -> String {
        "\(source.rawValue):\(sourceID)"
    }

    /// Короткое описание для ассистента.
    var assistantSummary: [String: Any] {
        var d: [String: Any] = [
            "id": id,
            "title": title,
            "artist": artist,
            "source": source.title,
            "duration_sec": Int(duration),
            "offline": isOffline
        ]
        if let genre { d["genre"] = genre }
        if let mood { d["mood"] = mood }
        if let bpm { d["bpm"] = Int(bpm) }
        return d
    }
}

extension TimeInterval {
    var mmss: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let s = Int(self)
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}
