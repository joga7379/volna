import SwiftUI
import UniformTypeIdentifiers

// MARK: - Поиск (в стиле Apple Music: плитки категорий, недавние запросы)

struct SearchView: View {
    enum Scope: String, CaseIterable { case music = "Музыка", radio = "Радио", podcasts = "Подкасты", books = "Книги", mine = "Моё" }

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.isWide) private var isWide
    @State private var query = ""
    @State private var scope: Scope = .music
    @State private var tracks: [Track] = []
    @State private var shows: [PodcastShow] = []
    @State private var books: [AudiobookRef] = []
    @State private var albums: [ArchiveAlbum] = []
    @State private var errors: [String] = []
    @State private var searching = false
    @State private var recent: [String] = UserDefaults.standard.stringArray(forKey: "recentSearches") ?? []
    // Обложки для плиток и витрины подкастов/книг
    @State private var chartArt: [String: URL] = [:]
    @State private var topShows: [PodcastShow] = []
    @State private var topBooks: [AudiobookRef] = []
    @State private var amAlbums: [AMAlbum] = []
    @State private var amShelf: [AMAlbum] = []

    struct Cat: Identifiable { let name: String; let icon: String; let color: Color; var id: String { name } }

    private let genres: [Cat] = [
        Cat(name: "Hip-Hop/Rap", icon: "music.mic", color: Color(red: 0.95, green: 0.33, blue: 0.40)),
        Cat(name: "Electronic", icon: "bolt.fill", color: Color(red: 0.30, green: 0.55, blue: 0.98)),
        Cat(name: "Lo-Fi", icon: "cup.and.saucer.fill", color: Color(red: 0.55, green: 0.45, blue: 0.85)),
        Cat(name: "Pop", icon: "sparkles", color: Color(red: 0.98, green: 0.55, blue: 0.75)),
        Cat(name: "Rock", icon: "guitars.fill", color: Color(red: 0.85, green: 0.35, blue: 0.20)),
        Cat(name: "R&B/Soul", icon: "heart.fill", color: Color(red: 0.75, green: 0.30, blue: 0.55)),
        Cat(name: "House", icon: "house.fill", color: Color(red: 0.20, green: 0.75, blue: 0.65)),
        Cat(name: "Techno", icon: "dial.high.fill", color: Color(red: 0.35, green: 0.35, blue: 0.45)),
        Cat(name: "Trap", icon: "speaker.wave.3.fill", color: Color(red: 0.90, green: 0.60, blue: 0.15)),
        Cat(name: "Jazz", icon: "music.quarternote.3", color: Color(red: 0.70, green: 0.55, blue: 0.30)),
        Cat(name: "Ambient", icon: "cloud.fill", color: Color(red: 0.40, green: 0.65, blue: 0.80)),
        Cat(name: "Classical", icon: "pianokeys", color: Color(red: 0.55, green: 0.50, blue: 0.40))
    ]

    private var columns: [GridItem] { [GridItem(.adaptive(minimum: isWide ? 220 : 160), spacing: 14)] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                scopeChips
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    browse
                } else {
                    results
                }
            }
            .padding(.vertical, 8)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Color.black)
        .navigationTitle("Поиск")
        .searchable(text: $query, prompt: prompt)
        .onSubmit(of: .search) { remember(query) }
        .task(id: "\(query)|\(scope.rawValue)") {
            // Небольшая задержка, чтобы не дёргать API на каждую букву.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await search()
        }
        .task { await loadBrowse() }
    }

    private var prompt: String {
        switch scope {
        case .music: return settings.appleMusicEnabled ? "Артисты, песни, альбомы" : "Трек, артист, жанр, настроение"
        case .radio: return "Станция или жанр"
        case .podcasts: return "Подкаст или тема"
        case .books: return "Автор или название"
        case .mine: return "В моей медиатеке"
        }
    }

    private var scopeChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Scope.allCases, id: \.self) { s in
                    Chip(title: s.rawValue, selected: s == scope) { withAnimation(.snappy) { scope = s } }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: Витрина (пустой запрос)

    @ViewBuilder
    private var browse: some View {
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Недавние").font(.system(size: 20, weight: .heavy))
                    Spacer()
                    Button("Очистить") { recent = []; UserDefaults.standard.removeObject(forKey: "recentSearches") }
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.accent)
                }
                FlowChips(items: Array(recent.prefix(8))) { query = $0 }
            }
            .padding(.horizontal, 16)
        }
        switch scope {
        case .music: musicTiles
        case .radio: radioTiles
        case .podcasts: mediaGrid(shows: topShows, books: [])
        case .books:
            if !amShelf.isEmpty { amAlbumGrid("Аудиокниги и спектакли · Apple Music", amShelf) }
            mediaGrid(shows: [], books: topBooks)
        case .mine:
            Text("Ищи по названию или артисту среди всего, что уже есть в твоей медиатеке.")
                .font(.subheadline).foregroundStyle(Theme.secondary).padding(.horizontal, 16)
        }
    }

    private var musicTiles: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Обзор").font(.system(size: 24, weight: .heavy)).padding(.horizontal, 16)
            LazyVGrid(columns: columns, spacing: 14) {
                if settings.appleMusicEnabled {
                    tile("Топ России", "chart.line.uptrend.xyaxis", Color(red: 0.93, green: 0.22, blue: 0.30),
                         image: chartArt["ru"], spec: CollectionSpec(kind: .amChart("ru")))
                    tile("Топ мира", "globe", Color(red: 0.85, green: 0.70, blue: 0.20),
                         image: chartArt["us"], spec: CollectionSpec(kind: .amChart("us")))
                }
                tile("Радар новинок", "dot.radiowaves.up.forward", Color(red: 0.25, green: 0.70, blue: 0.45),
                     image: nil, spec: CollectionSpec(kind: .newReleases))
                tile("Открытия недели", "sparkles", Color(red: 0.45, green: 0.40, blue: 0.95),
                     image: nil, spec: CollectionSpec(kind: .discovery))
                scopeTile("Радио", "antenna.radiowaves.left.and.right", Color(red: 0.95, green: 0.45, blue: 0.25), .radio)
                scopeTile("Подкасты", "mic.fill", Color(red: 0.60, green: 0.30, blue: 0.80), .podcasts)
                scopeTile("Аудиокниги", "book.fill", Color(red: 0.25, green: 0.55, blue: 0.75), .books)
                ForEach(genres) { g in
                    tile(g.name, g.icon, g.color, image: nil, spec: CollectionSpec(kind: .mix(g.name)))
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var radioTiles: some View {
        let tags: [Cat] = [
            Cat(name: "Хиты", icon: "hits", color: .pink), Cat(name: "Поп", icon: "pop", color: .orange),
            Cat(name: "Рок", icon: "rock", color: .red), Cat(name: "Хип-хоп", icon: "hiphop", color: .purple),
            Cat(name: "Электроника", icon: "electronic", color: .blue), Cat(name: "Дип-хаус", icon: "deep house", color: .teal),
            Cat(name: "Джаз", icon: "jazz", color: .brown), Cat(name: "Чилл", icon: "chillout", color: .mint),
            Cat(name: "Русское", icon: "russian", color: .indigo), Cat(name: "Классика", icon: "classical", color: .gray),
            Cat(name: "Метал", icon: "metal", color: Color(white: 0.3)), Cat(name: "Новости", icon: "news", color: .cyan)
        ]
        return VStack(alignment: .leading, spacing: 14) {
            Text("Жанры радио").font(.system(size: 24, weight: .heavy)).padding(.horizontal, 16)
            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(tags) { t in
                    // в icon здесь лежит тег станции
                    tile(t.name, "antenna.radiowaves.left.and.right", t.color, image: nil, spec: CollectionSpec(kind: .radio(t.icon)))
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func mediaGrid(shows: [PodcastShow], books: [AudiobookRef]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(shows.isEmpty ? "Популярные аудиокниги" : "Топ подкастов").font(.system(size: 24, weight: .heavy)).padding(.horizontal, 16)
            if shows.isEmpty && books.isEmpty {
                ProgressView().frame(maxWidth: .infinity).padding()
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: isWide ? 170 : 150), spacing: 14, alignment: .top)], spacing: 18) {
                ForEach(shows) { s in
                    NavigationLink(value: CollectionSpec(kind: .podcast(s))) {
                        MediaCard(title: s.title, subtitle: s.author, url: s.artworkURL, icon: "mic.fill", size: isWide ? 170 : 150)
                    }
                    .buttonStyle(PressScale())
                }
                ForEach(books) { b in
                    NavigationLink(value: CollectionSpec(kind: .audiobook(b))) {
                        MediaCard(title: b.title, subtitle: b.author, url: b.artworkURL, icon: "book.fill", size: isWide ? 170 : 150)
                    }
                    .buttonStyle(PressScale())
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func amAlbumGrid(_ title: String, _ list: [AMAlbum]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.system(size: 24, weight: .heavy)).padding(.horizontal, 16)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: isWide ? 170 : 150), spacing: 14, alignment: .top)], spacing: 18) {
                ForEach(list) { a in
                    NavigationLink(value: CollectionSpec(kind: .amAlbum(a))) {
                        MediaCard(title: a.title, subtitle: a.artist, url: a.artworkURL, icon: "book.fill", size: isWide ? 170 : 150)
                    }
                    .buttonStyle(PressScale())
                }
            }
            .padding(.horizontal, 16)
        }
    }

    /// Плитка категории: цвет, крупное название, повёрнутая обложка или значок.
    private func tile(_ title: String, _ icon: String, _ color: Color, image: URL?, spec: CollectionSpec) -> some View {
        NavigationLink(value: spec) { TileFace(title: title, icon: icon, color: color, image: image) }
            .buttonStyle(PressScale())
    }

    private func scopeTile(_ title: String, _ icon: String, _ color: Color, _ s: Scope) -> some View {
        Button { withAnimation(.snappy) { scope = s } } label: {
            TileFace(title: title, icon: icon, color: color, image: nil)
        }
        .buttonStyle(PressScale())
    }

    private func loadBrowse() async {
        if settings.appleMusicEnabled && chartArt.isEmpty {
            for cc in ["ru", "us"] {
                if let art = (try? await Catalog.appleMusic.chart(cc, limit: 3))?.first?.artworkURL { chartArt[cc] = art }
            }
        }
        if topShows.isEmpty { topShows = await Catalog.podcasts.top() }
        if settings.appleMusicEnabled && amShelf.isEmpty { amShelf = await Catalog.appleMusic.audiobookShelf() }
        if topBooks.isEmpty {
            let ru = (try? await Catalog.books.russian()) ?? []
            let latest = (try? await Catalog.books.latest()) ?? []
            topBooks = Array((ru + latest).prefix(40))
        }
    }

    private func remember(_ q: String) {
        let t = q.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return }
        recent.removeAll { $0.caseInsensitiveCompare(t) == .orderedSame }
        recent.insert(t, at: 0)
        if recent.count > 12 { recent = Array(recent.prefix(12)) }
        UserDefaults.standard.set(recent, forKey: "recentSearches")
    }

    // MARK: Результаты

    @ViewBuilder
    private var results: some View {
        ForEach(errors, id: \.self) { ErrorBanner(text: $0).padding(.horizontal, 16) }
        if searching && tracks.isEmpty && shows.isEmpty && books.isEmpty && albums.isEmpty && amAlbums.isEmpty {
            ProgressView().frame(maxWidth: .infinity).padding(40)
        } else if !searching && tracks.isEmpty && shows.isEmpty && books.isEmpty && albums.isEmpty && amAlbums.isEmpty {
            ContentUnavailableView.search(text: query)
        }
        if !tracks.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(scope == .radio ? "Станции" : "Песни").font(.system(size: 20, weight: .heavy)).padding(.horizontal, 16)
                LazyVStack(spacing: 4) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                        TrackRow(track: t, context: tracks, index: i, contextID: "search")
                            .padding(.horizontal, 16)
                            .simultaneousGesture(TapGesture().onEnded { remember(query) })
                    }
                }
            }
        }
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Альбомы нетлейблов").font(.system(size: 20, weight: .heavy)).padding(.horizontal, 16)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(albums.prefix(12)) { a in
                            NavigationLink(value: CollectionSpec(kind: .archive(a))) {
                                MediaCard(title: a.title, subtitle: a.creator, url: a.artworkURL, icon: "opticaldisc.fill", size: 140)
                            }
                            .buttonStyle(PressScale())
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
        if !amAlbums.isEmpty { amAlbumGrid("Apple Music", amAlbums) }
        if !shows.isEmpty { mediaGrid(shows: shows, books: []) }
        if !books.isEmpty { mediaGrid(shows: [], books: books) }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        errors = []
        guard !q.isEmpty else { tracks = []; shows = []; books = []; albums = []; amAlbums = []; return }
        searching = true
        defer { searching = false }
        tracks = []; shows = []; books = []; albums = []; amAlbums = []
        do {
            switch scope {
            case .music:
                let ia = Catalog.archive
                async let arch = try? ia.albums(matching: q)
                let r = await Catalog.search(q)
                tracks = r.tracks
                errors = r.errors
                albums = await arch ?? []
            case .radio:
                let byName = (try? await Catalog.radio.search(q)) ?? []
                let byTag = (try? await Catalog.radio.byTag(q)) ?? []
                tracks = Catalog.interleave([byTag, byName])
            case .podcasts:
                shows = try await Catalog.podcasts.search(q)
            case .books:
                if settings.appleMusicEnabled {
                    amAlbums = (try? await Catalog.appleMusic.searchAlbums("\(q) аудиокнига", limit: 20)) ?? []
                    if amAlbums.isEmpty { amAlbums = (try? await Catalog.appleMusic.searchAlbums(q, limit: 20)) ?? [] }
                }
                books = (try? await Catalog.books.search(q)) ?? []
            case .mine:
                let lower = q.lowercased()
                tracks = library.tracks.values.filter {
                    $0.title.lowercased().contains(lower) || $0.artist.lowercased().contains(lower)
                }
            }
        } catch {
            if !Task.isCancelled { errors.append(error.localizedDescription) }
        }
    }
}

