import Foundation

/// Статистика: сколько минут звучал каждый трек, по месяцам. Считается только на этом iPhone.
@MainActor
final class PlayStats: ObservableObject {
    static let shared = PlayStats()

    enum Kind: String, Codable { case music, radio, spoken }

    struct Entry: Codable, Hashable {
        var month: String       // "2026-12"
        var trackID: String
        var title: String
        var artist: String
        var genre: String?
        var artworkURL: URL?
        var kind: Kind
        var seconds: Double
    }

    struct Store: Codable {
        var since: Date?
        var entries: [String: Entry] = [:]
        /// Секунды по дням: "2026-12-30" → 5400.
        var days: [String: Double] = [:]
    }

    struct Row: Identifiable, Hashable {
        let name: String
        let detail: String?
        let artworkURL: URL?
        let seconds: Double
        var id: String { name + "|" + (detail ?? "") }
    }

    struct Report {
        var total: Double = 0
        var days = 0
        var artists: [Row] = []
        var genres: [Row] = []
        var tracks: [Row] = []
    }

    private(set) var store = Store()
    private var lastTick: Date?
    private var unsaved: Double = 0
    private let url: URL

    init(url: URL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("stats.json")) {
        self.url = url
        if let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Store.self, from: d) { store = s }
    }

    /// Плеер зовёт это дважды в секунду, пока музыка звучит.
    func tick(_ track: Track, now: Date = Date()) {
        defer { lastTick = now }
        guard let last = lastTick else { return }
        let dt = now.timeIntervalSince(last)
        // Большой разрыв — это пауза или сон приложения, а не прослушивание.
        guard dt > 0, dt < 5 else { return }
        add(track, seconds: dt, date: now)
    }

    func add(_ t: Track, seconds: Double, date: Date) {
        let day = Self.dayKey(date), month = String(day.prefix(7)), key = month + "|" + t.id
        if store.since == nil { store.since = date }
        if store.entries[key] != nil {
            store.entries[key]!.seconds += seconds
        } else {
            store.entries[key] = Entry(month: month, trackID: t.id, title: t.title, artist: t.artist, genre: t.genre,
                                       artworkURL: t.artworkURL, kind: t.isLive ? .radio : t.isSpoken ? .spoken : .music, seconds: seconds)
        }
        store.days[day, default: 0] += seconds
        unsaved += seconds
        if unsaved >= 60 { save() }
    }

    func save() {
        guard unsaved > 0, let d = try? JSONEncoder().encode(store) else { return }
        unsaved = 0
        try? d.write(to: url, options: .atomic)
    }

    /// Из копии берём большее значение, поэтому повторное восстановление ничего не удваивает.
    func merge(_ other: Store) {
        store.entries.merge(other.entries) { $0.seconds >= $1.seconds ? $0 : $1 }
        store.days.merge(other.days) { max($0, $1) }
        store.since = [store.since, other.since].compactMap { $0 }.min()
        unsaved = 1
        save()
        objectWillChange.send()
    }

    /// prefix: "2026-12" — месяц, "2026" — год.
    func report(_ prefix: String, limit: Int = 10) -> Report {
        let list = store.entries.values.filter { $0.month.hasPrefix(prefix) }
        var r = Report()
        r.total = list.reduce(0) { $0 + $1.seconds }
        r.days = store.days.filter { $0.key.hasPrefix(prefix) && $0.value >= 60 }.count
        let music = list.filter { $0.kind == .music }

        func rank(_ groups: [String: [Entry]], _ row: (String, [Entry], Double) -> Row) -> [Row] {
            var rows: [Row] = []
            for (k, v) in groups {
                let sum: Double = v.reduce(0) { $0 + $1.seconds }
                if sum >= 30 { rows.append(row(k, v, sum)) }
            }
            rows.sort { (x: Row, y: Row) -> Bool in
                x.seconds != y.seconds ? x.seconds > y.seconds : x.name < y.name
            }
            return Array(rows.prefix(limit))
        }
        func art(_ v: [Entry]) -> URL? { v.filter { $0.artworkURL != nil }.max { $0.seconds < $1.seconds }?.artworkURL }

        r.artists = rank(Dictionary(grouping: music.filter { !$0.artist.isEmpty }, by: \.artist)) { k, v, s in
            Row(name: k, detail: nil, artworkURL: art(v), seconds: s)
        }
        r.genres = rank(Dictionary(grouping: music.filter { !($0.genre ?? "").isEmpty }, by: { $0.genre! })) { k, _, s in
            Row(name: k, detail: nil, artworkURL: nil, seconds: s)
        }
        r.tracks = rank(Dictionary(grouping: music, by: \.trackID)) { _, v, s in
            Row(name: v[0].title, detail: v[0].artist, artworkURL: art(v), seconds: s)
        }
        return r
    }

    static func dayKey(_ d: Date) -> String {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}
