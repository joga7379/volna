import SwiftUI

/// Что открыть на экране подборки.
struct CollectionSpec: Hashable {
    enum Kind: Hashable {
        case favorites, recents, offline, local, inProgress
        case playlist(UUID)
        case newReleases, discovery
        case mix(String)
        case radio(String?)
        case podcast(PodcastShow)
        case audiobook(AudiobookRef)
        case archive(ArchiveAlbum)
        case amChart(String)
        case amAlbum(AMAlbum)
        case amLibrary(AMPlaylist)
    }

    let kind: Kind

    var id: String {
        switch kind {
        case .favorites: return "favorites"
        case .recents: return "recents"
        case .offline: return "offline"
        case .local: return "local"
        case .inProgress: return "inprogress"
        case .playlist(let id): return "playlist:\(id.uuidString)"
        case .newReleases: return "new"
        case .discovery: return "discovery"
        case .mix(let g): return "mix:\(g)"
        case .radio(let tag): return "radio:\(tag ?? "top")"
        case .podcast(let s): return "podcast:\(s.id)"
        case .audiobook(let b): return "book:\(b.id)"
        case .archive(let a): return "archive:\(a.id)"
        case .amChart(let cc): return "amchart:\(cc)"
        case .amAlbum(let a): return "amalbum:\(a.id)"
        case .amLibrary(let p): return "amlib:\(p.id)"
        }
    }

    var icon: String {
        switch kind {
        case .favorites: return "heart.fill"
        case .recents: return "clock.fill"
        case .offline: return "arrow.down.circle.fill"
        case .local: return "folder.fill"
        case .inProgress: return "play.circle.fill"
        case .playlist: return "music.note.list"
        case .newReleases: return "dot.radiowaves.up.forward"
        case .discovery: return "sparkles"
        case .mix: return "waveform"
        case .radio: return "antenna.radiowaves.left.and.right"
        case .podcast: return "mic.fill"
        case .audiobook: return "book.fill"
        case .archive: return "opticaldisc.fill"
        case .amChart: return "chart.line.uptrend.xyaxis"
        case .amAlbum: return "book.fill"
        case .amLibrary(let p): return p.id == 0 ? "square.stack.fill" : "music.note.list"
        }
    }

    /// Подборки, которые собираются из сети при открытии.
    var isRemote: Bool {
        switch kind {
        case .newReleases, .discovery, .mix, .radio, .podcast, .audiobook, .archive, .amChart, .amAlbum, .amLibrary: return true
        default: return false
        }
    }

    var coverURL: URL? {
        switch kind {
        case .podcast(let s): return s.artworkURL
        case .audiobook(let b): return b.artworkURL
        case .archive(let a): return a.artworkURL
        case .amAlbum(let a): return a.artworkURL
        default: return nil
        }
    }

    @MainActor
    func title(_ library: Library) -> String {
        switch kind {
        case .favorites: return "Избранное"
        case .recents: return "Недавнее"
        case .offline: return "На устройстве"
        case .local: return "Мои файлы"
        case .inProgress: return "Продолжить"
        case .playlist(let id): return library.playlists.first { $0.id == id }?.name ?? "Плейлист"
        case .newReleases: return "Радар новинок"
        case .discovery: return "Открытия недели"
        case .mix(let g): return "\(g): микс"
        case .radio(let tag): return tag.map { "Радио: \($0)" } ?? "Популярное радио"
        case .podcast(let s): return s.title
        case .audiobook(let b): return b.title
        case .archive(let a): return a.title
        case .amChart(let cc): return cc == "ru" ? "Топ России" : cc == "us" ? "Топ мира" : "Чарт"
        case .amAlbum(let a): return a.title
        case .amLibrary(let p): return p.name
        }
    }

