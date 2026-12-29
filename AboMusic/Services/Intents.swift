import AppIntents
import Foundation

/// Команды для Siri и «Быстрых команд». Выполняются без открытия приложения.
private enum IntentFailure: Error, CustomLocalizedStringResourceConvertible {
    case empty(String)
    var localizedStringResource: LocalizedStringResource {
        switch self { case .empty(let s): return "\(s)" }
    }
}

struct PlayMyMixIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Включить мой микс"
    static let description = IntentDescription("Избранное вперемешку с новым по твоим вкусам.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let mix = await Catalog.myMix()
        guard !mix.isEmpty else { throw IntentFailure.empty("Не получилось собрать микс. Проверь интернет.") }
        Player.shared.playStation(mix, context: "mymix")
        return .result(dialog: "Включаю твой микс")
    }
}

struct PlayRadioIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Запустить радио"
    static let description = IntentDescription("Живая радиостанция: популярная или по жанру.")

    @Parameter(title: "Жанр", description: "Например: jazz, rock, lofi. Пусто — популярное радио.")
    var genre: String?

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        var list: [Track] = []
        if let g = genre?.trimmingCharacters(in: .whitespaces), !g.isEmpty {
            list = (try? await Catalog.radio.byTag(g.lowercased())) ?? []
        }
        if list.isEmpty { list = (try? await Catalog.radio.hitsRussia()) ?? [] }
        if list.isEmpty { list = (try? await Catalog.radio.top()) ?? [] }
        guard let first = list.first else { throw IntentFailure.empty("Радио сейчас не отвечает.") }
        Player.shared.playStation(list, context: "radio:siri")
        return .result(dialog: "Включаю радио \(first.title)")
    }
}

struct PlayFavoritesIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Включить избранное"
    static let description = IntentDescription("Избранные треки вперемешку.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let list = Library.shared.favoriteTracks.filter { !$0.isSpoken && !$0.isLive }
        guard !list.isEmpty else { throw IntentFailure.empty("В избранном пока пусто.") }
        Player.shared.playStation(list.shuffled(), context: "favorites")
        return .result(dialog: "Включаю избранное")
    }
}

struct ResumeIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Продолжить музыку"
    static let description = IntentDescription("Продолжает с того места, где остановился.")

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard Player.shared.current != nil else { throw IntentFailure.empty("Пока нечего продолжать.") }
        Player.shared.resume()
        return .result(dialog: "Продолжаю")
    }
}

struct PlayQueryIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Включить музыку по запросу"
    static let description = IntentDescription("Ищет артиста, песню или жанр и включает найденное.")

    @Parameter(title: "Что включить", requestValueDialog: "Что включить?")
    var query: String

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let found = await Catalog.search(query).tracks
        guard let first = found.first else { throw IntentFailure.empty("Ничего не нашлось.") }
        Player.shared.playStation(found, context: "siri")
        return .result(dialog: "Включаю: \(first.artist), \(first.title)")
    }
}

struct SleepTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Таймер сна"
    static let description = IntentDescription("Музыка плавно стихнет и остановится через указанное время.")

    @Parameter(title: "Минуты", default: 30, inclusiveRange: (1, 600))
    var minutes: Int

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        SleepTimer.shared.start(.minutes(minutes))
        return .result(dialog: "Таймер сна на \(minutes) мин")
    }
}

struct AboMusicShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: PlayMyMixIntent(), phrases: [
            "Включи мой микс в \(.applicationName)", "Мой микс в \(.applicationName)", "\(.applicationName) мой микс"
        ], shortTitle: "Мой микс", systemImageName: "sparkles")
        AppShortcut(intent: PlayRadioIntent(), phrases: [
            "Запусти радио в \(.applicationName)", "Включи радио в \(.applicationName)", "\(.applicationName) радио"
        ], shortTitle: "Радио", systemImageName: "antenna.radiowaves.left.and.right")
        AppShortcut(intent: PlayFavoritesIntent(), phrases: [
            "Включи избранное в \(.applicationName)", "\(.applicationName) избранное"
        ], shortTitle: "Избранное", systemImageName: "heart.fill")
        AppShortcut(intent: ResumeIntent(), phrases: [
            "Продолжи музыку в \(.applicationName)", "Продолжи \(.applicationName)"
        ], shortTitle: "Продолжить", systemImageName: "play.fill")
        AppShortcut(intent: PlayQueryIntent(), phrases: [
            "Включи музыку в \(.applicationName)", "Найди музыку в \(.applicationName)"
        ], shortTitle: "По запросу", systemImageName: "magnifyingglass")
        AppShortcut(intent: SleepTimerIntent(), phrases: [
            "Таймер сна в \(.applicationName)", "Поставь таймер сна в \(.applicationName)"
        ], shortTitle: "Таймер сна", systemImageName: "moon.zzz.fill")
    }
}
