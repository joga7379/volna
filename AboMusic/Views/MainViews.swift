import SwiftUI
import UniformTypeIdentifiers

// MARK: - Главная

struct HomeView: View {
    @EnvironmentObject private var library: Library
    @State private var genre = "Hip-Hop/Rap"
    @State private var audiusTrending: [Track] = []
    @State private var jamendoPopular: [Track] = []
    @State private var errors: [String] = []
    @State private var loading = false

    private let genres = ["Hip-Hop/Rap", "Electronic", "Lo-Fi", "Trap", "House", "Pop", "R&B/Soul", "Rock", "Ambient", "Techno"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !library.recentTracks.isEmpty {
                    section("Недавнее") { TrackCarousel(tracks: Array(library.recentTracks.prefix(15))) }
                }
                VStack(alignment: .leading, spacing: 12) {
                    title("В тренде на Audius")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(genres, id: \.self) { g in
                                Chip(title: g, selected: g == genre) { genre = g }
                            }
                        }
                        .padding(.horizontal)
                    }
                    if loading && audiusTrending.isEmpty {
                        ProgressView().frame(maxWidth: .infinity).padding()
                    } else {
                        TrackCarousel(tracks: audiusTrending)
                    }
                }
                if !jamendoPopular.isEmpty {
                    section("Популярное на Jamendo") {
                        LazyVStack(spacing: 10) {
                            ForEach(Array(jamendoPopular.prefix(12).enumerated()), id: \.element.id) { i, t in
                                TrackRow(track: t, context: jamendoPopular, index: i)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
                ForEach(errors, id: \.self) { ErrorBanner(text: $0).padding(.horizontal) }
            }
            .padding(.vertical)
        }
        .navigationTitle("АбоМьюзик")
        .refreshable { await load() }
        .task { if audiusTrending.isEmpty { await load() } }
        .onChange(of: genre) { Task { await loadAudius() } }
    }

    private func title(_ s: String) -> some View {
        Text(s).font(.title3.weight(.bold)).padding(.horizontal)
    }

    private func section<C: View>(_ t: String, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 12) { title(t); content() }
    }

    private func load() async {
        loading = true
        errors = []
        async let a: Void = loadAudius()
        async let j: Void = loadJamendo()
        _ = await (a, j)
        loading = false
    }

    private func loadAudius() async {
        do { audiusTrending = try await Catalog.audius.trending(genre: genre) }
        catch { errors.append("Audius: \(error.localizedDescription)") }
    }

    private func loadJamendo() async {
        do { jamendoPopular = try await Catalog.jamendo.popular() }
        catch { errors.append("Jamendo: \(error.localizedDescription)") }
    }
}

// MARK: - Поиск

struct SearchView: View {
    enum Scope: String, CaseIterable { case all = "Везде", audius = "Audius", jamendo = "Jamendo", mine = "Моё" }

    @EnvironmentObject private var library: Library
    @State private var query = ""
    @State private var scope: Scope = .all
    @State private var results: [Track] = []
    @State private var errors: [String] = []
    @State private var searching = false

