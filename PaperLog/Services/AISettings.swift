import Foundation
import Observation
import PaperCore
import Security

enum AIService: String, CaseIterable, Identifiable {
    case onDevice, anthropic, openAI, custom
    var id: Self { self }
    var title: String {
        switch self {
        case .onDevice: "On-device"
        case .anthropic: "Anthropic"
        case .openAI: "OpenAI"
        case .custom: "Compatible server"
        }
    }
    var defaultURL: String {
        switch self {
        case .onDevice: ""
        case .anthropic: AnthropicProvider.defaultBaseURL.absoluteString
        case .openAI: OpenAIProvider.defaultBaseURL.absoluteString
        case .custom: "http://localhost:11434/v1"
        }
    }
}

/// Which model answers. Keys are typed in by the reader and kept in the Keychain; the app ships none.
@Observable final class AISettings {
    @ObservationIgnored private let defaults: UserDefaults

    var service: AIService { didSet { defaults.set(service.rawValue, forKey: "ai.service") } }
    var includeImages: Bool { didSet { defaults.set(includeImages, forKey: "ai.images") } }
    private var models: [String: String] { didSet { defaults.set(models, forKey: "ai.models") } }
    private var urls: [String: String] { didSet { defaults.set(urls, forKey: "ai.urls") } }
    private var keys: [String: String]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        service = defaults.string(forKey: "ai.service").flatMap(AIService.init) ?? .onDevice
        includeImages = defaults.object(forKey: "ai.images") as? Bool ?? true
        models = defaults.dictionary(forKey: "ai.models") as? [String: String] ?? [:]
        urls = defaults.dictionary(forKey: "ai.urls") as? [String: String] ?? [:]
        keys = Dictionary(uniqueKeysWithValues: AIService.allCases.compactMap { s in Keychain.read(s.rawValue).map { (s.rawValue, $0) } })
    }

    var model: String {
        get { models[service.rawValue] ?? (service == .anthropic ? AnthropicProvider.defaultModel : "") }
        set { models[service.rawValue] = newValue }
    }
    var baseURL: String {
        get { urls[service.rawValue] ?? service.defaultURL }
        set { urls[service.rawValue] = newValue }
    }
    var key: String {
        get { keys[service.rawValue] ?? "" }
        set {
            let value = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            keys[service.rawValue] = value
            Keychain.write(value, for: service.rawValue)
        }
    }

    /// Why questions can't be answered yet, or nil when they can.
    var missing: String? {
        switch service {
        case .onDevice: OnDeviceProvider.unavailableReason
        case .anthropic, .openAI: key.isEmpty ? "Add your \(service.title) API key to ask questions." : (model.isEmpty ? "Choose a model in Settings." : nil)
        case .custom: model.isEmpty ? "Choose a model in Settings." : (URL(string: baseURL)?.host() == nil ? "Enter the server’s address in Settings." : nil)
        }
    }

    var provider: (any AIProvider)? {
        guard missing == nil else { return nil }
        switch service {
        case .onDevice: return OnDeviceProvider()
        case .anthropic: return URL(string: baseURL).map { AnthropicProvider(model: model, apiKey: key, baseURL: $0) }
        case .openAI, .custom: return URL(string: baseURL).map { OpenAIProvider(name: service.title, model: model, apiKey: key, baseURL: $0) }
        }
    }

    func availableModels() async throws -> [String] {
        guard let url = URL(string: baseURL) else { return [] }
        switch service {
        case .onDevice: return []
        case .anthropic: return try await AnthropicProvider.models(apiKey: key, baseURL: url)
        case .openAI, .custom: return try await OpenAIProvider.models(apiKey: key, baseURL: url)
        }
    }
}

nonisolated enum Keychain {
    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "app.paperlog.ai", kSecAttrAccount: account]
    }

    static func read(_ account: String) -> String? {
        var q = query(account), out: CFTypeRef?
        q[kSecReturnData] = true
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    static func write(_ value: String, for account: String) {
        SecItemDelete(query(account) as CFDictionary)
        guard !value.isEmpty else { return }
        var q = query(account)
        q[kSecValueData] = Data(value.utf8)
        q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(q as CFDictionary, nil)
    }
}
