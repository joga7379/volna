import SwiftUI
import UniformTypeIdentifiers

// MARK: - Поиск

struct SearchView: View {
    enum Scope: String, CaseIterable { case music = "Музыка", radio = "Радио", podcasts = "Подкасты", books = "Книги", mine = "Моё" }

    @EnvironmentObject private var library: Library
    @Environment(\.isWide) private var isWide
    @State private var query = ""
    @State private var scope: Scope = .music
    @State private var tracks: [Track] = []
    @State private var shows: [PodcastShow] = []
    @State private var books: [AudiobookRef] = []
    @State private var albums: [ArchiveAlbum] = []
    @State private var errors: [String] = []
    @State private var searching = false

    private let ideas = ["phonk", "lofi", "deep house", "trap beat", "jazz", "drum and bass", "ambient", "synthwave", "rock", "classical"]

    var body: some View {
        List {
            Picker("Где искать", selection: $scope) {
                ForEach(Scope.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.black)
            .listRowSeparator(.hidden)

            ForEach(errors, id: \.self) { ErrorBanner(text: $0).listRowBackground(Color.black) }

            if searching {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.black)
            } else if query.isEmpty {
                ideasView.listRowBackground(Color.black).listRowSeparator(.hidden)
            } else if tracks.isEmpty && shows.isEmpty && books.isEmpty && albums.isEmpty {
                ContentUnavailableView.search(text: query).listRowBackground(Color.black)
            }

            if !shows.isEmpty {
                ForEach(shows) { s in
                    NavigationLink(value: CollectionSpec(kind: .podcast(s))) {
                        resultRow(title: s.title, subtitle: s.author, url: s.artworkURL, icon: "mic.fill")
                    }
                    .listRowBackground(Color.black)
                }
            }
            if !albums.isEmpty {
                Section("Альбомы · Internet Archive") {
                    ForEach(albums.prefix(8)) { a in
                        NavigationLink(value: CollectionSpec(kind: .archive(a))) {
                            resultRow(title: a.title, subtitle: a.creator, url: a.artworkURL, icon: "opticaldisc.fill")
                        }
                        .listRowBackground(Color.black)
                    }
                }
            }
            if !books.isEmpty {
                ForEach(books) { b in
                    NavigationLink(value: CollectionSpec(kind: .audiobook(b))) {
                        resultRow(title: b.title, subtitle: "\(b.author) · \(b.language)", url: b.artworkURL, icon: "book.fill")
                    }
                    .listRowBackground(Color.black)
                }
            }
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                TrackRow(track: t, context: tracks, index: i, contextID: "search")
                    .listRowBackground(Color.black)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .navigationTitle("Поиск")
        .searchable(text: $query, prompt: prompt)
        .task(id: "\(query)|\(scope.rawValue)") {
            // Небольшая задержка, чтобы не дёргать API на каждую букву.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            await search()
        }
    }

    private var prompt: String {
        switch scope {
        case .music: return "Трек, артист, жанр, настроение"
        case .radio: return "Станция или жанр"
        case .podcasts: return "Название подкаста или тема"
        case .books: return "Автор или название (Толстой, Чехов…)"
        case .mine: return "В моей медиатеке"
        }
    }

    private var ideasView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Попробуй").font(.headline)
            FlowChips(items: ideas) { query = $0 }
        }
        .padding(.vertical, 8)
    }

    private func resultRow(title: String, subtitle: String, url: URL?, icon: String) -> some View {
        HStack(spacing: 14) {
            Artwork(url: url, size: 54, corner: 6, icon: icon)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 16, weight: .semibold)).lineLimit(2)
                Text(subtitle).font(.system(size: 14)).foregroundStyle(Theme.secondary).lineLimit(1)
            }
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        errors = []
        guard !q.isEmpty else { tracks = []; shows = []; books = []; albums = []; return }
        searching = true
        defer { searching = false }
        tracks = []; shows = []; books = []; albums = []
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
                books = try await Catalog.books.search(q)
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

            Section {
                Toggle("Похожие после конца очереди", isOn: $settings.autoplaySimilar)
            } header: { Text("Воспроизведение") }

            Section {
                SecureField("Jamendo client_id", text: $settings.jamendoClientID)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Audius API key", text: $settings.audiusAPIKey)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Audius Bearer token", text: $settings.audiusBearer)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("Источники") } footer: {
                Text("Audius: api.audius.co/plans → Create API Key, вставь API Key и Bearer Token. Jamendo — по желанию (devportal.jamendo.com). Internet Archive, радио, подкасты и аудиокниги работают без ключей.")
            }
            .listRowBackground(Theme.card)

            Section("Источники и версия") {
                LabeledContent("Версия", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
                LabeledContent("Сборка", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—")
                Link("Получить client_id Jamendo", destination: URL(string: "https://devportal.jamendo.com")!)
                Link("Получить ключ Audius", destination: URL(string: "https://api.audius.co/plans")!)
                Link("Audius", destination: URL(string: "https://audius.co")!)
                Link("Jamendo", destination: URL(string: "https://www.jamendo.com")!)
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
