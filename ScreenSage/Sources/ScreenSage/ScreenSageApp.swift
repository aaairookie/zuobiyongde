import SwiftUI
import AppKit

// Prevent app from terminating when all windows close, and manage activation policy.
//
// A MenuBarExtra app runs as `.accessory` by default (no Dock icon, no main menu).
// In that policy, NSWindows created from the menu can never become *key*, so text
// fields never get first responder — that's why typing didn't work. We flip to
// `.regular` whenever a content window is open, and back to `.accessory` once they
// all close, so the Dock icon only appears while a real window is on screen.
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    /// Call before showing a content window: become a regular app so the window can become key.
    func enterRegularMode() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        // After this window closes, if no other titled content windows remain visible,
        // drop back to accessory mode. Deferred so the closing window is excluded.
        DispatchQueue.main.async {
            let hasContentWindow = NSApp.windows.contains { win in
                win.isVisible && win.styleMask.contains(.titled)
            }
            if !hasContentWindow {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }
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
        MenuBarExtra {
            VStack(alignment: .leading, spacing: 4) {
                // Live status line — visible without opening the chat window.
                Text(appState.statusText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)

                Divider()

                Button("🎯 选取区域") {
                    showRegionSelector()
                }

                Divider()

                if appState.isMonitoring {
                    Button("⏹ 停止监控") { toggleMonitoring() }
                } else {
                    Button("▶️ 开始监控") { toggleMonitoring() }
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
        } label: {
            // Icon reflects state: processing > monitoring > idle.
            Image(systemName: menuBarIcon)
        }
    }

    /// Menu-bar glyph driven by current app state, so content changes are visible
    /// at a glance even when no window is open.
    private var menuBarIcon: String {
        if appState.isStreaming { return "ellipsis.circle.fill" }
        if appState.isMonitoring { return "eye.fill" }
        return "brain"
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

                // Configure the best available embedding tier. Prefer a real
                // embedding API (works for Chinese); the macOS-native embedder is
                // English-only, so it is NOT used here — BM25 + query expansion
                // handles the no-key case far better for Chinese text.
                if let embKey = Keychain.read(key: "embedding_api_key"), !embKey.isEmpty,
                   let embBase = Keychain.read(key: "embedding_base_url"), !embBase.isEmpty {
                    let embModel = Keychain.read(key: "embedding_model") ?? "BAAI/bge-large-zh-v1.5"
                    embMgr.configureCompatible(key: embKey, model: embModel, baseURL: embBase)
                    let n = (try? await embMgr.embedPendingChunks()) ?? 0
                    appState.statusText = "知识库就绪 (向量检索, 已嵌入 \(n) 段)"
                } else if let openAIKey = Keychain.read(key: "openai_api_key"), !openAIKey.isEmpty {
                    embMgr.configureOpenAI(key: openAIKey)
                    let n = (try? await embMgr.embedPendingChunks()) ?? 0
                    appState.statusText = "知识库就绪 (OpenAI, 已嵌入 \(n) 段)"
                } else {
                    appState.statusText = "知识库就绪 (关键词检索 + 查询扩写)"
                }
            } catch {
                appState.statusText = "知识库初始化失败"
            }
        }

        // Wire: each capture → refresh preview; on change → OCR into the input box.
        monitor.onCapture = { [self] result in
            await handleCapture(result)
        }

        // Wire: submit (manual send button OR auto-submit) → RAG → LLM
        appState.onUserMessage = { [self] text in
            await submitInput(text: text)
        }

        // Wire: region/monitor controls used by both the menu and the chat toolbar.
        appState.onSelectRegion = { [self] in showRegionSelector() }
        appState.onToggleMonitoring = { [self] in toggleMonitoring() }
        appState.onStopStreaming = { [self] in stopStreaming() }

        // Open the chat window by default once the app finishes launching.
        DispatchQueue.main.async { [self] in
            showChatWindow()
        }
    }

    /// Start or stop region monitoring. Shared by the menu bar and chat toolbar.
    private func toggleMonitoring() {
        if appState.isMonitoring {
            monitor.stop()
            appState.isMonitoring = false
            appState.statusText = "已停止"
        } else {
            monitor.start()
            appState.isMonitoring = true
            appState.statusText = appState.selectedRegion == nil
                ? "📍 请先选取屏幕区域"
                : "👁 监控中..."
        }
    }

    // MARK: - Capture Handling

    /// Runs once per poll. Always refreshes the live preview; only recognizes text
    /// (and maybe auto-submits) when the frame's content actually changed.
    @MainActor
    private func handleCapture(_ result: CaptureResult) async {
        switch result {
        case .noRegion:
            appState.statusText = "📍 请先选取屏幕区域"
        case .permissionDenied:
            appState.statusText = "🔒 需要屏幕录制权限"
            let msg = ChatMessage(role: .assistant,
                content: "⚠️ 无法截取屏幕。请授予屏幕录制权限：\n\n" +
                         "**系统设置 → 隐私与安全性 → 屏幕录制 → 开启 ScreenSage**\n\n" +
                         "开启后请重新开始监控。")
            appState.messages.append(msg)
        case .captured(let path, let changed):
            // Live preview refreshes every frame.
            appState.latestCaptureImage = NSImage(contentsOfFile: path)
            guard changed else { return }

            // Content changed → OCR into the input box.
            appState.statusText = "🔍 识别中..."
            let ocrText: String
            do {
                ocrText = try await OCREngine.recognize(filePath: path)
            } catch {
                appState.statusText = "OCR 失败"
                return
            }
            guard !ocrText.isEmpty else {
                appState.statusText = "未识别到文字"
                return
            }

            appState.pendingInput = ocrText

            switch appState.submitMode {
            case .manual:
                appState.statusText = "✅ 已识别，待提交（手动）"
            case .auto:
                appState.statusText = "✅ 已识别，内容稳定后自动提交…"
                // Submit once content stops changing (debounce resets on each change).
                appState.scheduleAutoSubmit { [self] in
                    let text = appState.pendingInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, !appState.isStreaming else { return }
                    Task { await submitInput(text: text) }
                }
            }
        }
    }

    // MARK: - Submit (RAG → LLM)

    /// Unified submit path used by both the manual send button and auto-submit.
    /// Treats `text` as the question, runs RAG, and streams the answer.
    private func submitInput(text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        appState.cancelAutoSubmit()
        appState.messages.append(ChatMessage(role: .user, content: trimmed))
        appState.pendingInput = ""
        appState.persistMessages()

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

        appState.isStreaming = true

        // RAG search on the question.
        appState.statusText = "📚 检索中..."
        let ragResults = (try? await performRAGSearch(query: trimmed)) ?? []
        let hasContext = !ragResults.isEmpty

        // Strict KB mode: no match → say so and stop, never invent.
        if appState.answerMode == .strictKB && !hasContext {
            appState.messages.append(ChatMessage(role: .assistant,
                content: "知识库中没有相关内容。\n\n（当前为「仅知识库」模式，如需结合模型自身知识作答，请在配置面板切换为「知识库+补充」。）"))
            appState.statusText = "⚠️ 知识库无匹配"
            appState.isStreaming = false
            return
        }

        let ragContext: String
        if hasContext {
            ragContext = ragResults.enumerated().map { (i, r) in
                let source = r.metadata["filename"] ?? "未知来源"
                return "[参考 \(i+1)] (来源: \(source))\n\(r.content)"
            }.joined(separator: "\n\n")
            appState.statusText = "📚 命中 \(ragResults.count) 条参考"
        } else {
            ragContext = "（无参考资料）"
            appState.statusText = "💡 知识库无匹配，用模型知识补充"
        }

        let presetPrompt = appState.presets.first { $0.id == appState.selectedPresetID }?.prompt
            ?? PresetPrompt.defaults.first?.prompt ?? ""

        let rules: String
        switch appState.answerMode {
        case .strictKB:
            rules = """
            1. 只能依据下面【参考资料】作答，禁止使用资料之外的任何信息。
            2. 答案末尾用「依据：参考N」标注用到了哪几条。
            3. 如果参考资料不足以回答，直接回复「知识库中没有相关内容」，不要编造。
            """
        case .hybrid:
            rules = """
            1. 先判断用户输入是不是一道需要作答的题目。如果是问候、闲聊、感谢或与考试无关的话（如「你好」「你是谁」「谢谢」），就自然地正常回应，不要套用答题格式，也不要提及参考资料。
            2. 如果是题目，优先使用下面【参考资料】作答，用到资料时在答案末尾用「依据：参考N」标注。
            3. 如果【参考资料】为空、不足或与题目无关，用你自己的知识作答，并在开头注明「（以下为模型知识，非知识库内容）」。不要硬套参考资料里不相关的内容。
            4. 清楚区分哪些来自知识库、哪些来自模型自身知识。
            """
        }

        let systemPrompt = """
        你是一个考试答题助手，也能进行正常对话。

        规则：
        \(rules)

        【参考资料】
        \(ragContext)

        【用户输入】
        \(trimmed)
        """
        let userContent = presetPrompt.isEmpty ? trimmed : presetPrompt

        // Build the request. In multi-turn mode, include recent prior turns so
        // follow-up questions ("第二问呢") have context. RAG context stays tied to
        // the CURRENT question only (in the system prompt) to avoid stale retrieval.
        var messages: [[String: String]] = [["role": "system", "content": systemPrompt]]
        if appState.multiTurn {
            // Exclude the just-appended user turn and the empty assistant placeholder.
            let history = appState.messages.dropLast(1).suffix(8)
            for m in history where m.role == .user || m.role == .assistant {
                guard !m.content.isEmpty else { continue }
                messages.append(["role": m.role.rawValue, "content": m.content])
            }
        }
        messages.append(["role": "user", "content": userContent])

        appState.statusText = hasContext ? "🤖 基于知识库作答..." : "🤖 思考中..."
        let router = LLMRouter(config: config, apiKey: apiKey)
        // Attach retrieved sources to the assistant message for the UI to surface.
        let sources = ragResults.prefix(appState.topK).map { r in
            MessageSource(filename: r.metadata["filename"] ?? "未知来源",
                          snippet: String(r.content.prefix(200)),
                          score: r.score)
        }
        let assistantMessage = ChatMessage(role: .assistant, content: "", sources: Array(sources))
        appState.messages.append(assistantMessage)

        // Run streaming in a cancellable task so a "停止生成" button can interrupt it.
        let task = Task { @MainActor in
            do {
                try await router.stream(messages: messages) { token in
                    DispatchQueue.main.async {
                        if let idx = appState.messages.lastIndex(where: { $0.id == assistantMessage.id }) {
                            appState.messages[idx].content += token
                        }
                    }
                }
                appState.statusText = "✅ 完成"
            } catch is CancellationError {
                appState.statusText = "⏹ 已停止"
            } catch {
                appState.statusText = "❌ \(error.localizedDescription)"
            }
            appState.isStreaming = false
            appState.streamingTask = nil
            appState.persistMessages()
        }
        appState.streamingTask = task
        await task.value
    }

    /// Stop the in-flight streaming generation, if any.
    private func stopStreaming() {
        appState.streamingTask?.cancel()
        appState.streamingTask = nil
        appState.isStreaming = false
    }

    private func performRAGSearch(query: String) async throws -> [SearchResult] {
        guard let embMgr = appState.embeddingManager else { return [] }
        // Expand the query into synonyms/related terms so keyword retrieval can
        // bridge wording gaps (e.g. "收礼" → "收受礼品 馈赠 利益冲突"). Falls back
        // to the raw query if expansion is unavailable or fails.
        let expanded = await expandQuery(query)
        return try await embMgr.searchWithEmbedding(query: expanded, topK: appState.topK,
                                                    kbFilter: appState.activeKBFilter)
    }

    /// Use the configured LLM to widen a query with synonyms and domain terms.
    /// Returns the original query plus expansion terms on one line. On any
    /// failure (no model, no key, API error) returns the original query verbatim.
    private func expandQuery(_ query: String) async -> String {
        guard let modelID = appState.selectedModelID,
              let config = appState.models.first(where: { $0.id == modelID }) else {
            return query
        }
        let apiKey = getAPIKey(for: config)
        guard !apiKey.isEmpty else { return query }

        let messages: [[String: String]] = [
            ["role": "system", "content": """
            你是检索词扩写助手。给定一个问题,只输出用于知识库检索的关键词,要求:
            1. 保留原问题的核心词。
            2. 补充同义词、近义表述、相关专业术语。例如「劳动合同解除」→「劳动合同解除 离职 辞退 经济补偿」。注意:补充的词必须与原问题语义相关,绝不要引入与原问题无关的领域术语。
            3. 如果输入是问候、闲聊、感谢或非检索类语句(如「你好」「你是谁」「谢谢」「在吗」),原样返回输入本身,不要扩写、不要添加任何额外词语。
            4. 只输出关键词,用空格分隔,不要解释、不要标点、不要换行,控制在 20 个词以内。
            """],
            ["role": "user", "content": query]
        ]
        let router = LLMRouter(config: config, apiKey: apiKey)
        guard let expansion = try? await router.complete(messages: messages) else {
            return query
        }
        let terms = expansion
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !terms.isEmpty else { return query }
        // Keep the original query in front so exact matches still rank highly.
        return query + " " + terms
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

    // MARK: - Window Management

    private func showRegionSelector() {
        // Close existing overlays if open
        for window in NSApp.windows where window is RegionSelectorWindow {
            window.close()
        }
        // One overlay per screen so a region can be selected on any display.
        for screen in NSScreen.screens {
            let window = RegionSelectorWindow(appState: appState, screen: screen)
            window.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showAnyWindow(title: String, width: CGFloat, height: CGFloat,
                                styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable],
                                translucent: Bool = false,
                                rootView: some View) {
        // Become a regular app first so the window can become key (enables text input).
        appDelegate.enterRegularMode()

        if let existing = NSApp.windows.first(where: { $0.title == title }) {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = appDelegate
        window.center()

        if translucent {
            // Let the desktop / quiz screen show through the body, but keep text crisp:
            // a vibrancy layer sits behind the SwiftUI content, which draws text at
            // full opacity on top. The window floats above other apps so the user can
            // read questions underneath while it stays visible.
            window.isOpaque = false
            window.backgroundColor = .clear
            // Keep a normal (vibrant) titlebar — NOT transparent — so the close/minimize
            // bar stays visible instead of showing straight through to the desktop.
            window.titlebarAppearsTransparent = false
            window.level = .floating

            let effect = NSVisualEffectView()
            effect.material = .hudWindow
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.translatesAutoresizingMaskIntoConstraints = false

            let hosting = NSHostingView(rootView: AnyView(rootView))
            hosting.translatesAutoresizingMaskIntoConstraints = false
            effect.addSubview(hosting)
            NSLayoutConstraint.activate([
                hosting.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
                hosting.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                hosting.topAnchor.constraint(equalTo: effect.topAnchor),
                hosting.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            ])
            window.contentView = effect
        } else {
            window.contentView = NSHostingView(rootView: AnyView(rootView))
        }
        window.makeKeyAndOrderFront(nil)
    }

    private func showChatWindow() {
        showAnyWindow(title: "ScreenSage Chat", width: 500, height: 600,
                      translucent: true,
                      rootView: ChatView().environment(appState))
    }

    private func showKnowledgeBaseWindow() {
        showAnyWindow(title: "ScreenSage Knowledge Base", width: 400, height: 450,
                      styleMask: [.titled, .closable, .resizable],
                      rootView: KnowledgeBaseView().environment(appState))
    }

    private func showSettingsWindow() {
        showAnyWindow(title: "ScreenSage Settings", width: 480, height: 420,
                      styleMask: [.titled, .closable],
                      rootView: SettingsView().environment(appState))
    }
}
