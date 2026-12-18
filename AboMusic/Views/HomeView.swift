import SwiftUI

struct HomeView: View {
    enum Filter: String, CaseIterable {
        case all = "Все", music = "Музыка", radio = "Радио", podcasts = "Подкасты", books = "Аудиокниги"
    }

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.isWide) private var isWide

    @State private var filter: Filter = .all
    @State private var genre = "Hip-Hop/Rap"
    @State private var audiusTrending: [Track] = []
    @State private var radioTop: [Track] = []
    @State private var radioWorld: [Track] = []
    @State private var hitsRu: [Track] = []
    @State private var hitsWest: [Track] = []
    @State private var amRu: [Track] = []
    @State private var amBooks: [AMAlbum] = []
    @State private var amWorld: [Track] = []
    @State private var shows: [PodcastShow] = []
    @State private var booksRu: [AudiobookRef] = []
    @State private var booksNew: [AudiobookRef] = []
    @State private var archiveAlbums: [ArchiveAlbum] = []
    /// Миксы и станции фиксируются при загрузке, а не пересчитываются на каждой перерисовке.
    @State private var mixGenres: [String] = []
    @State private var stationArtists: [Library.ArtistSeed] = []
    @State private var errors: [String] = []
    @State private var stationLoading: String?
    @State private var showSettings = false

    private let genres = ["Hip-Hop/Rap", "Electronic", "Lo-Fi", "Trap", "House", "Pop", "R&B/Soul", "Rock", "Ambient", "Techno", "Jazz", "Alternative"]
    private struct RadioTag: Identifiable { let name: String; let tag: String; var id: String { tag } }
    private let radioTags: [RadioTag] = [
        .init(name: "Поп", tag: "pop"), .init(name: "Рок", tag: "rock"), .init(name: "Хип-хоп", tag: "hiphop"),
        .init(name: "Электроника", tag: "electronic"), .init(name: "Джаз", tag: "jazz"), .init(name: "Лаунж", tag: "lounge"),
        .init(name: "Классика", tag: "classical"), .init(name: "Чилл", tag: "chillout"), .init(name: "Русское", tag: "russian"),
        .init(name: "Метал", tag: "metal"), .init(name: "Дип-хаус", tag: "deep house"), .init(name: "Новости", tag: "news")
    ]

    /// Чем шире экран, тем крупнее карточки (раскрытый iPhone Duo).
    private var card: CGFloat { (isWide || hSize == .regular) ? 180 : 150 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                chips
                switch filter {
                case .all: allContent
                case .music: musicContent
                case .radio: radioContent
                case .podcasts: podcastContent
                case .books:
            if settings.appleMusicEnabled && (force || amBooks.isEmpty) { amBooks = await Catalog.appleMusic.audiobookShelf() } bookContent
                }
                ForEach(errors, id: \.self) { ErrorBanner(text: $0).padding(.horizontal) }
                Spacer(minLength: 24)
            }
            .padding(.top, 8)
        }
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .navigationTitle("АбоМьюзик")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showSettings = true } label: { Image(systemName: "gearshape.fill") }
                    .accessibilityLabel("Настройки")
            }
        }
        .sheet(isPresented: $showSettings, onDismiss: { Task { await load(force: true) } }) {
            NavigationStack { SettingsView() }
                .presentationDetents([.large])
        }
        .refreshable { await load(force: true) }
        .task { await load(force: false) }
        .onChange(of: genre) {
            Task {
                audiusTrending = (try? await Catalog.audius.trending(genre: genre)) ?? audiusTrending
                await loadArchive()
            }
        }
        .onChange(of: filter) { Task { await load(force: false) } }
    }

    // MARK: Чипы

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases, id: \.self) { f in
                    Chip(title: f.rawValue, selected: f == filter) { withAnimation(.snappy) { filter = f } }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: Все

    @ViewBuilder
    private var appleMusicRows: some View {
        if settings.appleMusicEnabled {
            if !amRu.isEmpty {
                section("Apple Music · Топ России") { TrackCarousel(tracks: amRu, cardSize: card, contextID: "am:ru") }
            }
            if !amWorld.isEmpty {
                section("Apple Music · Топ мира") { TrackCarousel(tracks: amWorld, cardSize: card, contextID: "am:us") }
            }
        }
    }

    @ViewBuilder
    private var allContent: some View {
        if settings.audiusHeaders.isEmpty {
            setupCard
        }
        quickGrid
        appleMusicRows
        mixesSection
        stationsSection
        trendingSection
        if !radioTop.isEmpty {
            section("Радио сейчас", link: CollectionSpec(kind: .radio(nil))) {
                TrackCarousel(tracks: radioTop, cardSize: card * 0.8, contextID: "radio:home")
            }
        }
        archiveRow
        if !shows.isEmpty { showsRow(title: "Популярные подкасты", shows: Array(shows.prefix(15))) }
    }

    /// Подсказка: бесплатные ключи открывают каталоги полностью.
    private var setupCard: some View {
        Button { showSettings = true } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "key.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Theme.accent))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Подключи каталоги полностью").font(.system(size: 16, weight: .bold))
                    Text(setupText).font(.system(size: 13)).foregroundStyle(Theme.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14).fill(Theme.cardHi))
        }
        .buttonStyle(PressScale())
        .padding(.horizontal, 16)
    }

    private var setupText: String {
        "Audius — бесплатный ключ и токен (api.audius.co/plans), без них часть запросов режется. Вставь в Настройках."
    }

    private var quickGrid: some View {
        var tiles: [CollectionSpec] = [
            CollectionSpec(kind: .newReleases), CollectionSpec(kind: .discovery), CollectionSpec(kind: .favorites)
        ]
        if !library.inProgress.isEmpty { tiles.append(CollectionSpec(kind: .inProgress)) }
        tiles.append(CollectionSpec(kind: .radio(nil)))
        tiles += library.playlists.prefix(3).map { CollectionSpec(kind: .playlist($0.id)) }
        if tiles.count % 2 == 1 { tiles.append(CollectionSpec(kind: .recents)) }

        return LazyVGrid(columns: [GridItem(.adaptive(minimum: isWide ? 240 : 160), spacing: 8)], spacing: 8) {
            ForEach(tiles, id: \.self) { spec in
                NavigationLink(value: spec) { QuickTile(spec: spec) }
                    .buttonStyle(PressScale())
            }
        }
        .padding(.horizontal, 16)
    }

    private func computeMixGenres() -> [String] {
        var g = Array(library.topGenres.prefix(6))
        for d in ["Hip-Hop/Rap", "Electronic", "Lo-Fi", "Rock", "R&B/Soul", "Pop"] where g.count < 6 && !g.contains(d) { g.append(d) }
        return g
    }

    private func computeStations() -> [Library.ArtistSeed] {
        var artists = Array(library.topArtists.prefix(8))
        if artists.count < 6 {
            var seen = Set(artists.map(\.name))
            for t in audiusTrending where artists.count < 8 && seen.insert(t.artist).inserted {
                artists.append(Library.ArtistSeed(name: t.artist, seed: t))
            }
        }
        return artists
    }

    private var mixesSection: some View {
        section("Твои лучшие миксы") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(mixGenres, id: \.self) { g in
                        let spec = CollectionSpec(kind: .mix(g))
                        NavigationLink(value: spec) {
                            LabeledCover(title: "\(g): микс", subtitle: settings.appleMusicEnabled ? "Apple Music, Audius и нетлейблы" : "Audius и нетлейблы", tint: spec.tint,
                                         icon: "waveform", size: card)
                        }
                        .buttonStyle(PressScale())
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private var stationsSection: some View {
        let artists = stationArtists
        return Group {
            if !artists.isEmpty {
                section("Рекомендуемые станции") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(artists) { a in
                                Button { startStation(a.seed, name: a.name) } label: {
                                    ZStack(alignment: .topTrailing) {
                                        LabeledCover(title: a.name, subtitle: "Станция", tint: .white, icon: "person.fill",
                                                     imageURL: a.seed.artworkURL, size: card * 0.85, round: true)
                                        if stationLoading == a.name {
                                            ProgressView().padding(8).background(Circle().fill(.black.opacity(0.6)))
                                        } else {
                                            Text("РАДИО").font(.system(size: 9, weight: .black))
                                                .padding(.horizontal, 6).padding(.vertical, 3)
                                                .background(Capsule().fill(Theme.accent)).foregroundStyle(.black)
                                        }
                                    }
                                }
                                .buttonStyle(PressScale())
                            }
                        }
                        .padding(.horizontal, 16)
                    }
                }
            }
        }
    }

    private func startStation(_ seed: Track, name: String) {
        stationLoading = name
        Task {
            let list = await Catalog.station(seed: seed)
            stationLoading = nil
            player.playStation(list, context: "station:\(name)")
        }
    }

    private var trendingSection: some View {
        section("В тренде на Audius") {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(genres, id: \.self) { g in Chip(title: g, selected: g == genre) { genre = g } }
                    }
                    .padding(.horizontal, 16)
                }
                if audiusTrending.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding()
                } else {
                    TrackCarousel(tracks: audiusTrending, cardSize: card, contextID: "audius:\(genre)")
                }
            }
        }
    }

    // MARK: Музыка

    @ViewBuilder
    private var musicContent: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: isWide ? 240 : 160), spacing: 8)], spacing: 8) {
            NavigationLink(value: CollectionSpec(kind: .newReleases)) { QuickTile(spec: CollectionSpec(kind: .newReleases)) }
            NavigationLink(value: CollectionSpec(kind: .discovery)) { QuickTile(spec: CollectionSpec(kind: .discovery)) }
        }
        .buttonStyle(PressScale())
        .padding(.horizontal, 16)
        appleMusicRows
        mixesSection
        trendingSection
        archiveRow
    }

    // MARK: Internet Archive

    @ViewBuilder
    private var archiveRow: some View {
        if !archiveAlbums.isEmpty {
            section("Нетлейблы · \(genre)") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(archiveAlbums) { a in
                            NavigationLink(value: CollectionSpec(kind: .archive(a))) {
                                MediaCard(title: a.title, subtitle: a.creator, url: a.artworkURL, icon: "opticaldisc.fill", size: card)
                            }
                            .buttonStyle(PressScale())
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    private func loadArchive() async {
        archiveAlbums = (try? await Catalog.archive.albums(genre: Catalog.genreTag(for: genre))) ?? archiveAlbums
    }

    // MARK: Радио

    @ViewBuilder
    private var radioContent: some View {
        section("Жанры") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: isWide ? 200 : 150), spacing: 10)], spacing: 10) {
                ForEach(radioTags) { rt in
                    let spec = CollectionSpec(kind: .radio(rt.tag))
                    NavigationLink(value: spec) {
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 10).fill(spec.tint.gradient)
                            Text(rt.name).font(.system(size: 18, weight: .heavy)).foregroundStyle(.black).padding(12)
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 38, weight: .bold))
                                .foregroundStyle(.black.opacity(0.25))
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                .padding(10)
                        }
                        .frame(height: 96)
                    }
                    .buttonStyle(PressScale())
                }
            }
            .padding(.horizontal, 16)
        }
        if !hitsRu.isEmpty {
            section("Хиты России") { TrackCarousel(tracks: hitsRu, cardSize: card * 0.8, contextID: "radio:hits-ru") }
        }
        if !hitsWest.isEmpty {
            section("Западные хиты") { TrackCarousel(tracks: hitsWest, cardSize: card * 0.8, contextID: "radio:hits-west") }
        }
        stationList("Популярное в России", radioTop, id: "radio:ru")
        stationList("Популярное в мире", radioWorld, id: "radio:world")
    }

    private func stationList(_ title: String, _ list: [Track], id: String) -> some View {
        section(title) {
            if list.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding()
            } else {
                VStack(spacing: 4) {
                    ForEach(Array(list.prefix(20).enumerated()), id: \.element.id) { i, t in
                        TrackRow(track: t, context: list, index: i, contextID: id).padding(.horizontal, 16)
                    }
                }
            }
        }
    }

    // MARK: Подкасты

    @ViewBuilder
    private var podcastContent: some View {
        if !library.inProgress.filter({ $0.source == .podcast }).isEmpty {
            section("Продолжить") {
                TrackCarousel(tracks: library.inProgress.filter { $0.source == .podcast }, cardSize: card, contextID: "inprogress")
            }
        }
        if shows.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding()
        } else {
            section("Топ подкастов") { showGrid(shows) }
        }
        Text("Найти любой подкаст можно во вкладке «Поиск».")
            .font(.footnote).foregroundStyle(Theme.secondary).padding(.horizontal, 16)
    }

    private func showsRow(title: String, shows: [PodcastShow]) -> some View {
        section(title) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(shows) { s in
                        NavigationLink(value: CollectionSpec(kind: .podcast(s))) {
                            MediaCard(title: s.title, subtitle: s.author, url: s.artworkURL, icon: "mic.fill", size: card)
                        }
                        .buttonStyle(PressScale())
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    private func showGrid(_ shows: [PodcastShow]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: card, maximum: card + 40), spacing: 14, alignment: .top)], spacing: 18) {
            ForEach(shows) { s in
                NavigationLink(value: CollectionSpec(kind: .podcast(s))) {
                    MediaCard(title: s.title, subtitle: s.author, url: s.artworkURL, icon: "mic.fill", size: card)
                }
                .buttonStyle(PressScale())
            }
        }
        .padding(.horizontal, 16)
    }

    // MARK: Аудиокниги

    @ViewBuilder
    private var bookContent: some View {
        if !library.inProgress.filter({ $0.source == .audiobook }).isEmpty {
            section("Продолжить слушать") {
                TrackCarousel(tracks: library.inProgress.filter { $0.source == .audiobook }, cardSize: card, contextID: "inprogress")
            }
        }
        if settings.appleMusicEnabled && !amBooks.isEmpty {
            section("Аудиокниги и спектакли · Apple Music") {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(amBooks) { a in
                            NavigationLink(value: CollectionSpec(kind: .amAlbum(a))) {
                                MediaCard(title: a.title, subtitle: a.artist, url: a.artworkURL, icon: "book.fill", size: card)
                            }
                            .buttonStyle(PressScale())
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
        if !booksRu.isEmpty { bookRow("На русском", booksRu) }
        if !booksNew.isEmpty { bookRow("Новое в LibriVox", booksNew) }
        if booksRu.isEmpty && booksNew.isEmpty { ProgressView().frame(maxWidth: .infinity).padding() }
        Text(settings.appleMusicEnabled ? "Аудиокниги и спектакли Apple Music играют полностью по твоей подписке. Ниже — классика LibriVox." : "Включи Apple Music в настройках — появятся русские аудиокниги и спектакли. Ниже — классика LibriVox.")
            .font(.footnote).foregroundStyle(Theme.secondary).padding(.horizontal, 16)
    }

    private func bookRow(_ title: String, _ books: [AudiobookRef]) -> some View {
        section(title) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(books) { b in
                        NavigationLink(value: CollectionSpec(kind: .audiobook(b))) {
                            MediaCard(title: b.title, subtitle: b.author, url: b.artworkURL, icon: "book.fill", size: card)
                        }
                        .buttonStyle(PressScale())
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    // MARK: Общее

    private func section<C: View>(_ title: String, link: CollectionSpec? = nil, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                SectionTitle(text: title)
                if let link {
                    NavigationLink(value: link) {
                        Text("Все").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.secondary)
                    }
                    .padding(.trailing, 16)
                }
            }
            content()
        }
    }

    private func load(force: Bool) async {
        errors = []
        defer {
            if force || mixGenres.isEmpty { mixGenres = computeMixGenres() }
            if force || stationArtists.count < 6 { stationArtists = computeStations() }
        }
        switch filter {
        case .all, .music:
            if settings.appleMusicEnabled && (force || amRu.isEmpty) {
                amRu = (try? await Catalog.appleMusic.chart("ru")) ?? amRu
                amWorld = (try? await Catalog.appleMusic.chart("us")) ?? amWorld
            }
            if force || audiusTrending.isEmpty {
                do { audiusTrending = try await Catalog.audius.trending(genre: genre) }
                catch { errors.append("Audius: \(error.localizedDescription)") }
            }
            if force || archiveAlbums.isEmpty { await loadArchive() }
            if filter == .all {
                if force || radioTop.isEmpty { radioTop = (try? await Catalog.radio.top(countryCode: "RU")) ?? [] }
                if force || shows.isEmpty { shows = await Catalog.podcasts.top() }
            }
        case .radio:
            if force || radioTop.isEmpty {
                do { radioTop = try await Catalog.radio.top(countryCode: "RU") }
                catch { errors.append("Радио: \(error.localizedDescription)") }
            }
            if force || radioWorld.isEmpty { radioWorld = (try? await Catalog.radio.top()) ?? [] }
            if force || hitsRu.isEmpty { hitsRu = (try? await Catalog.radio.hitsRussia()) ?? [] }
            if force || hitsWest.isEmpty { hitsWest = (try? await Catalog.radio.hitsWest()) ?? [] }
        case .podcasts:
            if force || shows.isEmpty { shows = await Catalog.podcasts.top() }
        case .books:
            if force || booksRu.isEmpty { booksRu = (try? await Catalog.books.russian()) ?? [] }
            if force || booksNew.isEmpty {
                do { booksNew = try await Catalog.books.latest() }
                catch { errors.append("LibriVox: \(error.localizedDescription)") }
            }
        }
    }
}

/// Плитка быстрого доступа (сетка вверху главной).
struct QuickTile: View {
    let spec: CollectionSpec
    @EnvironmentObject private var library: Library

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                LinearGradient(colors: [spec.tint, spec.tint.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: spec.icon).font(.system(size: 22, weight: .bold)).foregroundStyle(.black.opacity(0.75))
            }
            .frame(width: 56, height: 56)
            Text(spec.title(library))
                .font(.system(size: 14, weight: .bold))
                .lineLimit(2)
                .foregroundStyle(.white)
            Spacer(minLength: 0)
        }
        .frame(height: 56)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.cardHi))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Карточка подкаста или книги.
struct MediaCard: View {
    let title: String
    let subtitle: String
    let url: URL?
    let icon: String
    var size: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Artwork(url: url, size: size, corner: 10, icon: icon)
            Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(2).foregroundStyle(.white)
            Text(subtitle).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
        }
        .frame(width: size, alignment: .leading)
    }
}
