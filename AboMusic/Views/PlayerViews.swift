import SwiftUI
import MediaPlayer
import AVKit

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
                MiniProgressLine(progress: player.progress)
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

// MARK: - Мини-плеер в аксессуаре таб-бара (iOS 26+)

struct AccessoryPlayer: View {
    @EnvironmentObject private var player: Player
    let onOpen: () -> Void

    var body: some View {
        if let t = player.current {
            HStack(spacing: 10) {
                Artwork(url: t.artworkURL, size: 32, corner: 6)
                VStack(alignment: .leading, spacing: 0) {
                    Text(t.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    Text(t.artist).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                PlayCircle(isPlaying: player.isPlaying, size: 36, isBuffering: player.isBuffering) { player.togglePlay() }
                Button { player.next() } label: {
                    Image(systemName: "forward.fill").font(.system(size: 18, weight: .bold)).frame(width: 36, height: 36)
                }
                .foregroundStyle(.white)
            }
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
            .onTapGesture(perform: onOpen)
        }
    }
}

// MARK: - Экран «Сейчас играет» (в стиле Apple Music: размытая обложка, хват сверху, свайп вниз — свернуть)

struct NowPlayingView: View {
    enum Style { case fullScreen, panel }

    var style: Style = .fullScreen
    /// Свернуть плеер.
    let onCollapse: () -> Void

    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @State private var scrubbing: Double?
    @State private var showQueue = false
    @State private var showEQ = false
    /// Сдвиг при свайпе вниз. GestureState сам возвращается в ноль, даже если жест оборвала система
    /// (Пункт управления, уведомления, меню), поэтому плеер не может застрять на полпути.
    @GestureState private var dragY: CGFloat = 0
    @State private var screenWidth: CGFloat = 0

    /// Высота всего, кроме обложки: полоска, название, перемотка, кнопки, громкость, нижний ряд и отступы.
    private static let chromeHeight: CGFloat = 400

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            // Низкий широкий экран (сложенный телефон боком): обложка слева, управление справа.
            let sideBySide = w > h * 1.25 && h < 560
            Group {
                if let t = player.current {
                    if sideBySide {
                        HStack(spacing: 32) {
                            artwork(t, size: min(h - 60, w * 0.42))
                            controlsColumn(t).frame(maxWidth: 520)
                        }
                        .padding(.horizontal, 32)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        // Колонка по центру; на раскрытом Duo ограничиваем ширину, как у Apple Music.
                        let colW = min(w - 48, w > h ? max(w * 0.5, 480) : 680)
                        VStack(spacing: 0) {
                            grabber.padding(.top, 8)
                            Spacer(minLength: 12)
                            artwork(t, size: min(colW, h * (w > h ? 0.46 : 0.42), h - Self.chromeHeight))
                            Spacer(minLength: 16)
                            controlsColumn(t).frame(width: colW)
                            Spacer(minLength: 8)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    VStack(spacing: 12) {
                        grabber
                        Spacer()
                        Image(systemName: "music.note").font(.largeTitle).foregroundStyle(Theme.accent)
                        Text("Ничего не играет").foregroundStyle(Theme.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .frame(width: w, height: h)
            // В альбомной — слева над обложкой, чтобы не задевать кнопки справа.
            .overlay(alignment: sideBySide ? .topLeading : .topTrailing) {
                SleepBadge().padding(.top, 8).padding(.horizontal, sideBySide ? 40 : 16)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }
        .background { background }
        .offset(y: max(dragY, 0))
        .gesture(dismissDrag)
        .animation(.interactiveSpring(response: 0.35, dampingFraction: 0.85), value: dragY)
        .sheet(isPresented: $showEQ) {
            NavigationStack {
                EqualizerView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { showEQ = false } } }
            }
        }
        .sheet(isPresented: $showQueue) { QueueView().presentationDetents([.medium, .large]) }
    }

    // MARK: Свайп вниз

    private var grabber: some View {
        Capsule().fill(.white.opacity(0.45)).frame(width: 44, height: 5)
            .padding(.vertical, 6)
            .contentShape(Rectangle().inset(by: -20))
            .onTapGesture(perform: onCollapse)
            .accessibilityLabel("Свернуть плеер")
    }

    private var dismissDrag: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .global)
            .updating($dragY) { v, y, _ in
                if Self.isDismiss(start: v.startLocation, move: v.translation, width: screenWidth) { y = v.translation.height }
            }
            .onEnded { v in
                guard Self.isDismiss(start: v.startLocation, move: v.translation, width: screenWidth) else { return }
                if v.translation.height > 140 || v.predictedEndTranslation.height > 380 { onCollapse() }
            }
    }

    /// Свайп вниз наш, только если он вертикальный (не мешает ползункам) и начат не у самого верхнего края:
    /// оттуда система вызывает Пункт управления и уведомления. По центру края — полоска закрытия, там можно.
    nonisolated static func isDismiss(start: CGPoint, move: CGSize, width: CGFloat) -> Bool {
        guard move.height > 0, abs(move.height) > abs(move.width) else { return false }
        let onGrabber = width > 0 && abs(start.x - width / 2) < 50
        return start.y > 44 || onGrabber
    }

    // MARK: Фон

    private var background: some View {
        ZStack {
            Color.black
            LiveBackground(url: player.current?.artworkURL)
            LinearGradient(colors: [.black.opacity(0.15), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    // MARK: Части

    private func artwork(_ t: Track, size: CGFloat) -> some View {
        Artwork(url: t.artworkURL, size: max(size, 120), corner: 12,
                icon: t.isLive ? "antenna.radiowaves.left.and.right" : "waveform")
            .shadow(color: .black.opacity(0.45), radius: 30, y: 18)
            .scaleEffect(player.isPlaying || t.isLive ? 1 : 0.86)
            .animation(.spring(response: 0.5, dampingFraction: 0.72), value: player.isPlaying)
    }

    private func controlsColumn(_ t: Track) -> some View {
        VStack(spacing: 18) {
            titleRow(t)
            progress(t)
            transport(t)
            VolumeBar()
            bottomRow(t)
        }
    }

    private func titleRow(_ t: Track) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(t.title)
                    .font(.system(size: 22, weight: .bold))
                    .lineLimit(1)
                Text(t.artist)
                    .font(.system(size: 20))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            Button { library.toggleFavorite(t) } label: {
                Image(systemName: library.isFavorite(t) ? "star.fill" : "star")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(library.isFavorite(t) ? Theme.accent : .white)
                    .symbolEffect(.bounce, value: library.isFavorite(t))
                    .frame(width: 40, height: 40)
            }
            .accessibilityLabel("Избранное")
            Menu {
                TrackMenuItems(track: t)
                Divider()
                Menu { SleepMenuItems(live: t.isLive) } label: { Label("Таймер сна", systemImage: "moon.zzz") }
                Button { showEQ = true } label: { Label("Эквалайзер", systemImage: "slider.vertical.3") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 22, weight: .bold))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(.white.opacity(0.12)))
            }
            .accessibilityLabel("Ещё")
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func progress(_ t: Track) -> some View {
        if t.isLive {
            HStack(spacing: 8) {
                Circle().fill(.red).frame(width: 8, height: 8)
                Text("ПРЯМОЙ ЭФИР").font(.caption.weight(.heavy))
                Spacer()
                if let q = player.quality { QualityBadge(text: q) }
            }
            .foregroundStyle(.white)
            .frame(height: 40)
        } else {
            SeekSection(progress: player.progress, quality: player.quality)
        }
    }

    /// Назад / Play / Вперёд стоят компактной группой по центру (под большой палец),
    /// перемешивание и повтор — по краям, как в Apple Music.
    private func transport(_ t: Track) -> some View {
        HStack(spacing: 0) {
            Group {
                if t.isSpoken {
                    Button { player.cycleSpokenRate() } label: {
                        Text(String(format: "%gx", player.spokenRate))
                            .font(.system(size: 15, weight: .heavy))
                            .foregroundStyle(player.spokenRate == 1 ? .white.opacity(0.55) : Theme.accent)
                            .frame(width: 44, height: 44)
                    }
                } else {
                    ControlIcon(system: "shuffle", active: player.shuffle, size: 18) { player.shuffle.toggle() }
                        .opacity(player.shuffle ? 1 : 0.55)
                }
            }
            Spacer(minLength: 4)
            HStack(spacing: 30) {
                if t.isSpoken {
                    ControlIcon(system: "gobackward.15", size: 30) { player.skip(by: -15) }
                } else {
                    ControlIcon(system: "backward.fill", size: 32) { player.previous() }
                        .accessibilityLabel("Назад")
                }
                PlayCircle(isPlaying: player.isPlaying, size: 76, isBuffering: player.isBuffering) { player.togglePlay() }
                if t.isSpoken {
                    ControlIcon(system: "goforward.30", size: 30) { player.skip(by: 30) }
                } else {
                    ControlIcon(system: "forward.fill", size: 32) { player.next() }
                        .accessibilityLabel("Вперёд")
                }
            }
            Spacer(minLength: 4)
            ControlIcon(system: player.repeatMode == .one ? "repeat.1" : "repeat",
                        active: player.repeatMode != .off, size: 18) { player.cycleRepeat() }
                .opacity(player.repeatMode == .off ? 0.55 : 1)
                .accessibilityLabel("Повтор")
        }
    }

    private func bottomRow(_ t: Track) -> some View {
        HStack {
            HStack(spacing: 6) {
                AirPlayButton().frame(width: 44, height: 44)
                OutputRouteLabel().frame(maxWidth: 160, alignment: .leading)
            }
            Spacer()
            Button { player.hideCurrent() } label: {
                Image(systemName: "xmark").font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Не показывать трек")
            Spacer()
            AddToButton(track: t) {
                Image(systemName: "plus.circle").font(.system(size: 22, weight: .semibold)).frame(width: 44, height: 44)
            }
            Spacer()
            if !t.isSpoken && !t.isLive {
                Button { player.extendWithSimilar(seed: t) } label: {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 20, weight: .semibold)).frame(width: 44, height: 44)
                }
                .accessibilityLabel("Похожие")
                Spacer()
            }
            Button { showQueue = true } label: {
                Image(systemName: "list.bullet").font(.system(size: 22, weight: .semibold)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Очередь")
        }
        .foregroundStyle(.white.opacity(0.75))
    }
}

// MARK: - Таймер сна

struct SleepMenuItems: View {
    let live: Bool
    @ObservedObject private var sleep = SleepTimer.shared

    var body: some View {
        ForEach([15, 30, 60], id: \.self) { m in
            Button { set(.minutes(m)) } label: { row(m == 60 ? "1 час" : "\(m) минут", sleep.mode == .minutes(m)) }
        }
        if !live { Button { set(.endOfTrack) } label: { row("До конца трека", sleep.mode == .endOfTrack) } }
        if sleep.mode != nil {
            Button(role: .destructive) { sleep.cancel() } label: { Label("Выключить таймер", systemImage: "xmark") }
        }
    }

    private func set(_ m: SleepTimer.Mode) { Haptics.tap(); sleep.start(m) }

    @ViewBuilder
    private func row(_ title: String, _ on: Bool) -> some View {
        if on { Label(title, systemImage: "checkmark") } else { Text(title) }
    }
}

/// Плашка с обратным отсчётом; нажатие — поменять или выключить.
struct SleepBadge: View {
    @ObservedObject private var sleep = SleepTimer.shared

    var body: some View {
        if let mode = sleep.mode {
            Menu { SleepMenuItems(live: false) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "moon.zzz.fill")
                    Text(mode == .endOfTrack ? "До конца трека" : (sleep.remaining ?? 0).mmss).monospacedDigit()
                }
                .font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(Capsule().fill(.black.opacity(0.35)))
                .foregroundStyle(.white)
            }
            .transition(.opacity)
        }
    }
}

/// Полоса прогресса мини-плеера (обновляется сама, не трогая остальной экран).
struct MiniProgressLine: View {
    @ObservedObject var progress: PlaybackProgress
    var body: some View {
        GeometryReader { g in
            Capsule().fill(.white.opacity(0.15))
            Capsule().fill(Theme.accent)
                .frame(width: progress.duration > 0 ? g.size.width * min(progress.currentTime / progress.duration, 1) : 0)
        }
    }
}

/// Перемотка и таймеры полноэкранного плеера.

/// Плашка качества звука, как «Lossless» в Apple Music.
struct QualityBadge: View {
    let text: String
    private var lossless: Bool { text.hasPrefix("Lossless") }

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: lossless ? "waveform.badge.magnifyingglass" : "waveform")
                .font(.system(size: 11, weight: .bold))
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 9).padding(.vertical, 4)
        .background(Capsule().fill(.white.opacity(0.14)))
        .foregroundStyle(.white.opacity(lossless ? 0.95 : 0.75))
        .transition(.opacity)
    }
}

/// Тонкая полоса прогресса, утолщается при перетаскивании (как в Apple Music).

/// Системный регулятор громкости.

/// Кнопка AirPlay / вывода звука.
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor.white.withAlphaComponent(0.75)
        v.activeTintColor = UIColor(Theme.accent)
        v.prioritizesVideoDevices = false
        return v
    }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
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
        Button { Haptics.tap(); action() } label: {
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

// MARK: - «Живые» ползунки в стиле Apple Music

/// Тонкая полоса, которая при касании плавно утолщается и растягивается; тянется относительно пальца.
struct ElasticBar: View {
    /// 0...1
    let value: Double
    var dimmed = false
    let onBegin: () -> Void
    let onChange: (Double) -> Void
    let onEnd: () -> Void

    @State private var active = false
    /// Палец на полосе. Сбрасывается и при обрыве жеста системой — тогда отпускаем ползунок сами.
    @GestureState private var touching = false
    @State private var startValue: Double = 0
    @State private var edge: Int = 0   // -1 / 0 / 1 — упёрлись в край (для «резинки» и отклика)

    var body: some View {
        GeometryReader { g in
            let frac = min(max(value, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(active ? 0.28 : 0.2))
                Capsule().fill(.white.opacity(active ? 1 : (dimmed ? 0.55 : 0.8)))
                    .frame(width: g.size.width * frac)
            }
            .frame(height: active ? 14 : 7)
            .clipShape(Capsule())
            .scaleEffect(x: active ? 1.025 : 1, anchor: edge < 0 ? .trailing : (edge > 0 ? .leading : .center))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($touching) { _, on, _ in on = true }
                    .onChanged { v in
                        if !active {
                            active = true
                            startValue = frac
                            Haptics.grab()
                            onBegin()
                        }
                        let raw = startValue + Double(v.translation.width / g.size.width)
                        let clamped = min(max(raw, 0), 1)
                        let newEdge = raw <= 0 ? -1 : (raw >= 1 ? 1 : 0)
                        if newEdge != 0 && newEdge != edge { Haptics.edge() }
                        edge = newEdge
                        onChange(clamped)
                    }
                    .onEnded { _ in finish() }
            )
            .onChange(of: touching) { _, on in if !on { finish() } }
            .animation(.spring(response: 0.32, dampingFraction: 0.72), value: active)
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: edge)
        }
        .frame(height: 30)
    }

    private func finish() {
        guard active else { return }
        active = false
        edge = 0
        Haptics.release()
        onEnd()
    }
}

