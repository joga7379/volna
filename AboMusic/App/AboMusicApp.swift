import SwiftUI

@main
struct AboMusicApp: App {
    @StateObject private var settings = AppSettings.shared
    @StateObject private var library = Library.shared
    @StateObject private var player = Player.shared
    @StateObject private var assistant = Assistant.shared
    @StateObject private var voice = Voice.shared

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

struct RootView: View {
    @EnvironmentObject private var library: Library
    @State private var showPlayer = false

    var body: some View {
        TabView {
            tab { HomeView() }
                .tabItem { Label("Главная", systemImage: "house.fill") }
            tab { SearchView() }
                .tabItem { Label("Поиск", systemImage: "magnifyingglass") }
            tab { LibraryView() }
                .tabItem { Label("Медиатека", systemImage: "music.note.list") }
            tab { AssistantView() }
                .tabItem { Label("Ассистент", systemImage: "waveform") }
            tab { SettingsView() }
                .tabItem { Label("Ещё", systemImage: "gearshape") }
        }
        .fullScreenCover(isPresented: $showPlayer) { NowPlayingView() }
        .alert("Ошибка", isPresented: Binding(
            get: { library.lastError != nil },
            set: { if !$0 { library.lastError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.lastError ?? "")
        }
    }

    /// Каждая вкладка: свой стек навигации + мини-плеер над таббаром.
    private func tab<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        NavigationStack { content() }
            .safeAreaInset(edge: .bottom, spacing: 0) { MiniPlayer(showFull: $showPlayer) }
    }
}
