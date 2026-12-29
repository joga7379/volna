import SwiftUI

/// Статистика прослушиваний за месяц и год.
struct StatsView: View {
    enum Period: String, CaseIterable { case month = "Месяц", year = "Год" }

    @ObservedObject private var stats = PlayStats.shared
    @State private var period: Period = .month
    @State private var date = Date()
    @State private var report = PlayStats.Report()

    private static let cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "ru_RU")
        return c
    }()

    private var key: String { String(PlayStats.dayKey(date).prefix(period == .month ? 7 : 4)) }

    private var title: String {
        guard period == .month else { return key }
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.calendar = Self.cal
        f.dateFormat = "LLLL yyyy"
        return f.string(from: date).capitalized
    }

    private var isLatest: Bool { key >= String(PlayStats.dayKey(Date()).prefix(key.count)) }
    private var isFirst: Bool {
        guard let s = stats.store.since else { return true }
        return key <= String(PlayStats.dayKey(s).prefix(key.count))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Picker("Период", selection: $period) { ForEach(Period.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                HStack {
                    arrow("chevron.left", off: isFirst) { move(-1) }
                    Spacer()
                    Text(title).font(.title3.weight(.bold))
                    Spacer()
                    arrow("chevron.right", off: isLatest) { move(1) }
                }
                if report.total < 60 {
                    ContentUnavailableView("Пока пусто", systemImage: "chart.bar.fill",
                                           description: Text("Включи музыку: через пару минут здесь появятся артисты, жанры и время."))
                } else {
                    hero
                    if !report.artists.isEmpty { list("Артисты", report.artists, round: true) }
                    if !report.tracks.isEmpty { list("Треки", report.tracks, round: false) }
                    if !report.genres.isEmpty { genres }
                }
                if let s = stats.store.since {
                    Text("Считаю с \(s.formatted(.dateTime.day().month(.wide).year().locale(Locale(identifier: "ru_RU")))). Время в приложении «Музыка» и других сюда не входит.")
                        .font(.footnote).foregroundStyle(Theme.secondary)
                }
            }
            .padding(16)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .background(Color.black)
        .navigationTitle("Статистика")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: key) { report = stats.report(key) }
        .refreshable { report = stats.report(key) }
    }

    private var hero: some View {
        HStack(spacing: 12) {
            tile(Self.time(report.total), "всего")
            tile("\(report.days)", Self.plural(report.days, "день", "дня", "дней") + " с музыкой")
        }
    }

    private func tile(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(big).font(.system(size: 30, weight: .heavy)).minimumScaleFactor(0.6).lineLimit(1)
            Text(small).font(.subheadline).foregroundStyle(Theme.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
    }

    private func list(_ title: String, _ rows: [PlayStats.Row], round: Bool) -> some View {
        let top = rows.first?.seconds ?? 1
        return VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.weight(.heavy))
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                HStack(spacing: 12) {
                    Text("\(i + 1)").font(.system(size: 16, weight: .heavy).monospacedDigit())
                        .foregroundStyle(i == 0 ? Theme.accent : Theme.secondary).frame(width: 26)
                    Artwork(url: r.artworkURL, size: 48, corner: round ? 24 : 6, icon: round ? "person.fill" : "waveform")
                    VStack(alignment: .leading, spacing: 5) {
                        Text(r.name).font(.system(size: 16, weight: .semibold)).lineLimit(1)
                        if let d = r.detail { Text(d).font(.system(size: 13)).foregroundStyle(Theme.secondary).lineLimit(1) }
                        bar(r.seconds / top, i == 0)
                    }
                    Text(Self.time(r.seconds)).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.secondary)
                }
            }
        }
    }

    private var genres: some View {
        let sum = max(report.genres.reduce(0) { $0 + $1.seconds }, 1)
        return VStack(alignment: .leading, spacing: 14) {
            Text("Жанры").font(.title2.weight(.heavy))
            ForEach(Array(report.genres.enumerated()), id: \.offset) { i, r in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(r.name).font(.system(size: 16, weight: .semibold))
                        Spacer()
                        Text("\(Int((r.seconds / sum * 100).rounded())) %").font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.secondary)
                    }
                    bar(r.seconds / (report.genres.first?.seconds ?? 1), i == 0)
                }
            }
        }
    }

    private func bar(_ part: Double, _ first: Bool) -> some View {
        GeometryReader { g in
            Capsule().fill(.white.opacity(0.08))
            Capsule().fill(first ? Theme.accent : .white.opacity(0.45)).frame(width: max(4, g.size.width * min(part, 1)))
        }
        .frame(height: 5)
    }

    private func arrow(_ icon: String, off: Bool, _ action: @escaping () -> Void) -> some View {
        Button { Haptics.tap(); action() } label: { Image(systemName: icon).font(.title3.weight(.bold)).frame(width: 44, height: 44) }
            .foregroundStyle(.white)
            .opacity(off ? 0.2 : 1)
            .disabled(off)
    }

    private func move(_ n: Int) {
        // От первого числа, чтобы 31-е не перескакивало через короткий месяц.
        let first = Self.cal.date(from: Self.cal.dateComponents([.year, .month], from: date)) ?? date
        date = Self.cal.date(byAdding: period == .month ? .month : .year, value: n, to: first) ?? date
    }

    nonisolated static func time(_ s: Double) -> String {
        let m = Int(s / 60)
        return m < 60 ? "\(max(m, 1)) мин" : m % 60 == 0 ? "\(m / 60) ч" : "\(m / 60) ч \(m % 60) мин"
    }

    nonisolated static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let a = n % 100, b = n % 10
        if (11...14).contains(a) { return many }
        return b == 1 ? one : (2...4).contains(b) ? few : many
    }
}