/// Лицевая сторона плитки категории.
struct TileFace: View {
    let title: String
    let icon: String
    let color: Color
    let image: URL?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [color, color.opacity(0.75)], startPoint: .topLeading, endPoint: .bottomTrailing)
            GeometryReader { g in
                Group {
                    if let image {
                        AsyncImage(url: image) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                            .frame(width: g.size.height * 0.85, height: g.size.height * 0.85)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                    } else {
                        Image(systemName: icon)
                            .font(.system(size: g.size.height * 0.5, weight: .black))
                            .foregroundStyle(.black.opacity(0.22))
                    }
                }
                .rotationEffect(.degrees(22))
                .position(x: g.size.width - g.size.height * 0.28, y: g.size.height * 0.42)
            }
            Text(title)
                .font(.system(size: 19, weight: .heavy))
                .foregroundStyle(.white)
                .lineLimit(2)
                .shadow(color: .black.opacity(0.25), radius: 6)
                .padding(14)
        }
        .aspectRatio(1.6, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }
}

/// Чипы с переносом строк.
struct FlowChips: View {
    let items: [String]
    let action: (String) -> Void
    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 8)], alignment: .leading, spacing: 8) {
            ForEach(items, id: \.self) { i in Chip(title: i) { action(i) } }
        }
    }
}

