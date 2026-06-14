import Foundation
import Security
import AppKit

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

// MARK: - SubmitMode

/// How recognized content is sent to the LLM after it lands in the input box.
enum SubmitMode: String, Codable, CaseIterable {
    case manual   // fill the box, wait for the user to press send
    case auto     // auto-send once content stops changing
}

// MARK: - AnswerMode

/// How the assistant is allowed to source its answer.
enum AnswerMode: String, Codable, CaseIterable {
    case strictKB   // answer ONLY from the knowledge base; say "不知道" if no match
    case hybrid     // prefer the KB, fall back to the model's own knowledge

    var label: String {
        switch self {
        case .strictKB: return "仅知识库"
        case .hybrid:   return "知识库+补充"
        }
    }
}

// MARK: - AppState (global observable)

@MainActor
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

    // Live preview of the captured region (refreshed by the monitor each poll).
    var latestCaptureImage: NSImage?
    // Recognized text waiting in the chat input box (bound to ChatView's field).
    var pendingInput: String = ""
    // Manual vs. auto submission of recognized content.
    var submitMode: SubmitMode = .manual
    // In auto mode, how long content must stay unchanged before auto-submitting.
    var autoSubmitDelay: TimeInterval = 3.0
    // How the assistant sources its answer (KB-only vs. KB + model knowledge).
    var answerMode: AnswerMode = .hybrid
    // When true, prior turns are sent as context so follow-up questions work.
    var multiTurn: Bool = false
    // Which knowledge base to search (nil = all). Set from KnowledgeBaseView.
    var activeKBFilter: String? = nil

    // Handle to the in-flight streaming task so the user can stop generation.
    @ObservationIgnored var streamingTask: Task<Void, Never>?

    // Shared engine instances (set by ScreenSageApp)
    var knowledgeStore: KnowledgeStore?
    var embeddingManager: EmbeddingManager?

    // Callback for submitting the current input to the pipeline (set by ScreenSageApp).
    var onUserMessage: ((String) async -> Void)?
    // Callbacks for region/monitor controls surfaced in the chat toolbar.
    var onSelectRegion: (() -> Void)?
    var onToggleMonitoring: (() -> Void)?
    // Stop the in-flight LLM stream (set by ScreenSageApp).
    var onStopStreaming: (() -> Void)?

    // Debounce work item for auto-submit (not part of observable state).
    @ObservationIgnored private var autoSubmitWorkItem: DispatchWorkItem?

    /// Schedule an auto-submit after `autoSubmitDelay`, cancelling any pending one.
    /// Calling this on each content change implements "submit once content stabilizes".
    func scheduleAutoSubmit(_ action: @escaping () -> Void) {
        autoSubmitWorkItem?.cancel()
        let work = DispatchWorkItem(block: action)
        autoSubmitWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + autoSubmitDelay, execute: work)
    }

    func cancelAutoSubmit() {
        autoSubmitWorkItem?.cancel()
        autoSubmitWorkItem = nil
    }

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
        // Restore submit mode
        if let raw = UserDefaults.screensage.string(forKey: Self.submitModeKey),
           let mode = SubmitMode(rawValue: raw) {
            submitMode = mode
        }
        let savedDelay = UserDefaults.screensage.double(forKey: Self.autoSubmitDelayKey)
        if savedDelay >= 1.0 { autoSubmitDelay = savedDelay }
        // Restore answer mode
        if let raw = UserDefaults.screensage.string(forKey: Self.answerModeKey),
           let mode = AnswerMode(rawValue: raw) {
            answerMode = mode
        }
        multiTurn = UserDefaults.screensage.bool(forKey: Self.multiTurnKey)
        // Restore polling interval & topK
        let savedInterval = UserDefaults.screensage.double(forKey: "pollingInterval")
        if savedInterval >= 1.0 { pollingInterval = savedInterval }
        let savedTopK = UserDefaults.screensage.integer(forKey: Self.topKKey)
        if savedTopK >= 1 { topK = savedTopK }
        loadPersistedMessages()
    }

    // MARK: - Persistence

    private static let modelsKey = "screensage_models"
    private static let presetsKey = "screensage_presets"
    private static let submitModeKey = "screensage_submit_mode"
    private static let autoSubmitDelayKey = "screensage_autosubmit_delay"
    private static let answerModeKey = "screensage_answer_mode"
    private static let topKKey = "screensage_topk"
    private static let multiTurnKey = "screensage_multiturn"
    private static let messagesKey = "screensage_messages"

    func persistSubmitMode() {
        UserDefaults.screensage.set(submitMode.rawValue, forKey: Self.submitModeKey)
    }

    func persistMultiTurn() {
        UserDefaults.screensage.set(multiTurn, forKey: Self.multiTurnKey)
    }

    // --- Chat history ---

    private func loadPersistedMessages() {
        guard let data = UserDefaults.screensage.data(forKey: Self.messagesKey),
              let saved = try? JSONDecoder().decode([ChatMessage].self, from: data)
        else { return }
        // Cap restored history so a huge log doesn't bloat memory on launch.
        self.messages = Array(saved.suffix(200))
    }

    func persistMessages() {
        guard let data = try? JSONEncoder().encode(Array(messages.suffix(200))) else { return }
        UserDefaults.screensage.set(data, forKey: Self.messagesKey)
    }

    func clearMessages() {
        messages.removeAll()
        UserDefaults.screensage.removeObject(forKey: Self.messagesKey)
    }

    func persistAnswerMode() {
        UserDefaults.screensage.set(answerMode.rawValue, forKey: Self.answerModeKey)
    }

    func persistTopK() {
        UserDefaults.screensage.set(topK, forKey: Self.topKKey)
    }

    func persistPollingInterval() {
        UserDefaults.screensage.set(pollingInterval, forKey: "pollingInterval")
    }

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

struct ChatMessage: Identifiable, Equatable, Codable {
    let id: String
    let role: MessageRole
    var content: String
    let timestamp: Date
    /// KB chunks that fed this answer, surfaced in the UI as collapsible sources.
    var sources: [MessageSource] = []

    init(id: String = UUID().uuidString,
         role: MessageRole,
         content: String,
         timestamp: Date = Date(),
         sources: [MessageSource] = []) {
        self.id = id
        self.role = role
        self.content = content
        self.timestamp = timestamp
        self.sources = sources
    }
}

/// A single retrieved reference shown under an assistant message.
struct MessageSource: Equatable, Codable, Identifiable {
    var id: String { filename + "#" + String(snippet.prefix(16)) }
    let filename: String
    let snippet: String
    let score: Double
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
