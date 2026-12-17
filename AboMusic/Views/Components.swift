import SwiftUI

enum Theme {
    static let accent = Color(red: 0.98, green: 0.71, blue: 0.20)
    static let card = Color.white.opacity(0.06)
    static let stroke = Color.white.opacity(0.08)
}

struct Artwork: View {
    let url: URL?
    var size: CGFloat = 48
    var corner: CGFloat = 8

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: corner).fill(Theme.card)
            if let url {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
                    if let img = phase.image {
                        img.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner))
    }

    private var placeholder: some View {
        Image(systemName: "waveform")
            .font(.system(size: size * 0.35, weight: .semibold))
            .foregroundStyle(Theme.accent.opacity(0.8))
    }
}

struct SourceBadge: View {
    let source: TrackSource
    var body: some View {
        Text(source.title)
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().stroke(Theme.stroke))
            .foregroundStyle(.secondary)
    }
}

/// Строка трека с меню действий.
struct TrackRow: View {
    let track: Track
    /// Весь список, в котором стоит трек — чтобы по нажатию играла очередь.
    var context: [Track] = []
    var index: Int = 0

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library

    var body: some View {
        let resolved = library.resolved(track)
        let isCurrent = player.current?.id == track.id
        Button {
            if context.isEmpty { player.play(track) } else { player.play(context, startAt: index) }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Artwork(url: track.artworkURL)
                    if isCurrent {
                        RoundedRectangle(cornerRadius: 8).fill(.black.opacity(0.5))
                        Image(systemName: player.isPlaying ? "waveform" : "pause.fill")
                            .foregroundStyle(Theme.accent)
                            .symbolEffect(.variableColor.iterative, isActive: player.isPlaying)
                    }
                }
                .frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(track.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isCurrent ? Theme.accent : .primary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        if resolved.isOffline {
                            Image(systemName: "arrow.down.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.accent)
                        }
                        Text(track.artist).lineLimit(1)
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if let p = library.downloads[track.id] {
                    ProgressView(value: p).progressViewStyle(.circular).controlSize(.small)
                } else {
                    Text(track.duration.mmss).font(.system(size: 12).monospacedDigit()).foregroundStyle(.tertiary)
                }
                TrackMenu(track: track) {
                    Image(systemName: "ellipsis")
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                        .foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { TrackMenuItems(track: track) }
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
        Button {
            if player.current?.id != track.id { player.play(track) }
            player.extendWithSimilar(seed: track)
        } label: { Label("Радио по треку", systemImage: "dot.radiowaves.left.and.right") }
        Divider()
        Button { library.toggleFavorite(track) } label: {
            library.isFavorite(track)
                ? Label("Убрать из избранного", systemImage: "heart.slash")
                : Label("В избранное", systemImage: "heart")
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
        } else if track.downloadAllowed {
            Button { library.download(track) } label: { Label("Скачать", systemImage: "arrow.down.circle") }
        }
    }
}

/// Горизонтальная карусель карточек.
struct TrackCarousel: View {
    let tracks: [Track]
    @EnvironmentObject private var player: Player

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(alignment: .top, spacing: 14) {
                ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                    Button { player.play(tracks, startAt: i) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Artwork(url: t.artworkURL, size: 140, corner: 14)
                            Text(t.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                            Text(t.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(width: 140)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { TrackMenuItems(track: t) }
                }
            }
            .padding(.horizontal)
        }
    }
}

struct Chip: View {
    let title: String
    var selected = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(selected ? Theme.accent : Theme.card))
                .overlay(Capsule().stroke(selected ? .clear : Theme.stroke))
                .foregroundStyle(selected ? .black : .primary)
        }
        .buttonStyle(.plain)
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