// MARK: - Медиатека

struct LibraryView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var settings: AppSettings
    @State private var amPlaylists: [AMPlaylist] = []
    @State private var importing = false
    @State private var newPlaylist = false
    @State private var playlistName = ""

    var body: some View {
        List {
            Section {
                link(.favorites, library.favoriteTracks.count)
                if !library.inProgress.isEmpty { link(.inProgress, library.inProgress.count) }
                link(.offline, library.offlineTracks.count)
                link(.local, library.localTracks.count)
                link(.recents, library.recentTracks.count)
                NavigationLink { StatsView() } label: {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8).fill(Theme.accent.gradient)
                            Image(systemName: "chart.bar.fill").font(.system(size: 18, weight: .bold)).foregroundStyle(.black.opacity(0.75))
                        }
                        .frame(width: 44, height: 44)
                        Text("Статистика").font(.system(size: 16, weight: .semibold))
                    }
                }
            } footer: {
                Text("На устройстве: \(ByteCountFormatter.string(fromByteCount: library.offlineBytes, countStyle: .file))")
            }
            .listRowBackground(Theme.card)

            Section {
                ForEach(library.playlists) { p in
                    link(.playlist(p.id), p.trackIDs.count)
                }
                .onDelete { idx in
                    let ids = idx.map { library.playlists[$0].id }
                    for id in ids { library.deletePlaylist(id) }
                }
                Button { newPlaylist = true } label: {
                    Label("Новый плейлист", systemImage: "plus").foregroundStyle(Theme.accent)
                }
            } header: { Text("Плейлисты") }
            .listRowBackground(Theme.card)

            if settings.appleMusicEnabled, !amPlaylists.isEmpty {
                Section {
                    ForEach(amPlaylists) { link(.amLibrary($0), $0.count) }
                } header: { Text("Apple Music") }
                .listRowBackground(Theme.card)
            }

            Section {
                Button { importing = true } label: {
                    Label("Добавить свои файлы", systemImage: "square.and.arrow.down").foregroundStyle(Theme.accent)
                }
            } footer: {
                Text("MP3, M4A, WAV, FLAC из «Файлов», iCloud Drive или AirDrop.")
            }
            .listRowBackground(Theme.card)
        }
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .navigationTitle("Медиатека")
        .task(id: settings.appleMusicEnabled) { await loadAppleMusic() }
        .refreshable { await loadAppleMusic() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await library.importFiles(urls) } }
        }
        .alert("Новый плейлист", isPresented: $newPlaylist) {
            TextField("Название", text: $playlistName)
            Button("Создать") {
                let name = playlistName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { library.createPlaylist(name) }
                playlistName = ""
            }
            Button("Отмена", role: .cancel) { playlistName = "" }
        }
    }

    private func loadAppleMusic() async {
        guard settings.appleMusicEnabled else { amPlaylists = []; return }
        if !AMLibrary.allowed { _ = await AppleMusicEngine.authorize() }
        amPlaylists = await AMLibrary.playlists()
    }

    private func link(_ kind: CollectionSpec.Kind, _ count: Int) -> some View {
        let spec = CollectionSpec(kind: kind)
        return NavigationLink(value: spec) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8).fill(spec.tint.gradient)
                    Image(systemName: spec.icon).font(.system(size: 18, weight: .bold)).foregroundStyle(.black.opacity(0.75))
                }
                .frame(width: 44, height: 44)
                Text(spec.title(library)).font(.system(size: 16, weight: .semibold))
                Spacer()
                Text("\(count)").foregroundStyle(Theme.secondary)
            }
        }
    }
}

