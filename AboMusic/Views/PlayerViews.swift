import SwiftUI

// MARK: - Широкий режим (раскрытый iPhone Duo, альбомная ориентация)

private struct WideLayoutKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// true, когда экран широкий (раскрытый iPhone Duo, горизонтальная ориентация).
    var isWide: Bool {
        get { self[WideLayoutKey.self] }
        set { self[WideLayoutKey.self] = newValue }
    }
}

// MARK: - Мини-плеер

struct MiniPlayer: View {
    @EnvironmentObject private var player: Player
    @Environment(\.isWide) private var isWide
    let onOpen: () -> Void

    var body: some View {
        if let t = player.current {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Artwork(url: t.artworkURL, size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text(t.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    AddToButton(track: t) {
                        Image(systemName: "plus.circle").font(.title3).frame(width: 36, height: 40)
                    }
                    PlayCircle(isPlaying: player.isPlaying, size: 40, isBuffering: player.isBuffering) { player.togglePlay() }
                    Button { player.next() } label: {
                        Image(systemName: "forward.fill").font(.title3).frame(width: 36, height: 40)
                    }
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 6)
                GeometryReader { g in
                    Capsule().fill(.white.opacity(0.15))
                    Capsule().fill(Theme.accent)
                        .frame(width: player.duration > 0 ? g.size.width * min(player.currentTime / player.duration, 1) : 0)
                }
                .frame(height: 3)
                .padding(.horizontal, 12).padding(.bottom, 6)
            }
            .background(RoundedRectangle(cornerRadius: 16).fill(Color(white: 0.11)))
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.stroke))
            .frame(maxWidth: isWide ? 560 : .infinity)
            .padding(.horizontal, 8).padding(.bottom, 4)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
            .gesture(DragGesture(minimumDistance: 20).onEnded { v in
                if v.translation.height < -30 { onOpen() }
                else if v.translation.width < -60 { player.next() }
                else if v.translation.width > 60 { player.previous() }
            })
        }
    }
}

// MARK: - Экран «Сейчас играет»: полный экран на обычном iPhone, боковая панель на раскрытом Duo

struct NowPlayingView: View {
    enum Style { case fullScreen, panel }