/// Перемотка и таймеры полноэкранного плеера.
struct SeekSection: View {
    @ObservedObject var progress: PlaybackProgress
    let quality: String?
    @State private var scrubbing: Double?

    var body: some View {
        let total = max(progress.duration, 1)
        let value = scrubbing ?? progress.currentTime
        let dragging = scrubbing != nil
        VStack(spacing: 4) {
            ElasticBar(value: value / total) {
                scrubbing = progress.currentTime
            } onChange: { frac in
                scrubbing = frac * total
            } onEnd: {
                if let s = scrubbing { Player.shared.seek(to: s) }
                scrubbing = nil
            }
            HStack {
                Text(value.mmss)
                Spacer()
                if let quality { QualityBadge(text: quality).opacity(dragging ? 0 : 1) }
                Spacer()
                Text("−" + max(total - value, 0).mmss)
            }
            .font(.system(size: dragging ? 13 : 12, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white.opacity(dragging ? 0.95 : 0.55))
            .animation(.easeOut(duration: 0.2), value: dragging)
        }
    }
}

/// Громкость: свой «живой» ползунок поверх системной громкости.
struct VolumeBar: View {
    @StateObject private var volume = SystemVolume()
    @State private var dragging = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 13, weight: .semibold))
                .scaleEffect(dragging && volume.level < 0.02 ? 1.25 : 1)
            ElasticBar(value: Double(volume.level), dimmed: true) {
                dragging = true
                volume.isDragging = true
            } onChange: { v in
                volume.set(Float(v))
            } onEnd: {
                dragging = false
                volume.isDragging = false
            }
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 13, weight: .semibold))
                .symbolEffect(.variableColor.iterative, isActive: dragging && volume.level > 0.98)
                .scaleEffect(dragging && volume.level > 0.98 ? 1.2 : 1)
        }
        .foregroundStyle(.white.opacity(dragging ? 0.95 : 0.6))
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: dragging)
        .background(SystemVolumeHost(volume: volume).frame(width: 1, height: 1).opacity(0.01))
    }
}