// MARK: - Ассистент

struct AssistantView: View {
    @EnvironmentObject private var assistant: Assistant
    @EnvironmentObject private var voice: Voice
    @State private var text = ""
    @FocusState private var focused: Bool

    private let suggestions = ["Похожее на текущий", "Бодрый сет на 30 минут", "Лоу-фай для работы", "Жёсткий фонк", "Что сейчас играет?"]

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(assistant.messages) { m in bubble(m).id(m.id) }
                        if assistant.isThinking {
                            HStack(spacing: 8) { ProgressView(); Text("Думаю…").foregroundStyle(.secondary) }
                                .id("thinking")
                        }
                    }
                    .padding()
                }
                .onChange(of: assistant.messages.count) {
                    withAnimation { proxy.scrollTo(assistant.messages.last?.id, anchor: .bottom) }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack { ForEach(suggestions, id: \.self) { s in Chip(title: s) { send(s) } } }
                    .padding(.horizontal)
            }
            .padding(.vertical, 6)

            if voice.isListening {
                Text(voice.transcript.isEmpty ? "Слушаю…" : voice.transcript)
                    .font(.callout).foregroundStyle(Theme.accent)
                    .padding(.horizontal).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let err = voice.error { ErrorBanner(text: err).padding(.horizontal) }

            HStack(spacing: 10) {
                TextField("Сообщение для ассистента", text: $text, axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focused)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 20).fill(Theme.card))
                    .onSubmit { send(text) }
                Button {
                    if voice.isListening { voice.stop() }
                    else { Task { await voice.start { send($0) } } }
                } label: {
                    Image(systemName: voice.isListening ? "stop.fill" : "mic.fill")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 42, height: 42)
                        .background(Circle().fill(voice.isListening ? Color.red : Theme.card))
                        .foregroundStyle(voice.isListening ? .white : Theme.accent)
                        .symbolEffect(.pulse, isActive: voice.isListening)
                }
                if !text.isEmpty {
                    Button { send(text) } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 17, weight: .bold))
                            .frame(width: 42, height: 42)
                            .background(Circle().fill(Theme.accent))
                            .foregroundStyle(.black)
                    }
                }
            }
            .padding(.horizontal).padding(.bottom, 8)
        }
        .background(Color.black)
        .navigationTitle("Ассистент")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { assistant.reset() } label: { Image(systemName: "trash") }
            }
        }
    }

    private func send(_ s: String) {
        let msg = s
        text = ""
        focused = false
        Task { await assistant.send(msg) }
    }

    @ViewBuilder
    private func bubble(_ m: Assistant.Message) -> some View {
        switch m.role {
        case .user:
            HStack {
                Spacer(minLength: 50)
                Text(m.text)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Theme.accent))
                    .foregroundStyle(.black)
            }
        case .assistant:
            HStack {
                Text(m.text)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Theme.card))
                Spacer(minLength: 50)
            }
        case .action:
            Text(m.text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().stroke(Theme.accent.opacity(0.4)))
        }
    }
}

