import SwiftUI

/// OLED-тема: чистый чёрный фон, контрастные белые элементы управления, один акцентный цвет.
enum Theme {
    static let accent = Color(red: 0.98, green: 0.71, blue: 0.20)
    static let bg = Color.black
    static let card = Color(white: 0.09)
    static let cardHi = Color(white: 0.14)
    static let stroke = Color.white.opacity(0.08)
    static let secondary = Color.white.opacity(0.62)
}

struct Artwork: View {
    let url: URL?
    var size: CGFloat = 48
    var corner: CGFloat = 8
    var icon = "waveform"

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: corner).fill(Theme.cardHi)
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    if let img = phase.image { img.resizable().scaledToFill() } else { placeholder }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner))
    }

    private var placeholder: some View {
        Image(systemName: icon)
            .font(.system(size: size * 0.35, weight: .semibold))
            .foregroundStyle(Theme.accent.opacity(0.8))
    }
}

// MARK: - Кнопки

/// Кнопка Play/Pause без заливки — только крупный белый значок, как в Apple Music.
struct PlayCircle: View {
    let isPlaying: Bool
    var size: CGFloat = 64
    var isBuffering = false
    let action: () -> Void

    var body: some View {
        Button { Haptics.tap(); action() } label: {
            ZStack {
                if isBuffering {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: size * 0.6, weight: .black))
                        .foregroundStyle(.white)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: size, height: size)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .accessibilityLabel(isPlaying ? "Пауза" : "Играть")
    }
}

/// Круглая иконка-кнопка второго плана.
struct CircleIcon: View {
    let system: String
    var tint: Color = .white.opacity(0.85)
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 44, height: 44)
        }
        .buttonStyle(PressScale())
    }
}

/// «Пилюля» с иконкой и подписью.
struct Pill: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(Capsule().fill(Theme.cardHi))
                .foregroundStyle(.white)
        }
        .buttonStyle(PressScale())
    }
}

/// Лёгкое «вдавливание» при нажатии.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct SourceBadge: View {
    let source: TrackSource
    var body: some View {
        Text(source == .radio ? "LIVE" : source.title)
            .font(.system(size: 10, weight: .bold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(source == .radio ? Color.red.opacity(0.85) : Theme.cardHi))
            .foregroundStyle(.white)
    }
}

/// Анимированный «эквалайзер» у играющего трека.
struct NowPlayingBars: View {
    let animating: Bool
    var body: some View {
        Image(systemName: "chart.bar.fill")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(Theme.accent)
            .symbolEffect(.variableColor.iterative.reversing, isActive: animating)
    }
}

// MARK: - Строка трека

struct TrackRow: View {
    let track: Track
    /// Весь список, в котором стоит трек — чтобы по нажатию играла очередь.
    var context: [Track] = []
    var index: Int = 0
    /// id подборки, из которой запущен трек.
    var contextID: String? = nil
    /// Режим выбора: строка не запускает трек, а отмечается галочкой.
    var selected: Bool? = nil

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library

    var body: some View {
        let resolved = library.resolved(track)
        let isCurrent = player.current?.id == track.id
        let progress = track.isSpoken && track.duration > 0 ? library.position(for: track) / track.duration : 0
        Button {
            guard selected == nil else { return }
            if context.isEmpty { player.play(track) } else { player.play(context, startAt: index, context: contextID) }
        } label: {
            HStack(spacing: 14) {
                if let selected {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .foregroundStyle(selected ? Theme.accent : Theme.secondary)
                }
                Artwork(url: track.artworkURL, size: 54, corner: 6,
                        icon: track.isLive ? "antenna.radiowaves.left.and.right" : "waveform")
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        if isCurrent { NowPlayingBars(animating: player.isPlaying) }
                        Text(track.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(isCurrent ? Theme.accent : .white)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        if resolved.isOffline {
                            Image(systemName: "arrow.down.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.accent)
                        }
                        if track.isLive { SourceBadge(source: .radio) }
                        Text(track.artist).lineLimit(1)
                    }
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.secondary)
                    if progress > 0.01 {
                        ProgressView(value: min(progress, 1))
                            .tint(Theme.accent)
                            .frame(maxWidth: 140)
                    }
                }
                Spacer(minLength: 8)
                if selected != nil {
                    EmptyView()
                } else if let p = library.downloads[track.id] {
                    DownloadRing(progress: p)
                } else if !track.isLive && track.duration > 0 {
                    Text(track.duration.mmss).font(.system(size: 13).monospacedDigit()).foregroundStyle(.white.opacity(0.4))
                }
                if selected == nil {
                    TrackMenu(track: track) {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 18, weight: .bold))
                            .frame(width: 40, height: 44)
                            .contentShape(Rectangle())
                            .foregroundStyle(Theme.secondary)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { TrackMenuItems(track: track) }
    }
}

/// Кольцо загрузки: заполняется по мере скачивания; пока размер неизвестен — крутится.
struct DownloadRing: View {
    let progress: Double
    var body: some View {
        if progress <= 0 {
            ProgressView().controlSize(.small).frame(width: 24, height: 24)
        } else {
            ZStack {
                Circle().stroke(.white.opacity(0.18), lineWidth: 3)
                Circle().trim(from: 0, to: min(progress, 1))
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 20, height: 20)
            .padding(2)
            .animation(.linear(duration: 0.2), value: progress)
            .accessibilityLabel("Загрузка \(Int(progress * 100)) процентов")
        }
    }
}

struct TrackMenu<MenuLabel: View>: View {
    let track: Track
    @ViewBuilder let label: () -> MenuLabel
    var body: some View {
        Menu { TrackMenuItems(track: track) } label: { label() }
    }
}

struct TrackMenuItems: View {
    let track: Track
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library