    var style: Style = .fullScreen
    /// Свернуть: закрыть полноэкранный плеер или спрятать панель.
    let onCollapse: () -> Void

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @State private var scrubbing: Double?
    @State private var showQueue = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                background
                if let t = player.current {
                    let art = min(geo.size.width - 48, geo.size.height * 0.42, 420)
                    VStack(spacing: 18) {
                        header
                        Spacer(minLength: 0)
                        Artwork(url: t.artworkURL, size: max(art, 120), corner: 18)
                            .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
                            .scaleEffect(player.isPlaying ? 1 : 0.94)
                            .animation(.spring(response: 0.45, dampingFraction: 0.7), value: player.isPlaying)
                        Spacer(minLength: 0)
                        info(t)
                        scrubber
                        controls
                        bottomBar(t)
                        if let err = player.error { ErrorBanner(text: err) }
                    }
                    .padding(.horizontal, 24).padding(.vertical, 16)
                } else {
                    VStack(spacing: 12) {
                        Image(systemName: "music.note").font(.largeTitle).foregroundStyle(Theme.accent)
                        Text("Ничего не играет").foregroundStyle(.secondary)
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: style == .panel ? 28 : 0))
        .sheet(isPresented: $showQueue) { QueueView().presentationDetents([.medium, .large]) }
    }

    private var background: some View {
        ZStack {
            Color.black
            if let url = player.current?.artworkURL {
                AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                    .blur(radius: 80).opacity(0.45)
                    .clipped()
            }
            LinearGradient(colors: [.black.opacity(0.2), .black.opacity(0.85), .black], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack(spacing: 16) {
            Button(action: onCollapse) {
                Image(systemName: style == .panel ? "sidebar.left" : "chevron.down")
                    .font(.title3.weight(.semibold))
            }
            Spacer()
            VStack(spacing: 2) {
                Text(player.isPlaying ? "ИГРАЕТ" : "НА ПАУЗЕ").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                Text(player.current?.album ?? "Дальше: \(player.upNext.count)")
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            Spacer()
            if let t = player.current {
                Menu { TrackMenuItems(track: t) } label: {
                    Image(systemName: "ellipsis").font(.title3).frame(width: 30, height: 30)
                }
            }
        }
        .foregroundStyle(.primary)
    }

    private func info(_ t: Track) -> some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t.title).font(.title2.weight(.bold)).lineLimit(2)
                HStack(spacing: 8) {
                    Text(t.artist).foregroundStyle(.secondary).lineLimit(1)
                    SourceBadge(source: t.source)
                }
            }
            Spacer()
            // ✕ — не показывать этот трек (скрыть и перейти к следующему)
            Button { player.hideCurrent() } label: {
                Image(systemName: "xmark").font(.title2.weight(.medium))
            }
            // + — в избранное / плейлист / очередь
            AddToButton(track: t) {
                Image(systemName: library.isFavorite(t) ? "checkmark.circle.fill" : "plus.circle")
                    .font(.title)
                    .foregroundStyle(library.isFavorite(t) ? Theme.accent : .primary)
                    .symbolEffect(.bounce, value: library.isFavorite(t))
            }
        }
        .foregroundStyle(.primary)
    }

    @ViewBuilder
    private var scrubber: some View {
        if player.current?.isLive == true {
            HStack(spacing: 8) {
                Circle().fill(.red).frame(width: 8, height: 8)
                Text("ПРЯМОЙ ЭФИР").font(.caption.weight(.heavy)).foregroundStyle(.white)
                Spacer()
            }
            .frame(height: 36)
        } else {
            seekBar
        }
    }

    private var seekBar: some View {
        let total = max(player.duration, 1)
        return VStack(spacing: 4) {
            Slider(value: Binding(
                get: { scrubbing ?? player.currentTime },
                set: { scrubbing = $0 }
            ), in: 0...total, onEditingChanged: { editing in
                if !editing, let s = scrubbing { player.seek(to: s); scrubbing = nil }
            })
            .tint(.white)
            HStack {
                Text((scrubbing ?? player.currentTime).mmss)
                Spacer()
                Text("-" + max(total - (scrubbing ?? player.currentTime), 0).mmss)
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        let spoken = player.current?.isSpoken ?? false
        return HStack {
            if spoken {
                Button { player.cycleSpokenRate() } label: {
                    Text(String(format: "%gx", player.spokenRate))
                        .font(.system(size: 16, weight: .heavy))
                        .frame(width: 48, height: 48)
                        .foregroundStyle(player.spokenRate == 1 ? .white.opacity(0.7) : Theme.accent)
                }
                .accessibilityLabel("Скорость")
            } else {
                ControlIcon(system: "shuffle", active: player.shuffle, size: 22) { player.shuffle.toggle() }
                    .accessibilityLabel("Перемешать")
            }
            Spacer()
            if spoken {
                ControlIcon(system: "gobackward.15", size: 30) { player.skip(by: -15) }
            } else {
                ControlIcon(system: "backward.fill", size: 34) { player.previous() }
                    .accessibilityLabel("Назад")
            }
            Spacer()
            PlayCircle(isPlaying: player.isPlaying, size: 78, isBuffering: player.isBuffering) { player.togglePlay() }
            Spacer()
            if spoken {
                ControlIcon(system: "goforward.30", size: 30) { player.skip(by: 30) }
            } else {
                ControlIcon(system: "forward.fill", size: 34) { player.next() }
                    .accessibilityLabel("Вперёд")
            }
            Spacer()
            ControlIcon(system: player.repeatMode == .one ? "repeat.1" : "repeat",
                        active: player.repeatMode != .off, size: 22) { player.cycleRepeat() }
                .accessibilityLabel("Повтор")
        }
    }

    private func bottomBar(_ t: Track) -> some View {
        let resolved = library.resolved(t)
        return HStack(spacing: 20) {
            Button { player.extendWithSimilar(seed: t) } label: {
                Image(systemName: "dot.radiowaves.left.and.right")
            }
            if resolved.isOffline {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.accent)
            } else if let p = library.downloads[t.id] {
                ProgressView(value: p).progressViewStyle(.circular).controlSize(.small)
            } else if t.downloadAllowed {
                Button { library.download(t) } label: { Image(systemName: "arrow.down.circle") }
            }
            Spacer()
            if let url = t.streamURL {
                ShareLink(item: url, subject: Text(t.title), message: Text("\(t.title) — \(t.artist)")) {
                    Image(systemName: "square.and.arrow.up")
                }
            }
            Button { showQueue = true } label: { Image(systemName: "list.bullet") }
        }
        .font(.title3)
        .foregroundStyle(.secondary)
    }
}

