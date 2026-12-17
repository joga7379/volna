import SwiftUI

@main
struct AboMusicApp: App {
    @StateObject private var settings = AppSettings.shared
    @StateObject private var library = Library.shared
    @StateObject private var player = Player.shared
    @StateObject private var assistant = Assistant.shared
    @StateObject private var voice = Voice.shared

    init() {
        // OLED: чистый чёрный под навигацией и таб-баром.
        let nav = UINavigationBarAppearance()
        nav.configureWithOpaqueBackground()
        nav.backgroundColor = .black
        nav.shadowColor = .clear
        nav.titleTextAttributes = [.foregroundColor: UIColor.white]
        nav.largeTitleTextAttributes = [.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 34, weight: .heavy)]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
        UINavigationBar.appearance().compactAppearance = nav
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(library)
                .environmentObject(player)
                .environmentObject(assistant)
                .environmentObject(voice)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

/// Корневой экран. Сам решает раскладку по размеру окна:
/// — обычный iPhone и вертикальный Duo: вкладки + мини-плеер + полноэкранный плеер;
/// — раскрытый Duo горизонтально (широкое окно): плеер постоянной панелью слева, контент справа.
struct RootView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @State private var showFullPlayer = false
    @State private var panelOpen = true

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700 && geo.size.width > geo.size.height * 1.05
            let panelWidth = min(max(geo.size.width * 0.38, 340), 460)
            let showPanel = wide && panelOpen && player.current != nil

            HStack(spacing: 0) {
                if showPanel {
                    NowPlayingView(style: .panel) { withAnimation(.snappy) { panelOpen = false } }
                        .frame(width: panelWidth)
                        .padding([.leading, .vertical], 8)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                tabs(showMini: !showPanel, wide: wide)
            }
            .background(Color.black)
            .environment(\.isWide, wide)
            .animation(.snappy, value: showPanel)
            .onChange(of: wide) { if wide { showFullPlayer = false } }
        }
        .ignoresSafeArea(.keyboard)
        .fullScreenCover(isPresented: $showFullPlayer) {
            NowPlayingView(style: .fullScreen) { showFullPlayer = false }
        }
        .alert("Ошибка", isPresented: Binding(
            get: { library.lastError != nil },
            set: { if !$0 { library.lastError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.lastError ?? "")
        }
    }

    private func tabs(showMini: Bool, wide: Bool) -> some View {
        TabView {
            tab(showMini: showMini, wide: wide) { HomeView() }
                .tabItem { Label("Главная", systemImage: "house.fill") }
            tab(showMini: showMini, wide: wide) { SearchView() }
                .tabItem { Label("Поиск", systemImage: "magnifyingglass") }
            tab(showMini: showMini, wide: wide) { LibraryView() }
                .tabItem { Label("Медиатека", systemImage: "books.vertical.fill") }
            tab(showMini: showMini, wide: wide) { AssistantView() }
                .tabItem { Label("Ассистент", systemImage: "waveform") }
        }
    }

    /// Каждая вкладка: свой стек навигации + мини-плеер над таб-баром.
    private func tab<V: View>(showMini: Bool, wide: Bool, @ViewBuilder _ content: () -> V) -> some View {
        NavigationStack {
            content()
                .navigationDestination(for: CollectionSpec.self) { CollectionView(spec: $0) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if showMini {
                MiniPlayer {
                    if wide { withAnimation(.snappy) { panelOpen = true } } else { showFullPlayer = true }
                }
            }
        }
    }
}
