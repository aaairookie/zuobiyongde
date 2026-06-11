import Foundation
import Security

// MARK: - Persistent UserDefaults

extension UserDefaults {
    /// Shared suite-backed store that persists for CLI executables without a bundle ID.
    static let screensage: UserDefaults = {
        guard let suite = UserDefaults(suiteName: "com.screensage.app") else {
            return .standard
        }
        return suite
    }()
}

// MARK: - Provider

enum Provider: String, Codable, CaseIterable {
    case claude
    case openai
    case custom
}

// MARK: - ModelConfig

struct ModelConfig: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var provider: Provider
    var modelName: String
    var baseURL: String?

    init(id: String = UUID().uuidString,
         name: String,
         provider: Provider,
         modelName: String,
         baseURL: String? = nil) {
        self.id = id
        self.name = name
        self.provider = provider
        self.modelName = modelName
        self.baseURL = baseURL
    }

    static let defaults: [ModelConfig] = [
        ModelConfig(id: "deepseek-v3", name: "DeepSeek V3", provider: .custom, modelName: "deepseek-chat", baseURL: "https://api.deepseek.com/v1"),
        ModelConfig(id: "deepseek-r1", name: "DeepSeek R1", provider: .custom, modelName: "deepseek-reasoner", baseURL: "https://api.deepseek.com/v1"),
        ModelConfig(id: "deepseek-v4-pro", name: "DeepSeek V4 Pro", provider: .custom, modelName: "deepseek-v4-pro", baseURL: "https://api.deepseek.com/v1"),
        ModelConfig(id: "claude-sonnet", name: "Claude Sonnet", provider: .claude, modelName: "claude-sonnet-4-6"),
        ModelConfig(id: "gpt-4o", name: "GPT-4o", provider: .openai, modelName: "gpt-4o"),
    ]
}

// MARK: - PresetPrompt

struct PresetPrompt: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var prompt: String

    init(id: String = UUID().uuidString, name: String, prompt: String) {
        self.id = id
        self.name = name
        self.prompt = prompt
    }

    static let defaults: [PresetPrompt] = [
        PresetPrompt(name: "解答模式", prompt: "请根据参考资料，详细解答这道题，给出答案和解题过程。"),
        PresetPrompt(name: "提示模式", prompt: "请根据参考资料，只给出解题的关键思路和知识点，不要直接给答案。"),
        PresetPrompt(name: "答案模式", prompt: "请根据参考资料，只给出最终答案，不需要解题过程。")
    ]
}

// MARK: - AppState (global observable)

@Observable
final class AppState {
    var selectedRegion: CGRect? = nil
    var isMonitoring: Bool = false
    var models: [ModelConfig] = []
    var selectedModelID: String?
    var presets: [PresetPrompt] = PresetPrompt.defaults
    var selectedPresetID: String?
    var knowledgeBases: [KnowledgeBaseInfo] = []
    var messages: [ChatMessage] = []
    var isStreaming: Bool = false
    var statusText: String = "就绪"
    var pollingInterval: TimeInterval = 2.0
    var topK: Int = 5

    // Shared engine instances (set by ScreenSageApp)
    var knowledgeStore: KnowledgeStore?
    var embeddingManager: EmbeddingManager?

    // Callback for ChatView manual messages → pipeline
    var onUserMessage: ((String) async -> Void)?

    init() {
        self.presets = PresetPrompt.defaults
        self.selectedPresetID = presets.first?.id
        loadPersistedPresets()
        loadPersistedModels()
        // If no models persisted, seed with defaults
        if models.isEmpty {
            models = ModelConfig.defaults
            persistModels()
        }
        if selectedModelID == nil {
            selectedModelID = models.first?.id
        }
    }

    // MARK: - Persistence

    private static let modelsKey = "screensage_models"
    private static let presetsKey = "screensage_presets"

    // --- Models ---

    private func loadPersistedModels() {
        guard let data = UserDefaults.screensage.data(forKey: Self.modelsKey),
              let saved = try? JSONDecoder().decode([ModelConfig].self, from: data)
        else { return }
        self.models = saved
        self.selectedModelID = models.first?.id
    }

    func persistModels() {
        guard let data = try? JSONEncoder().encode(models) else { return }
        UserDefaults.screensage.set(data, forKey: Self.modelsKey)
    }

    // --- Presets ---

    private func loadPersistedPresets() {
        guard let data = UserDefaults.screensage.data(forKey: Self.presetsKey),
              let saved = try? JSONDecoder().decode([PresetPrompt].self, from: data),
              !saved.isEmpty
        else { return }
        self.presets = saved
        self.selectedPresetID = presets.first?.id
    }

    func persistPresets() {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        UserDefaults.screensage.set(data, forKey: Self.presetsKey)
    }
}

struct KnowledgeBaseInfo: Identifiable, Codable, Equatable {
    let id: String
    var name: String
    var documentCount: Int
    var chunkCount: Int
}

struct ChatMessage: Identifiable, Equatable {
    let id: String
    let role: MessageRole
    var content: String
    let timestamp: Date

    init(id: String = UUID().uuidString,
         role: MessageRole,
         content: String,
         timestamp: Date = Date()) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
    }
}

enum MessageRole: String, Codable, Equatable {
    case user
    case assistant
    case system
}

// MARK: - Keychain

struct Keychain {
    static func save(key: String, value: String) -> Bool {
        guard let data = value.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked
        ]
        SecItemDelete(query as CFDictionary)
        return SecItemAdd(query as CFDictionary, nil) == errSecSuccess
    }

    static func read(key: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        return value
    }

    static func delete(key: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key
        ]
        return SecItemDelete(query as CFDictionary) == errSecSuccess
    }
}