    var body: some View {
        List {
            Picker("Где искать", selection: $scope) {
                ForEach(Scope.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)

            ForEach(errors, id: \.self) { ErrorBanner(text: $0) }

            if searching {
                ProgressView().frame(maxWidth: .infinity)
            } else if results.isEmpty && !query.isEmpty {
                ContentUnavailableView.search(text: query)
            } else if results.isEmpty {
                ContentUnavailableView("Найди музыку", systemImage: "magnifyingglass",
                                       description: Text("Audius — независимые артисты и биты, Jamendo — музыка под Creative Commons."))
            }
            ForEach(Array(results.enumerated()), id: \.element.id) { i, t in
                TrackRow(track: t, context: results, index: i)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Поиск")
        .searchable(text: $query, prompt: "Трек, артист, жанр, настроение")
        .task(id: "\(query)|\(scope.rawValue)") {
            // Небольшая задержка, чтобы не дёргать API на каждую букву.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await search()
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { results = []; errors = []; return }
        if scope == .mine {
            let lower = q.lowercased()
            results = library.tracks.values.filter {
                $0.title.lowercased().contains(lower) || $0.artist.lowercased().contains(lower)
            }
            errors = []
            return
        }
        searching = true
        let sources: Set<TrackSource> = switch scope {
            case .audius: [.audius]
            case .jamendo: [.jamendo]
            default: [.audius, .jamendo]
        }
        let r = await Catalog.search(q, sources: sources)
        guard !Task.isCancelled else { return }
        results = r.tracks
        errors = r.errors
        searching = false
    }
}

// MARK: - Медиатека

struct LibraryView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @State private var importing = false
    @State private var newPlaylist = false
    @State private var playlistName = ""

    var body: some View {
        List {
            Section {
                link("Избранное", "heart.fill", library.favoriteTracks)
                link("На устройстве", "arrow.down.circle.fill", library.offlineTracks)
                link("Мои файлы", "folder.fill", library.localTracks)
                link("Недавнее", "clock.fill", library.recentTracks)
            } footer: {
                Text("Занято на устройстве: \(ByteCountFormatter.string(fromByteCount: library.offlineBytes, countStyle: .file))")
            }

            Section {
                ForEach(library.playlists) { p in
                    NavigationLink {
                        PlaylistView(playlistID: p.id)
                    } label: {
                        Label {
                            VStack(alignment: .leading) {
                                Text(p.name)
                                Text("\(p.trackIDs.count) треков").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "music.note.list").foregroundStyle(Theme.accent) }
                    }
                }
                .onDelete { idx in
                    let ids = idx.map { library.playlists[$0].id }
                    for id in ids { library.deletePlaylist(id) }
                }
                Button { newPlaylist = true } label: { Label("Новый плейлист", systemImage: "plus") }
            } header: { Text("Плейлисты") }

            Section {
                Button { importing = true } label: { Label("Добавить свои файлы", systemImage: "square.and.arrow.down") }
            } footer: {
                Text("MP3, M4A, WAV, FLAC из «Файлов», iCloud Drive или AirDrop.")
            }
        }
        .navigationTitle("Медиатека")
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

    private func link(_ title: String, _ icon: String, _ tracks: [Track]) -> some View {
        NavigationLink {
            TrackListView(title: title, tracks: tracks)
        } label: {
            HStack {
                Label(title, systemImage: icon).foregroundStyle(.primary)
                    .symbolRenderingMode(.monochrome)
                Spacer()
                Text("\(tracks.count)").foregroundStyle(.secondary)
            }
        }
        .tint(Theme.accent)
    }
}

struct TrackListView: View {
    let title: String
    let tracks: [Track]
    @EnvironmentObject private var player: Player

    var body: some View {
        List {
            if tracks.isEmpty {
                ContentUnavailableView("Пусто", systemImage: "music.note")
            } else {
                HStack {
                    Button { player.shuffle = false; player.play(tracks) } label: {
                        Label("Слушать", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    Button { player.shuffle = true; player.play(tracks, startAt: Int.random(in: 0..<tracks.count)) } label: {
                        Label("Вперемешку", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .tint(Theme.accent)
                .listRowSeparator(.hidden)
            }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                TrackRow(track: t, context: tracks, index: i)
            }
        }
        .listStyle(.plain)
        .navigationTitle(title)
    }
}

struct PlaylistView: View {
    let playlistID: UUID
    @EnvironmentObject private var library: Library

    var body: some View {
        if let p = library.playlists.first(where: { $0.id == playlistID }) {
            TrackListView(title: p.name, tracks: library.tracks(in: p))
        } else {
            ContentUnavailableView("Плейлист удалён", systemImage: "trash")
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

    var body: some View {
        Form {
            Section {
                Picker("Модель от", selection: $settings.aiProvider) {
                    ForEach(AppSettings.AIProvider.allCases) { Text($0.title).tag($0) }
                }
                .onChange(of: settings.aiProvider) { settings.aiModel = settings.aiProvider.defaultModel }
                TextField("Модель", text: $settings.aiModel)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Ключ API", text: $settings.aiKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Toggle("Озвучивать ответы", isOn: $settings.speakReplies)
            } header: { Text("Ассистент") } footer: {
                Text("Ключ хранится только на этом iPhone, в Keychain.")
            }

            Section {
                Toggle("Похожие после конца очереди", isOn: $settings.autoplaySimilar)
            } header: { Text("Воспроизведение") }

            Section {
                SecureField("Jamendo client_id", text: $settings.jamendoClientID)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Audius API key (необязательно)", text: $settings.audiusAPIKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("Источники") } footer: {
                Text("Без своего client_id Jamendo работает на тестовом ключе — получи бесплатный на devportal.jamendo.com. Скачать для офлайна можно только треки, которые артист разрешил скачивать.")
            }

            Section("О приложении") {
                LabeledContent("Версия", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                LabeledContent("Сборка", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")
                Link("Audius", destination: URL(string: "https://audius.co")!)
                Link("Jamendo", destination: URL(string: "https://www.jamendo.com")!)
            }
        }
        .navigationTitle("Настройки")
    }
}