// MARK: - Настройки

struct SettingsView: View {
    @EnvironmentObject private var settings: AppSettings
    @Environment(\.dismiss) private var dismiss
    @State private var amStatus: String?
    @State private var amChecking = false

    var body: some View {
        Form {
            Section {
                Picker("Модель от", selection: $settings.aiProvider) {
                    ForEach(AppSettings.AIProvider.allCases) { Text($0.title).tag($0) }
                }
                TextField("Модель", text: $settings.aiModel)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Ключ API", text: $settings.aiKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Toggle("Озвучивать ответы", isOn: $settings.speakReplies)
            } header: { Text("Ассистент") } footer: {
                Text("Ключ для \(settings.aiProvider.title): \(settings.aiProvider.keyHint). У каждого провайдера свой ключ, все хранятся только на этом iPhone, в Keychain.")
            }

            Section {
                Toggle("Apple Music", isOn: $settings.appleMusicEnabled)
                    .onChange(of: settings.appleMusicEnabled) { if settings.appleMusicEnabled { checkAppleMusic() } }
                if settings.appleMusicEnabled {
                    HStack {
                        if amChecking { ProgressView() }
                        Text(amStatus ?? "Проверяю доступ…")
                            .foregroundStyle(amStatus == "Подключено: полные треки по твоей подписке" ? Theme.accent : Theme.secondary)
                    }
                    Button("Проверить ещё раз") { checkAppleMusic() }
                }
            } header: { Text("Apple Music") } footer: {
                Text("Полный каталог Apple Music — российская и западная музыка — по твоей подписке. Играет системный плеер iOS, ключи не нужны. У друзей без подписки треки Apple Music не играют.")
            }
            .onAppear { if settings.appleMusicEnabled { checkAppleMusic() } }

            SoundSection()

            BackupSection()

            Section {
                SecureField("Audius API key", text: $settings.audiusAPIKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Audius Bearer token", text: $settings.audiusBearer)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("Источники") } footer: {
                Text("Audius: api.audius.co/plans → Create API Key, вставь API Key и Bearer Token. Остальные источники работают без ключей.")
            }
            .listRowBackground(Theme.card)

            Section("Источники и версия") {
                LabeledContent("Версия", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                LabeledContent("Сборка", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")
                Link("Получить ключ Audius", destination: URL(string: "https://api.audius.co/plans")!)
                Link("Audius", destination: URL(string: "https://audius.co")!)
                Link("Internet Archive", destination: URL(string: "https://archive.org/details/netlabels")!)
                Link("Radio Browser", destination: URL(string: "https://www.radio-browser.info")!)
                Link("LibriVox", destination: URL(string: "https://librivox.org")!)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .navigationTitle("Настройки")

        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() }.fontWeight(.semibold) }
        }
    }
}

extension SettingsView {
    func checkAppleMusic() {
        amChecking = true
        Task {
            let err = await AppleMusicEngine.authorize()
            amStatus = err ?? "Подключено: полные треки по твоей подписке"
            amChecking = false
        }
    }
}
