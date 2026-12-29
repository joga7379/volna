import Foundation
import Security

/// Секреты храним в Keychain, а не в UserDefaults.
enum Keychain {
    private static let service = "app.abomusic.secrets"

    static func get(_ key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    enum AIProvider: String, CaseIterable, Identifiable {
        case anthropic, openai, gemini
        var id: String { rawValue }
        var title: String {
            switch self {
            case .anthropic: return "Claude (Anthropic)"
            case .openai: return "OpenAI"
            case .gemini: return "Gemini (Google)"
            }
        }
        var defaultModel: String {
            switch self {
            case .anthropic: return "claude-sonnet-5-5"
            case .openai: return "gpt-5-mini"
            case .gemini: return "gemini-flash-latest"
            }
        }
        /// Где взять ключ.
        var keyHint: String {
            switch self {
            case .anthropic: return "console.anthropic.com → API Keys"
            case .openai: return "platform.openai.com → API keys"
            case .gemini: return "aistudio.google.com → Get API key (есть бесплатный лимит)"
            }
        }
        var keychainName: String { self == .anthropic ? "aiKey" : "aiKey.\(rawValue)" }
    }

    /// При смене провайдера подставляем его модель и его ключ — ключи хранятся отдельно для каждого.
    @Published var aiProvider: AIProvider {
        didSet {
            UserDefaults.standard.set(aiProvider.rawValue, forKey: "aiProvider")
            guard oldValue != aiProvider else { return }
            let saved = UserDefaults.standard.string(forKey: "aiModel.\(aiProvider.rawValue)")
            aiModel = (saved == nil || saved == "gemini-3.8-flash") ? aiProvider.defaultModel : saved!
            aiKey = Keychain.get(aiProvider.keychainName) ?? ""
        }
    }
    @Published var aiModel: String {
        didSet { UserDefaults.standard.set(aiModel, forKey: "aiModel.\(aiProvider.rawValue)") }
    }
    @Published var aiKey: String {
        didSet { Keychain.set(aiKey, for: aiProvider.keychainName) }
    }
    @Published var audiusAPIKey: String {
        didSet { Keychain.set(audiusAPIKey, for: "audiusAPIKey") }
    }
    @Published var audiusBearer: String {
        didSet { Keychain.set(audiusBearer, for: "audiusBearer") }
    }
    @Published var autoplaySimilar: Bool {
        didSet { UserDefaults.standard.set(autoplaySimilar, forKey: "autoplaySimilar") }
    }
    /// Apple Music по подписке пользователя (полные треки через системный плеер).
    @Published var appleMusicEnabled: Bool {
        didSet { UserDefaults.standard.set(appleMusicEnabled, forKey: "appleMusicEnabled") }
    }
    /// Плавный переход между треками, секунды (0 — выключен).
    @Published var crossfade: Int {
        didSet { UserDefaults.standard.set(crossfade, forKey: "crossfade") }
    }
    @Published var eqEnabled: Bool {
        didSet { UserDefaults.standard.set(eqEnabled, forKey: "eqEnabled"); Player.shared.equalizerChanged() }
    }
    @Published var eqGains: [Double] {
        didSet { UserDefaults.standard.set(eqGains, forKey: "eqGains"); Player.shared.equalizerChanged() }
    }
    @Published var speakReplies: Bool {
        didSet { UserDefaults.standard.set(speakReplies, forKey: "speakReplies") }
    }

    /// Заголовки для Audius: ключ и токен с api.audius.co/plans.
    /// Ключ ассистента: введённый в настройках, иначе вписанный в личную сборку (только для Gemini).
    var effectiveAIKey: String {
        let k = aiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !k.isEmpty || aiProvider != .gemini { return k }
        return ((Bundle.main.object(forInfoDictionaryKey: "AboGeminiKey") as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Если в настройках пусто — берём ключи, вписанные в личную сборку (Info.plist).
    var audiusHeaders: [String: String] {
        var h: [String: String] = [:]
        let bundled = { (k: String) in (Bundle.main.object(forInfoDictionaryKey: k) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        var key = audiusAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var bearer = audiusBearer.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { key = bundled("AboAudiusKey") }
        if bearer.isEmpty { bearer = bundled("AboAudiusBearer") }
        if !key.isEmpty { h["x-api-key"] = key }
        if !bearer.isEmpty { h["Authorization"] = "Bearer \(bearer)" }
        return h
    }

    private init() {
        let d = UserDefaults.standard
        // Если в личную сборку вписан ключ Gemini и провайдер ещё не выбирали — стартуем с Gemini.
        let hasBundledGemini = !((Bundle.main.object(forInfoDictionaryKey: "AboGeminiKey") as? String) ?? "").isEmpty
        let provider = AIProvider(rawValue: d.string(forKey: "aiProvider") ?? "") ?? (hasBundledGemini ? .gemini : .anthropic)
        aiProvider = provider
        aiModel = d.string(forKey: "aiModel.\(provider.rawValue)") ?? d.string(forKey: "aiModel") ?? provider.defaultModel
        aiKey = Keychain.get(provider.keychainName) ?? ""
        audiusAPIKey = Keychain.get("audiusAPIKey") ?? ""
        audiusBearer = Keychain.get("audiusBearer") ?? ""
        autoplaySimilar = d.object(forKey: "autoplaySimilar") as? Bool ?? true
        speakReplies = d.object(forKey: "speakReplies") as? Bool ?? false
        appleMusicEnabled = d.object(forKey: "appleMusicEnabled") as? Bool ?? false
        crossfade = min(max(d.integer(forKey: "crossfade"), 0), 12)
        eqEnabled = d.bool(forKey: "eqEnabled")
        let g = d.array(forKey: "eqGains") as? [Double] ?? []
        eqGains = g.count == EQ.frequencies.count ? g : [Double](repeating: 0, count: EQ.frequencies.count)
    }
}