    var subtitle: String {
        switch kind {
        case .newReleases: return "Свежие релизы и то, что взлетело за неделю"
        case .discovery: return "Новое по твоим вкусам — без того, что ты уже слушал"
        case .mix: return "Собирается заново при каждом открытии"
        case .favorites: return "Всё, что ты отметил"
        case .recents: return "История прослушивания"
        case .offline: return "Играет без интернета"
        case .local: return "Импортированные файлы"
        case .inProgress: return "Подкасты и книги, которые ты не дослушал"
        case .playlist: return "Твой плейлист"
        case .radio: return "Живые станции со всего мира · radio-browser.info"
        case .podcast(let s): return s.author
        case .audiobook(let b): return "\(b.author) · LibriVox, общественное достояние"
        case .archive(let a): return "\(a.creator) · Internet Archive"
        case .amChart: return "Самые популярные песни прямо сейчас · Apple Music"
        case .amAlbum(let a): return "\(a.artist) · Apple Music"
        case .amLibrary: return "Из твоей медиатеки Apple Music"
        }
    }

    /// Акцентный цвет шапки и карточек.
    var tint: Color {
        let palette: [Color] = [
            Color(red: 0.98, green: 0.71, blue: 0.20), Color(red: 0.30, green: 0.80, blue: 0.95),
            Color(red: 0.98, green: 0.40, blue: 0.65), Color(red: 0.45, green: 0.90, blue: 0.55),
            Color(red: 0.62, green: 0.50, blue: 0.98), Color(red: 0.98, green: 0.50, blue: 0.35)
        ]
        let h = id.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0x7fffffff }
        return palette[h % palette.count]
    }
}

struct CollectionView: View {
    let spec: CollectionSpec

    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @Environment(\.isWide) private var isWide

    @State private var loaded: [Track] = []
    @State private var loading = false
    @State private var loadError: String?
    @State private var selecting = false
    @State private var selection: Set<String> = []
    @State private var editMode: EditMode = .inactive
    @State private var renaming = false
    @State private var newName = ""
    @State private var copied = false

    private var playlistID: UUID? {
        if case .playlist(let id) = spec.kind { return id }
        return nil
    }

    private var tracks: [Track] {
        switch spec.kind {
        case .favorites: return library.favoriteTracks
        case .recents: return library.recentTracks
        case .offline: return library.offlineTracks
        case .local: return library.localTracks
        case .inProgress: return library.inProgress
        case .playlist(let id):
            guard let p = library.playlists.first(where: { $0.id == id }) else { return [] }
            return library.tracks(in: p)
        default:
            return library.visible(loaded)
        }
    }

    private var isThisPlaying: Bool { player.contextID == spec.id && player.isPlaying }

