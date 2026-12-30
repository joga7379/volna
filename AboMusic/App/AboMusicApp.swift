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
        // На iOS 26+ непрозрачная шапка закрывает крупный заголовок, поэтому у верхнего края она прозрачная.
        let edge = UINavigationBarAppearance()
        edge.configureWithTransparentBackground()
        edge.titleTextAttributes = [.foregroundColor: UIColor.white]
        edge.largeTitleTextAttributes = [.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 34, weight: .heavy)]
        nav.shadowColor = .clear
        nav.titleTextAttributes = [.foregroundColor: UIColor.white]
        nav.largeTitleTextAttributes = [.foregroundColor: UIColor.white, .font: UIFont.systemFont(ofSize: 34, weight: .heavy)]
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = edge
        UINavigationBar.appearance().compactAppearance = nav
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demo") { Demo.seed() }
        #endif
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
            tabs
                .environment(\.isWide, geo.size.width >= 700)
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

    private var tabView: some View {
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
    }

    /// iOS 26+: мини-плеер — системный аксессуар таб-бара, как в Apple Music.
    /// Система сама отодвигает контент (поля ввода, списки) и прячет его, когда ничего не играет.
    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 26.1, *) {
            tabView
                .tabViewBottomAccessory(isEnabled: player.current != nil) {
                    AccessoryPlayer { showFullPlayer = true }
                }
                .tabBarMinimizeBehavior(.onScrollDown)
        } else {
            tabView
        }
    }

    /// Каждая вкладка: свой стек навигации. На старых iOS мини-плеер вставляется в саму страницу,
    /// чтобы он отодвигал контент, а не перекрывал его.
    private func tab<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        NavigationStack {
            content()
                .navigationDestination(for: CollectionSpec.self) { CollectionView(spec: $0) }
                .modifier(LegacyMiniPlayerInset { showFullPlayer = true })
        }
    }
}

/// Для iOS ниже 26.1: мини-плеер как отступ снизу у самой страницы.
private struct LegacyMiniPlayerInset: ViewModifier {
    let onOpen: () -> Void
    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) { MiniPlayer(onOpen: onOpen) }
        }
    }
}