    var body: some View {
        let resolved = library.resolved(track)
        Button { player.playNext(track) } label: { Label("Играть следующим", systemImage: "text.insert") }
        Button { player.enqueue([track]) } label: { Label("В конец очереди", systemImage: "text.append") }
        if !track.isSpoken {
            Button {
                if player.current?.id != track.id { player.play(track) }
                player.extendWithSimilar(seed: track)
            } label: { Label(track.isLive ? "Похожие станции" : "Радио по треку", systemImage: "dot.radiowaves.left.and.right") }
        }
        Divider()
        Button { library.toggleFavorite(track) } label: {
            library.isFavorite(track)
                ? Label("Убрать из избранного", systemImage: "heart.slash")
                : Label("В избранное", systemImage: "heart")
        }
        Button { library.hide(track); if player.current?.id == track.id { player.hideCurrent() } } label: {
            Label("Не показывать", systemImage: "eye.slash")
        }
        if !library.playlists.isEmpty {
            Menu {
                ForEach(library.playlists) { p in
                    Button(p.name) { library.add(track, to: p.id) }
                }
            } label: { Label("В плейлист", systemImage: "music.note.list") }
        }
        if resolved.isOffline {
            Button(role: .destructive) { library.removeDownload(track) } label: {
                Label(track.source == .local ? "Удалить файл" : "Удалить загрузку", systemImage: "trash")
            }
        } else if library.downloads[track.id] != nil {
            Button(role: .destructive) { library.cancelDownload(track) } label: { Label("Отменить загрузку", systemImage: "xmark.circle") }
        } else if track.downloadAllowed {
            Button { library.download(track) } label: { Label("Скачать", systemImage: "arrow.down.circle") }
        }
    }
}

// MARK: - Карточки

/// Квадратная карточка трека для каруселей.
struct TrackCarousel: View {
    let tracks: [Track]
    var cardSize: CGFloat = 150
    var contextID: String? = nil
    @EnvironmentObject private var player: Player

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                    Button { player.play(tracks, startAt: i, context: contextID) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Artwork(url: t.artworkURL, size: cardSize, corner: 10,
                                    icon: t.isLive ? "antenna.radiowaves.left.and.right" : "waveform")
                            Text(t.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Text(t.artist).font(.system(size: 12)).foregroundStyle(Theme.secondary).lineLimit(1)
                        }
                        .frame(width: cardSize)
                    }
                    .buttonStyle(PressScale())
                    .contextMenu { TrackMenuItems(track: t) }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

/// Карточка-обложка с цветной подписью (миксы, подборки).
struct LabeledCover: View {
    let title: String
    let subtitle: String
    let tint: Color
    let icon: String
    var imageURL: URL? = nil
    var size: CGFloat = 160
    var round = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomLeading) {
                if let imageURL {
                    Artwork(url: imageURL, size: size, corner: round ? size / 2 : 10, icon: icon)
                } else {
                    ZStack {
                        LinearGradient(colors: [tint, tint.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        Image(systemName: icon)
                            .font(.system(size: size * 0.45, weight: .black))
                            .foregroundStyle(.black.opacity(0.22))
                            .offset(x: size * 0.18, y: -size * 0.12)
                    }
                    .frame(width: size, height: size)
                    .clipShape(round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 10)))
                }
                if !round {
                    Text(title)
                        .font(.system(size: 15, weight: .heavy))
                        .lineLimit(2)
                        .foregroundStyle(.black)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Rectangle().fill(tint))
                        .padding([.leading, .bottom], 8)
                        .padding(.trailing, 20)
                }
            }
            if round {
                Text(title).font(.system(size: 14, weight: .bold)).lineLimit(1)
                    .frame(width: size)
            }
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .lineLimit(2)
                .frame(width: size, alignment: round ? .center : .leading)
                .multilineTextAlignment(round ? .center : .leading)
        }
        .frame(width: size)
    }
}

struct Chip: View {
    let title: String
    var selected = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(Capsule().fill(selected ? Theme.accent : Theme.cardHi))
                .foregroundStyle(selected ? .black : .white)
        }
        .buttonStyle(PressScale())
    }
}

struct SectionTitle: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 24, weight: .heavy))
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ErrorBanner: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))
    }
}