    var body: some View {
        let list = tracks
        List {
            Section {
                hero(list)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.black)
                    .listRowSeparator(.hidden)
                actionRow(list)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.black)
                    .listRowSeparator(.hidden)
                pillRow(list)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 10, trailing: 0))
                    .listRowBackground(Color.black)
                    .listRowSeparator(.hidden)
            }
            Section {
                if loading && list.isEmpty {
                    ProgressView().frame(maxWidth: .infinity).padding(40)
                        .listRowBackground(Color.black)
                } else if list.isEmpty {
                    ContentUnavailableView("Пусто", systemImage: spec.icon,
                                           description: Text(loadError ?? (spec.isRemote ? "Источник ничего не вернул. Потяни вниз, чтобы обновить." : "Здесь пока ничего нет.")))
                        .listRowBackground(Color.black)
                }
                ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                    TrackRow(track: t, context: list, index: i, contextID: spec.id,
                             selected: selecting ? selection.contains(t.id) : nil)
                        .simultaneousGesture(TapGesture().onEnded {
                            guard selecting else { return }
                            if selection.contains(t.id) { selection.remove(t.id) } else { selection.insert(t.id) }
                        })
                        .listRowBackground(Color.black)
                        .listRowSeparator(.hidden)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 8))
                }
                .onMove(perform: playlistID == nil ? nil : { from, to in
                    if let id = playlistID { library.movePlaylistTracks(id, from: from, to: to) }
                })
                .onDelete(perform: playlistID == nil ? nil : { idx in
                    if let id = playlistID { library.removeTracks(Set(idx.map { list[$0].id }), from: id) }
                })
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .environment(\.editMode, $editMode)
        .navigationTitle(spec.title(library))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar { toolbar }
        .safeAreaInset(edge: .bottom) { if selecting { selectionBar(list) } }
        .refreshable { if spec.isRemote { await load() } }
        .task { if spec.isRemote && loaded.isEmpty { await load() } }
        .alert("Название плейлиста", isPresented: $renaming) {
            TextField("Название", text: $newName)
            Button("Сохранить") {
                let n = newName.trimmingCharacters(in: .whitespaces)
                if let id = playlistID, !n.isEmpty { library.renamePlaylist(id, to: n) }
            }
            Button("Отмена", role: .cancel) {}
        }
        .alert("Копия сохранена в Медиатеке", isPresented: $copied) { Button("OK", role: .cancel) {} }
    }

    private func load() async {
        loading = true
        loadError = nil
        defer { loading = false }
        do {
            switch spec.kind {
            case .newReleases: loaded = await Catalog.newReleases()
            case .discovery: loaded = await Catalog.discovery()
            case .mix(let g): loaded = await Catalog.mix(genre: g)
            case .radio(let tag):
                if let tag { loaded = try await Catalog.radio.byTag(tag) } else { loaded = try await Catalog.radio.top() }
            case .podcast(let show): loaded = try await Catalog.podcasts.episodes(of: show)
            case .audiobook(let book): loaded = try await Catalog.books.chapters(of: book)
            case .archive(let album): loaded = try await Catalog.archive.tracks(of: album)
            case .amChart(let cc): loaded = try await Catalog.appleMusic.chart(cc, limit: 100)
            case .amAlbum(let a): loaded = try await Catalog.appleMusic.albumTracks(a)
            case .amLibrary(let p):
                // Большую медиатеку в свою базу не копируем: треки запомнятся, когда их включат или добавят.
                loaded = await AMLibrary.tracks(of: p)
                return
            default: break
            }
        } catch {
            loadError = error.localizedDescription
        }
        library.remember(loaded)
    }

    // MARK: Шапка

    private func hero(_ list: [Track]) -> some View {
        let height: CGFloat = isWide ? 300 : 340
        let total = list.reduce(0) { $0 + $1.duration }
        return ZStack(alignment: .bottomLeading) {
            heroBackground(list)
                .frame(height: height)
                .frame(maxWidth: .infinity)
                .clipped()
            LinearGradient(colors: [.clear, .black.opacity(0.35), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: height)
            VStack(alignment: .leading, spacing: 8) {
                Text(spec.title(library))
                    .font(.system(size: isWide ? 44 : 38, weight: .heavy))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .shadow(color: .black.opacity(0.6), radius: 12)
                Text(spec.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(2)
                if !list.isEmpty {
                    Text(list.allSatisfy(\.isLive) ? "\(list.count) станций" : "\(list.count) · \(Self.durationText(total))")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 12)
        }
    }

    @ViewBuilder
    private func heroBackground(_ list: [Track]) -> some View {
        if let url = spec.coverURL ?? list.first(where: { $0.artworkURL != nil })?.artworkURL {
            ZStack {
                AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { spec.tint.opacity(0.3) }
                    .blur(radius: 30)
                    .opacity(0.7)
                HStack {
                    Spacer()
                    Artwork(url: url, size: isWide ? 200 : 170, corner: 14)
                        .shadow(color: .black.opacity(0.6), radius: 24, y: 10)
                        .padding(.trailing, 24)
                        .padding(.bottom, 60)
                }
            }
        } else {
            ZStack {
                LinearGradient(colors: [spec.tint, spec.tint.opacity(0.25), .black], startPoint: .topTrailing, endPoint: .bottomLeading)
                Image(systemName: spec.icon)
                    .font(.system(size: 160, weight: .black))
                    .foregroundStyle(.black.opacity(0.25))
                    .rotationEffect(.degrees(-12))
                    .offset(x: 90, y: -30)
            }
        }
    }

    static func durationText(_ t: TimeInterval) -> String {
        let m = Int(t / 60)
        return m >= 60 ? "\(m / 60) ч \(m % 60) мин" : "\(m) мин"
    }

    // MARK: Кнопки

    private func actionRow(_ list: [Track]) -> some View {
        HStack(spacing: 22) {
            if playlistID != nil {
                CircleIcon(system: "pencil") { newName = spec.title(library); renaming = true }
            }
            CircleIcon(system: "arrow.down.circle") {
                for t in list where t.downloadAllowed && !library.resolved(t).isOffline { library.download(t) }
            }
            .opacity(list.contains(where: \.downloadAllowed) ? 1 : 0.3)
            Menu {
                Button { selection = []; selecting = true } label: { Label("Выбрать", systemImage: "checklist") }
                Button {
                    library.createPlaylist("\(spec.title(library)) (копия)", tracks: list); copied = true
                } label: { Label("Создать копию", systemImage: "plus.square.on.square") }
            } label: {
                Image(systemName: "ellipsis").font(.title2.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                    .frame(width: 44, height: 44)
            }
            Spacer()
            Button { player.shuffle.toggle() } label: {
                Image(systemName: "shuffle")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(player.shuffle ? Theme.accent : .white.opacity(0.8))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Перемешать")
            PlayCircle(isPlaying: isThisPlaying, size: 60) {
                if player.contextID == spec.id { player.togglePlay() }
                else { player.play(list, startAt: player.shuffle ? Int.random(in: 0..<max(list.count, 1)) : 0, context: spec.id) }
            }
            .disabled(list.isEmpty)
        }
        .buttonStyle(.plain)
    }

    /// Кнопки-«пилюли» как в современных плеерах.
    private func pillRow(_ list: [Track]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                if playlistID != nil {
                    Pill(title: editMode.isEditing ? "Готово" : "Изменить", icon: "slider.horizontal.3") {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                    }
                }
                Pill(title: "Выбрать", icon: "checklist") { selection = []; selecting = true }
                Pill(title: "Создать копию", icon: "plus.square.on.square") {
                    library.createPlaylist("\(spec.title(library)) (копия)", tracks: list); copied = true
                }
                if !list.isEmpty, let first = list.first, !first.isSpoken {
                    Pill(title: "Радио", icon: "dot.radiowaves.left.and.right") {
                        player.play(first)
                        player.extendWithSimilar(seed: first)
                    }
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if selecting {
                Button("Готово") { selecting = false; selection = [] }.fontWeight(.semibold)
            }
        }
    }

    // MARK: Панель выбора

    private func selectionBar(_ list: [Track]) -> some View {
        let chosen = list.filter { selection.contains($0.id) }
        return HStack(spacing: 0) {
            barButton("В очередь", "text.append") { player.enqueue(chosen); selecting = false }
            Menu {
                ForEach(library.playlists) { p in
                    Button(p.name) { library.add(chosen, to: p.id); selecting = false }
                }
                Button("Новый плейлист") { library.createPlaylist("Новый плейлист", tracks: chosen); selecting = false }
            } label: { barLabel("В плейлист", "music.note.list") }
            barButton("Скачать", "arrow.down.circle") {
                for t in chosen where t.downloadAllowed { library.download(t) }
                selecting = false
            }
            if let id = playlistID {
                barButton("Удалить", "trash") { library.removeTracks(selection, from: id); selecting = false }
            } else {
                barButton("Скрыть", "eye.slash") { for t in chosen { library.hide(t) }; selecting = false }
            }
        }
        .disabled(chosen.isEmpty)
        .padding(.vertical, 10)
        .background(Color(white: 0.08))
    }

    private func barButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { barLabel(title, icon) }
    }

    private func barLabel(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.title3)
            Text(title).font(.caption2.weight(.semibold))
        }
        .frame(maxWidth: .infinity)
        .foregroundStyle(.white)
    }
}
