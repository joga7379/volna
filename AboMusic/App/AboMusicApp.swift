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

/// Корневой экран: вкладки + мини-плеер; плеер открывается на весь экран и сворачивается свайпом вниз.
/// Раскладка подстраивается под любой размер окна (обычный iPhone, сложенный и раскрытый iPhone Duo, обе ориентации).
struct RootView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    @State private var showFullPlayer = false

    var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width >= 700
            TabView {
                tab { HomeView() }
                    .tabItem { Label("Главная", systemImage: "house.fill") }
                tab { SearchView() }
                    .tabItem { Label("Поиск", systemImage: "magnifyingglass") }
                tab { LibraryView() }
                    .tabItem { Label("Медиатека", systemImage: "books.vertical.fill") }
                tab { AssistantView() }
                    .tabItem { Label("Ассистент", systemImage: "waveform") }
            }
            .environment(\.isWide, wide)
        }
        .background(Color.black)
        .fullScreenCover(isPresented: $showFullPlayer) {
            NowPlayingView(style: .fullScreen) { showFullPlayer = false }
                .presentationBackground(.clear)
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

    /// Каждая вкладка: свой стек навигации + мини-плеер над таб-баром.
    private func tab<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        NavigationStack {
            content()
                .navigationDestination(for: CollectionSpec.self) { CollectionView(spec: $0) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MiniPlayer { showFullPlayer = true }
        }
    }
}