// MARK: - «+»: избранное, плейлисты, очередь

struct AddToButton<L: View>: View {
    let track: Track
    @ViewBuilder let label: () -> L
    @State private var show = false

    var body: some View {
        Button { show = true } label: { label() }
            .sheet(isPresented: $show) {
                AddToSheet(track: track).presentationDetents([.medium, .large])
            }
    }
}

struct AddToSheet: View {
    let track: Track
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var creating = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        library.toggleFavorite(track)
                    } label: {
                        HStack {
                            Label("Избранное", systemImage: "heart.fill")
                            Spacer()
                            if library.isFavorite(track) { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                        }
                    }
                    Button { player.playNext(track); dismiss() } label: {
                        Label("Играть следующим", systemImage: "text.insert")
                    }
                    Button { player.enqueue([track]); dismiss() } label: {
                        Label("В конец очереди", systemImage: "text.append")
                    }
                }
                Section("Плейлисты") {
                    Button { creating = true } label: { Label("Новый плейлист", systemImage: "plus") }
                    ForEach(library.playlists) { p in
                        let inside = p.trackIDs.contains(track.id)
                        Button {
                            if inside { library.remove(trackID: track.id, from: p.id) }
                            else { library.add(track, to: p.id) }
                        } label: {
                            HStack {
                                Label(p.name, systemImage: "music.note.list")
                                Spacer()
                                if inside { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                }
            }
            .foregroundStyle(.primary)
            .navigationTitle(track.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } }
            }
            .alert("Новый плейлист", isPresented: $creating) {
                TextField("Название", text: $newName)
                Button("Создать") {
                    let name = newName.trimmingCharacters(in: .whitespaces)
                    if !name.isEmpty { library.createPlaylist(name, tracks: [track]) }
                    newName = ""
                }
                Button("Отмена", role: .cancel) { newName = "" }
            }
        }
    }
}

// MARK: - Очередь

struct QueueView: View {
    @EnvironmentObject private var player: Player

    var body: some View {
        NavigationStack {
            List {
                if let t = player.current {
                    Section("Сейчас") { TrackRow(track: t) }
                }
                Section("Дальше · \(player.upNext.count)") {
                    ForEach(Array(player.upNext.enumerated()), id: \.offset) { i, t in
                        Button { player.jump(toUpNext: i) } label: {
                            HStack(spacing: 12) {
                                Artwork(url: t.artworkURL, size: 40)
                                VStack(alignment: .leading) {
                                    Text(t.title).lineLimit(1)
                                    Text(t.artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { player.removeFromQueue(at: $0) }
                    .onMove { player.moveInQueue(from: $0, to: $1) }
                }
            }
            .navigationTitle("Очередь")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { EditButton() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Очистить") { player.clearUpNext() }.disabled(player.upNext.isEmpty)
                }
            }
        }
    }
}

/// Кнопка управления плеером: крупная, белая, с точкой-индикатором для режимов.
struct ControlIcon: View {
    let system: String
    var active = false
    var size: CGFloat = 28
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: system)
                    .font(.system(size: size, weight: .bold))
                    .foregroundStyle(active ? Theme.accent : .white)
                Circle().fill(active ? Theme.accent : .clear).frame(width: 4, height: 4)
            }
            .frame(width: 52, height: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
    }
}
