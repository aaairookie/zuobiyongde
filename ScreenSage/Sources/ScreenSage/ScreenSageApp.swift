import SwiftUI
import AppKit

// Prevent app from terminating when all windows close
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct ScreenSageApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var appState = AppState()
    private let monitor = RegionMonitor()

    init() {
        setupPipeline()
    }

    var body: some Scene {
        MenuBarExtra("ScreenSage", systemImage: "brain") {
            VStack(alignment: .leading, spacing: 4) {
                Button("🎯 选取区域") {
                    showRegionSelector()
                }

                Divider()

                if appState.isMonitoring {
                    Button("⏹ 停止监控") {
                        monitor.stop()
                        appState.isMonitoring = false
                        appState.statusText = "已停止"
                    }
                } else {
                    Button("▶️ 开始监控") {
                        monitor.start()
                        appState.isMonitoring = true
                        appState.statusText = "监控中..."
                    }
                }

                Divider()

                Button("💬 打开对话") {
                    showChatWindow()
                }
                .keyboardShortcut("o")

                Button("📚 知识库") {
                    showKnowledgeBaseWindow()
                }

                Button("⚙️ 设置") {
                    showSettingsWindow()
                }

                Divider()

                Button("退出") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
            }
            .padding(8)
        }
    }

    // MARK: - Pipeline Setup

    private func setupPipeline() {
        Task {
            do {
                guard let docsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
                    appState.statusText = "无法访问文档目录"
                    return
                }
                let dbPath = docsPath.appendingPathComponent("screensage_kb.sqlite").path
                let store = try KnowledgeStore(path: dbPath)
                let embMgr = EmbeddingManager(store: store)

                // Share store via AppState so KnowledgeBaseView uses same instance
                appState.knowledgeStore = store
                appState.embeddingManager = embMgr

                // Configure best available embedding tier
                if #available(macOS 15.0, *) {
                    try? embMgr.configureNative()
                    appState.statusText = "知识库就绪 (Native)"
                } else if let openAIKey = Keychain.read(key: "openai_api_key"), !openAIKey.isEmpty {
                    embMgr.configureOpenAI(key: openAIKey)
                    appState.statusText = "知识库就绪 (OpenAI)"
                } else {
                    appState.statusText = "知识库就绪 (BM25)"
                }
            } catch {
                appState.statusText = "知识库初始化失败"
            }
        }

        // Wire: content change → OCR → RAG → LLM
        monitor.onContentChanged = { [self] screenshotPath in
            await pipelineStep(screenshotPath: screenshotPath)
        }

        // Wire: ChatView manual message → pipeline
        appState.onUserMessage = { [self] text in
            await manualPipelineStep(userText: text)
        }
    }

    // MARK: - Pipeline Step

    private func pipelineStep(screenshotPath: String) async {
        // Handle permission sentinel
        if screenshotPath == "__PERMISSION_DENIED__" {
            appState.statusText = "🔒 需要屏幕录制权限"
            let msg = ChatMessage(role: .assistant,
                content: "⚠️ 无法截取屏幕。请授予屏幕录制权限：\n\n" +
                         "**系统设置 → 隐私与安全性 → 屏幕录制 → 开启 ScreenSage**\n\n" +
                         "开启后请重新开始监控。")
            appState.messages.append(msg)
            return
        }

        // Handle no-region sentinel
        if screenshotPath == "__NO_REGION__" {
            appState.statusText = "📍 请先选取屏幕区域"
            return
        }

        appState.statusText = "🔍 识别中..."
        appState.isStreaming = true

        // OCR
        let ocrText: String
        do {
            ocrText = try await OCREngine.recognize(filePath: screenshotPath)
        } catch {
            appState.statusText = "OCR 失败"
            appState.isStreaming = false
            return
        }

        guard !ocrText.isEmpty else {
            appState.statusText = "未识别到文字"
            appState.isStreaming = false
            return
        }

        // RAG search (parallel conceptually, but sequential here for simplicity)
        appState.statusText = "📚 检索中..."
        let ragResults: [SearchResult]
        do {
            ragResults = try await performRAGSearch(query: ocrText)
        } catch {
            ragResults = []
        }

        // Build context
        let ragContext: String
        if ragResults.isEmpty {
            ragContext = "（无参考资料）"
        } else {
            ragContext = ragResults.enumerated().map { (i, r) in
                let source = r.metadata["filename"] ?? "未知来源"
                return "[参考 \(i+1)] (来源: \(source))\n\(r.content)"
            }.joined(separator: "\n\n")
        }

        // Get preset prompt
        let presetPrompt = appState.presets.first { $0.id == appState.selectedPresetID }?.prompt
            ?? PresetPrompt.defaults.first?.prompt
            ?? ""

        // Build LLM messages
        let systemPrompt = """
        你是一个考试助手。根据参考资料和屏幕内容回答问题。

        【参考资料】
        \(ragContext)

        【屏幕内容】
        \(ocrText)
        """

        let messages: [[String: String]] = [
            ["role": "system", "content": systemPrompt],
            ["role": "user", "content": presetPrompt]
        ]

        // Send to LLM
        appState.statusText = "🤖 思考中..."

        guard let modelID = appState.selectedModelID,
              let config = appState.models.first(where: { $0.id == modelID }) else {
            appState.statusText = "请先配置模型"
            appState.isStreaming = false
            return
        }

        let apiKey = getAPIKey(for: config)
        guard !apiKey.isEmpty else {
            appState.statusText = "请先设置 API Key"
            appState.isStreaming = false
            return
        }

        let router = LLMRouter(config: config, apiKey: apiKey)
        let assistantMessage = ChatMessage(role: .assistant, content: "")
        appState.messages.append(assistantMessage)

        do {
            try await router.stream(messages: messages) { token in
                DispatchQueue.main.async {
                    if let idx = appState.messages.lastIndex(where: { $0.id == assistantMessage.id }) {
                        appState.messages[idx].content += token
                    }
                }
            }
            appState.statusText = "✅ 完成"
        } catch {
            appState.statusText = "❌ \(error.localizedDescription)"
        }

        appState.isStreaming = false
    }

    private func performRAGSearch(query: String) async throws -> [SearchResult] {
        guard let embMgr = appState.embeddingManager else { return [] }
        return try await embMgr.searchWithEmbedding(query: query, topK: appState.topK)
    }

    private func getAPIKey(for config: ModelConfig) -> String {
        switch config.provider {
        case .claude:
            return Keychain.read(key: "claude_api_key") ?? ""
        case .openai:
            return Keychain.read(key: "openai_api_key") ?? ""
        case .custom:
            return Keychain.read(key: "custom_api_key") ?? ""
        }
    }

    // MARK: - Manual Pipeline (ChatView follow-up)

    private func manualPipelineStep(userText: String) async {
        guard let modelID = appState.selectedModelID,
              let config = appState.models.first(where: { $0.id == modelID }) else {
            appState.statusText = "请先配置模型"
            return
        }

        let apiKey = getAPIKey(for: config)
        guard !apiKey.isEmpty else {
            appState.statusText = "请先设置 API Key"
            return
        }

        appState.statusText = "🤖 思考中..."
        appState.isStreaming = true

        let router = LLMRouter(config: config, apiKey: apiKey)
        let assistantMessage = ChatMessage(role: .assistant, content: "")
        appState.messages.append(assistantMessage)

        // Collect conversation history (system + all messages including the new user message)
        var llmMessages: [[String: String]] = []
        for msg in appState.messages {
            llmMessages.append(["role": msg.role.rawValue, "content": msg.content])
        }

        do {
            try await router.stream(messages: llmMessages) { token in
                DispatchQueue.main.async {
                    if let idx = appState.messages.lastIndex(where: { $0.id == assistantMessage.id }) {
                        appState.messages[idx].content += token
                    }
                }
            }
            appState.statusText = "✅ 完成"
        } catch {
            appState.statusText = "❌ \(error.localizedDescription)"
        }

        appState.isStreaming = false
    }

    // MARK: - Window Management

    private func showRegionSelector() {
        // Close existing overlay if open
        for window in NSApp.windows where window is RegionSelectorWindow {
            window.close()
        }
        let window = RegionSelectorWindow(appState: appState)
        window.makeKeyAndOrderFront(nil)
    }

    private func showChatWindow() {
        if let existing = NSApp.windows.first(where: { $0.title == "ScreenSage Chat" }) {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 600),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "ScreenSage Chat"
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(
            rootView: ChatView().environment(appState)
        )
        window.makeKeyAndOrderFront(nil)
    }

    private func showKnowledgeBaseWindow() {
        if let existing = NSApp.windows.first(where: { $0.title == "ScreenSage Knowledge Base" }) {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 400),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "ScreenSage Knowledge Base"
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(
            rootView: KnowledgeBaseView().environment(appState)
        )
        window.makeKeyAndOrderFront(nil)
    }

    private func showSettingsWindow() {
        if let existing = NSApp.windows.first(where: { $0.title == "ScreenSage Settings" }) {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "ScreenSage Settings"
        window.isReleasedWhenClosed = false
        window.center()
        window.contentView = NSHostingView(
            rootView: SettingsView().environment(appState)
        )
        window.makeKeyAndOrderFront(nil)
    }
}
