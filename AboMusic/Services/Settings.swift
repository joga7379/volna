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
        case anthropic, openai
        var id: String { rawValue }
        var title: String { self == .anthropic ? "Claude (Anthropic)" : "OpenAI" }
        var defaultModel: String { self == .anthropic ? "claude-sonnet-5-5" : "gpt-5-mini" }
    }

    @Published var aiProvider: AIProvider {
        didSet { UserDefaults.standard.set(aiProvider.rawValue, forKey: "aiProvider") }
    }
    @Published var aiModel: String {
        didSet { UserDefaults.standard.set(aiModel, forKey: "aiModel") }
    }
    @Published var aiKey: String {
        didSet { Keychain.set(aiKey, for: "aiKey") }
    }
    @Published var jamendoClientID: String {
        didSet { Keychain.set(jamendoClientID, for: "jamendoClientID") }
    }
    @Published var audiusAPIKey: String {
        didSet { Keychain.set(audiusAPIKey, for: "audiusAPIKey") }
    }
    @Published var autoplaySimilar: Bool {
        didSet { UserDefaults.standard.set(autoplaySimilar, forKey: "autoplaySimilar") }
    }
    @Published var speakReplies: Bool {
        didSet { UserDefaults.standard.set(speakReplies, forKey: "speakReplies") }
    }

    /// Тестовый client_id из документации Jamendo — только для проверки.
    static let jamendoTestClientID = "709fa152"

    var effectiveJamendoClientID: String {
        jamendoClientID.isEmpty ? Self.jamendoTestClientID : jamendoClientID
    }

    private init() {
        let d = UserDefaults.standard
        let provider = AIProvider(rawValue: d.string(forKey: "aiProvider") ?? "") ?? .anthropic
        aiProvider = provider
        aiModel = d.string(forKey: "aiModel") ?? provider.defaultModel
        aiKey = Keychain.get("aiKey") ?? ""
        jamendoClientID = Keychain.get("jamendoClientID") ?? ""
        audiusAPIKey = Keychain.get("audiusAPIKey") ?? ""
        autoplaySimilar = d.object(forKey: "autoplaySimilar") as? Bool ?? true
        speakReplies = d.object(forKey: "speakReplies") as? Bool ?? false
    }
}