/// Системная громкость. Следим тремя способами сразу, чтобы ползунок всегда совпадал
/// с кнопками на корпусе и Пунктом управления:
/// 1) KVO outputVolume, 2) системное уведомление об изменении громкости,
/// 3) значение скрытого системного слайдера (MPVolumeView обновляет его сам) + лёгкий опрос как страховка.
@MainActor
final class SystemVolume: NSObject, ObservableObject {
    @Published var level: Float = AVAudioSession.sharedInstance().outputVolume
    /// Пока пользователь тянет ползунок, внешние обновления не перебивают палец.
    var isDragging = false
    weak var slider: UISlider? {
        didSet {
            oldValue?.removeTarget(self, action: #selector(sliderChanged(_:)), for: .valueChanged)
            slider?.addTarget(self, action: #selector(sliderChanged(_:)), for: .valueChanged)
            if let v = slider?.value { apply(v) }
        }
    }
    private var obs: NSKeyValueObservation?
    private var timer: Timer?
    private var tokens: [NSObjectProtocol] = []

    override init() {
        super.init()
        // Сессию здесь НЕ активируем: повторная активация прерывает системный плеер Apple Music.
        obs = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { [weak self] _, ch in
            let v = ch.newValue ?? 0
            Task { @MainActor in self?.apply(v) }
        }
        for name in ["SystemVolumeDidChange", "AVSystemController_SystemVolumeDidChangeNotification"] {
            let t = NotificationCenter.default.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] note in
                let v = (note.userInfo?["Volume"] as? Float) ?? (note.userInfo?["AVSystemController_AudioVolumeNotificationParameter"] as? Float)
                MainActor.assumeIsolated { self?.refresh(hint: v) }
            }
            tokens.append(t)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(hint: nil) }
        }
    }

    deinit {
        timer?.invalidate()
        tokens.forEach { NotificationCenter.default.removeObserver($0) }
    }

    @objc private func sliderChanged(_ s: UISlider) { apply(s.value) }

    private func refresh(hint: Float?) {
        if let hint { apply(hint); return }
        // Скрытый системный слайдер — самый надёжный источник; затем сессия.
        if let v = slider?.value { apply(v) } else { apply(AVAudioSession.sharedInstance().outputVolume) }
    }

    private func apply(_ v: Float) {
        guard !isDragging, abs(v - level) > 0.004 else { return }
        withAnimation(.easeOut(duration: 0.15)) { level = v }
    }

    func set(_ v: Float) {
        level = v
        slider?.value = v
        slider?.sendActions(for: .valueChanged)
    }
}

