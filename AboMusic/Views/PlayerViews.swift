import SwiftUI

struct MiniPlayer: View {
    @EnvironmentObject private var player: Player
    @Binding var showFull: Bool

    var body: some View {
        if let t = player.current {
            VStack(spacing: 0) {
                GeometryReader { g in
                    Rectangle().fill(Theme.accent)
                        .frame(width: player.duration > 0 ? g.size.width * min(player.currentTime / player.duration, 1) : 0)
                }
                .frame(height: 2)
                HStack(spacing: 12) {
                    Artwork(url: t.artworkURL, size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                        Text(t.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button { player.togglePlay() } label: {
                        Group {
                            if player.isBuffering { ProgressView() }
                            else { Image(systemName: player.isPlaying ? "pause.fill" : "play.fill") }
                        }
                        .font(.title3).frame(width: 40, height: 40)
                    }
                    Button { player.next() } label: {
                        Image(systemName: "forward.fill").font(.title3).frame(width: 40, height: 40)
                    }
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            .background(.ultraThinMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.stroke))
            .padding(.horizontal, 8).padding(.bottom, 4)
            .contentShape(Rectangle())
            .onTapGesture { showFull = true }
            .gesture(DragGesture(minimumDistance: 20).onEnded { v in
                if v.translation.height < -30 { showFull = true }
                else if v.translation.width < -60 { player.next() }
                else if v.translation.width > 60 { player.previous() }
            })
        }
    }
}

struct NowPlayingView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    @State private var scrubbing: Double?
    @State private var showQueue = false

    var body: some View {
        ZStack {
            background
            if let t = player.current {
                VStack(spacing: 22) {
                    header
                    Spacer(minLength: 0)
                    Artwork(url: t.artworkURL, size: 310, corner: 22)
                        .shadow(color: .black.opacity(0.5), radius: 30, y: 16)
                        .scaleEffect(player.isPlaying ? 1 : 0.92)
                        .animation(.spring(response: 0.45, dampingFraction: 0.7), value: player.isPlaying)
                    Spacer(minLength: 0)
                    info(t)
                    scrubber
                    controls
                    extras(t)
                    if let err = player.error { ErrorBanner(text: err) }
                }
                .padding(.horizontal, 24).padding(.bottom, 16)
            } else {
                Text("Ничего не играет").foregroundStyle(.secondary)
            }
        }
        .sheet(isPresented: $showQueue) { QueueView().presentationDetents([.medium, .large]) }
    }

    private var background: some View {
        ZStack {
            Color.black
            if let url = player.current?.artworkURL {
                AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Color.clear }
                    .blur(radius: 80).opacity(0.55)
            }
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack {
            Button { dismiss() } label: { Image(systemName: "chevron.down").font(.title3.weight(.semibold)) }
            Spacer()
            VStack(spacing: 2) {
                Text(player.isPlaying ? "ИГРАЕТ" : "НА ПАУЗЕ").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                Text("Дальше: \(player.upNext.count)").font(.system(size: 13, weight: .semibold))
            }
            Spacer()
            Button { showQueue = true } label: { Image(systemName: "list.bullet").font(.title3) }
        }
        .foregroundStyle(.primary)
        .padding(.top, 8)
    }

    private func info(_ t: Track) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t.title).font(.title2.weight(.bold)).lineLimit(2)
                HStack(spacing: 8) {
                    Text(t.artist).foregroundStyle(.secondary).lineLimit(1)
                    SourceBadge(source: t.source)
                }
            }
            Spacer()
            Button { library.toggleFavorite(t) } label: {
                Image(systemName: library.isFavorite(t) ? "heart.fill" : "heart")
                    .font(.title2)
                    .foregroundStyle(library.isFavorite(t) ? Theme.accent : .primary)
                    .symbolEffect(.bounce, value: library.isFavorite(t))
            }
        }
    }

    private var scrubber: some View {
        let total = max(player.duration, 1)
        return VStack(spacing: 4) {
            Slider(value: Binding(
                get: { scrubbing ?? player.currentTime },
                set: { scrubbing = $0 }
            ), in: 0...total, onEditingChanged: { editing in
                if !editing, let s = scrubbing { player.seek(to: s); scrubbing = nil }
            })
            .tint(Theme.accent)
            HStack {
                Text((scrubbing ?? player.currentTime).mmss)
                Spacer()
                Text("-" + max(total - (scrubbing ?? player.currentTime), 0).mmss)
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private var controls: some View {
        HStack {
            Button { player.shuffle.toggle() } label: {
                Image(systemName: "shuffle").foregroundStyle(player.shuffle ? Theme.accent : .secondary)
            }
            Spacer()
            Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
            Spacer()
            Button { player.togglePlay() } label: {
                ZStack {
                    Circle().fill(Theme.accent).frame(width: 76, height: 76)
                    if player.isBuffering { ProgressView().tint(.black) }
                    else {
                        Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .bold)).foregroundStyle(.black)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
            }
            Spacer()
            Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
            Spacer()
            Button { player.cycleRepeat() } label: {
                Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat")
                    .foregroundStyle(player.repeatMode == .off ? .secondary : Theme.accent)
            }
        }
        .foregroundStyle(.primary)
        .font(.title3)
    }

    private func extras(_ t: Track) -> some View {
        let resolved = library.resolved(t)
        return HStack(spacing: 10) {
            Chip(title: "📻 Похожие") { player.extendWithSimilar(seed: t) }
            if resolved.isOffline {
                Chip(title: "✓ На устройстве", selected: true) {}
            } else if let p = library.downloads[t.id] {
                Chip(title: "Загрузка \(Int(p * 100))%") {}
            } else if t.downloadAllowed {
                Chip(title: "⬇︎ Скачать") { library.download(t) }
            }
            Spacer()
            ShareLink(item: t.streamURL ?? URL(string: "https://audius.co")!, subject: Text(t.title)) {
                Image(systemName: "square.and.arrow.up").foregroundStyle(.secondary)
            }
        }
    }
}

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