struct SystemVolumeHost: UIViewRepresentable {
    let volume: SystemVolume
    func makeUIView(context: Context) -> MPVolumeView {
        let v = MPVolumeView(frame: CGRect(x: -100, y: -100, width: 2, height: 2))
        v.alpha = 0.01
        v.isUserInteractionEnabled = false
        attach(v)
        return v
    }
    func updateUIView(_ uiView: MPVolumeView, context: Context) { attach(uiView) }

    /// Слайдер внутри MPVolumeView появляется не сразу — подхватываем его, когда он есть.
    private func attach(_ v: MPVolumeView) {
        let vol = volume
        Task { @MainActor in
            for _ in 0..<10 {
                if let s = v.subviews.compactMap({ $0 as? UISlider }).first {
                    if vol.slider !== s { vol.slider = s }
                    return
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }
}

/// Устройство вывода звука (AirPods, колонка), как подпись в Apple Music.
struct OutputRouteLabel: View {
    @State private var name: String?
    @State private var icon = "airplayaudio"

    var body: some View {
        Group {
            if let name {
                Label(name, systemImage: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)) { _ in refresh() }
    }

    private func refresh() {
        guard let out = AVAudioSession.sharedInstance().currentRoute.outputs.first else { name = nil; return }
        switch out.portType {
        case .builtInSpeaker, .builtInReceiver: name = nil
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: name = out.portName; icon = "headphones"
        case .airPlay: name = out.portName; icon = "airplayaudio"
        case .headphones: name = out.portName; icon = "headphones"
        case .carAudio: name = out.portName; icon = "car.fill"
        default: name = out.portName; icon = "hifispeaker.fill"
        }
    }
}

enum Haptics {
    @MainActor static func grab() { UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.7) }
    @MainActor static func edge() { UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 0.6) }
    @MainActor static func release() { UIImpactFeedbackGenerator(style: .soft).impactOccurred(intensity: 0.5) }
    @MainActor static func tap() { UISelectionFeedbackGenerator().selectionChanged() }
}
