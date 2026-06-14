import SwiftUI
import AppKit

// MARK: - AppKit NSTextView wrapper (bypasses NSHostingView keyboard focus bug)

struct AppKitTextView: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var onSubmit: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        let textView = scrollView.documentView as! NSTextView
        textView.delegate = context.coordinator
        textView.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        textView.isRichText = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.textContainer?.widthTracksTextView = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        // Make it compact (2-5 lines tall)
        scrollView.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        scrollView.heightAnchor.constraint(lessThanOrEqualToConstant: 140).isActive = true
        context.coordinator.scrollView = scrollView
        context.coordinator.placeholder = placeholder
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.placeholder = placeholder
        let textView = nsView.documentView as! NSTextView
        if textView.string != text {
            textView.string = text
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        let parent: AppKitTextView
        weak var scrollView: NSScrollView?
        var placeholder: String = ""

        init(_ parent: AppKitTextView) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            // Enter sends; Shift+Enter inserts a newline.
            // Shift+Return can arrive as either insertLineBreak: or insertNewline:
            // depending on the field-editor config, so we check the live modifier
            // flags rather than trusting the selector alone.
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let shiftHeld = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
                if shiftHeld {
                    textView.insertNewlineIgnoringFieldEditor(nil)
                    return true  // consume — we inserted the newline ourselves
                }
                parent.onSubmit()
                return true  // consume — don't insert a newline
            }
            if commandSelector == #selector(NSResponder.insertLineBreak(_:)) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            return false
        }
    }
}

// MARK: - ChatView

struct ChatView: View {
    @Environment(AppState.self) private var appState
    @State private var showConfig = false
    @FocusState private var textFieldFocused: Bool

    var body: some View {
        ZStack(alignment: .trailing) {
            chatColumn

            if showConfig {
                Color.black.opacity(0.2)
                    .ignoresSafeArea()
                    .onTapGesture { withAnimation { showConfig = false } }
                ConfigPanel(isPresented: $showConfig)
                    .frame(width: 320)
                    .transition(.move(edge: .trailing))
            }
        }
        .frame(minWidth: 400, minHeight: 500)
    }

    private var chatColumn: some View {
        VStack(spacing: 0) {
            // Top bar: answer-mode chip + status + config button
            HStack(spacing: 10) {
                Label(appState.answerMode.label,
                      systemImage: appState.answerMode == .strictKB ? "lock.doc" : "doc.text.magnifyingglass")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()

                Text(appState.statusText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                Button {
                    withAnimation { showConfig.toggle() }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.body)
                }
                .buttonStyle(.borderless)
                .help("配置")
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)

            Divider()

            // Region / monitoring controls
            HStack(spacing: 10) {
                Button {
                    appState.onSelectRegion?()
                } label: {
                    Label("选取区域", systemImage: "viewfinder")
                }

                Button {
                    appState.onToggleMonitoring?()
                } label: {
                    if appState.isMonitoring {
                        Label("停止监控", systemImage: "stop.circle.fill")
                            .foregroundColor(.red)
                    } else {
                        Label("开始监控", systemImage: "play.circle.fill")
                    }
                }

                Spacer()

                if appState.isMonitoring {
                    HStack(spacing: 4) {
                        Circle().fill(.red).frame(width: 6, height: 6)
                        Text("监控中").font(.caption2).foregroundColor(.red)
                    }
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 6)

            Divider()

            // Live preview of the selected region (refreshes while monitoring)
            if let preview = appState.latestCaptureImage {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Image(systemName: "viewfinder")
                            .font(.caption2)
                        Text("选区实时画面")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        Spacer()
                        if appState.isMonitoring {
                            Circle().fill(.red).frame(width: 6, height: 6)
                            Text("LIVE").font(.caption2).foregroundColor(.red)
                        }
                    }
                    .padding(.horizontal)
                    Image(nsImage: preview)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 120)
                        .frame(maxWidth: .infinity)
                        .background(Color.black.opacity(0.04))
                        .cornerRadius(6)
                        .padding(.horizontal)
                }
                .padding(.vertical, 4)
                Divider()
            }

            // Messages list
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(appState.messages) { message in
                            MessageBubble(message: message)
                        }

                        if appState.isStreaming {
                            HStack {
                                ProgressView()
                                    .scaleEffect(0.6)
                                Text("思考中...")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Button {
                                    appState.onStopStreaming?()
                                } label: {
                                    Label("停止", systemImage: "stop.fill")
                                        .font(.caption)
                                }
                                .buttonStyle(.borderless)
                                .foregroundColor(.red)
                            }
                            .padding(.horizontal)
                        }
                    }
                    .padding()
                }
                .onChange(of: appState.messages.count) { _, _ in
                    if let last = appState.messages.last {
                        withAnimation {
                            proxy.scrollTo(last.id, anchor: .bottom)
                        }
                    }
                }
            }

            Divider()

            // Input area using native AppKit text view
            HStack(alignment: .bottom, spacing: 8) {
                AppKitTextView(text: Binding(
                                  get: { appState.pendingInput },
                                  set: { appState.pendingInput = $0 }
                               ),
                               placeholder: "识别内容会自动填入这里... (↵ 发送，⇧↵ 换行)",
                               onSubmit: sendMessage)
                    .frame(minHeight: 28, maxHeight: 140)
                    .padding(6)
                    .background(Color.primary.opacity(0.06))
                    .cornerRadius(8)

                Button(action: sendMessage) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(appState.pendingInput.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding()
        }
    }

    private func sendMessage() {
        let text = appState.pendingInput.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        // submitInput handles appending the user message + clearing pendingInput.
        Task {
            await appState.onUserMessage?(text)
        }
    }
}

// MARK: - Config Panel (in-chat slide-out)

struct ConfigPanel: View {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool

    // API keys are stored in Keychain, edited via local state.
    @State private var claudeKey = ""
    @State private var openAIKey = ""
    @State private var customURL = ""
    @State private var customKey = ""
    // Optional vector-search embedding endpoint (OpenAI-compatible, e.g. SiliconFlow).
    @State private var embKey = ""
    @State private var embBaseURL = ""
    @State private var embModel = ""
    // Knowledge bases available to scope retrieval to (loaded from the store on appear).
    @State private var kbRows: [KnowledgeStore.KBRow] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("配置").font(.headline)
                Spacer()
                Button { withAnimation { isPresented = false } } label: {
                    Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
                }
                .buttonStyle(.borderless)
            }
            .padding()

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    answerModeSection
                    multiTurnSection
                    kbFilterSection
                    submitModeSection
                    modelSection
                    presetSection
                    ragSection
                    apiKeySection
                    embeddingSection
                    historySection
                    privacySection
                }
                .padding()
            }
        }
        .background(.regularMaterial)
        .onAppear {
            claudeKey = Keychain.read(key: "claude_api_key") ?? ""
            openAIKey = Keychain.read(key: "openai_api_key") ?? ""
            customURL = Keychain.read(key: "custom_base_url") ?? ""
            customKey = Keychain.read(key: "custom_api_key") ?? ""
            embKey = Keychain.read(key: "embedding_api_key") ?? ""
            embBaseURL = Keychain.read(key: "embedding_base_url") ?? ""
            embModel = Keychain.read(key: "embedding_model") ?? ""
            kbRows = (try? appState.knowledgeStore?.listKnowledgeBases()) ?? []
        }
    }

    private var answerModeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("答题模式")
            Picker("", selection: Binding(
                get: { appState.answerMode },
                set: { appState.answerMode = $0; appState.persistAnswerMode() }
            )) {
                ForEach(AnswerMode.allCases, id: \.self) { m in
                    Text(m.label).tag(m)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(appState.answerMode == .strictKB
                 ? "只用知识库作答，搜不到就回「知识库中没有相关内容」，绝不编造。"
                 : "优先知识库，搜不到时用模型自身知识补充并标注来源。")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    private var multiTurnSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("对话模式")
            Toggle(isOn: Binding(
                get: { appState.multiTurn },
                set: { appState.multiTurn = $0; appState.persistMultiTurn() }
            )) {
                Text(appState.multiTurn ? "连续对话（带上下文）" : "单题模式（每题独立）")
                    .font(.caption)
            }
            Text(appState.multiTurn
                 ? "会带上最近几轮对话，可追问「第二问呢」。检索仍只针对当前问题。"
                 : "每次提问相互独立，互不影响。适合一题一答。")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
    }

    // Scope retrieval to a single imported document, or search across all of them.
    // Only shown when there is more than one knowledge base to choose between.
    @ViewBuilder
    private var kbFilterSection: some View {
        if kbRows.count > 1 {
            VStack(alignment: .leading, spacing: 6) {
                sectionTitle("知识库范围")
                Picker("", selection: Binding(
                    get: { appState.activeKBFilter ?? "" },
                    set: { appState.activeKBFilter = $0.isEmpty ? nil : $0 }
                )) {
                    Text("全部知识库").tag("")
                    ForEach(kbRows, id: \.id) { row in
                        Text(row.name).tag(row.id)
                    }
                }
                .labelsHidden()
                Text("选「全部」检索所有文档；选某个文档则只在它里面找答案。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var submitModeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("提交方式")
            Picker("", selection: Binding(
                get: { appState.submitMode },
                set: { appState.submitMode = $0; appState.persistSubmitMode() }
            )) {
                Text("手动提交").tag(SubmitMode.manual)
                Text("自动提交").tag(SubmitMode.auto)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if appState.submitMode == .auto {
                Stepper("内容稳定 \(Int(appState.autoSubmitDelay))s 后自动发送",
                        value: Binding(
                            get: { appState.autoSubmitDelay },
                            set: { appState.autoSubmitDelay = $0
                                   UserDefaults.screensage.set($0, forKey: "screensage_autosubmit_delay") }
                        ), in: 1...15)
                    .font(.caption)
            }
        }
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("模型")
            Picker("", selection: Binding(
                get: { appState.selectedModelID ?? "" },
                set: { appState.selectedModelID = $0 }
            )) {
                ForEach(appState.models) { model in
                    Text(model.name).tag(model.id)
                }
            }
            .labelsHidden()
        }
    }

    private var presetSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("预设 Prompt")
            Picker("", selection: Binding(
                get: { appState.selectedPresetID ?? "" },
                set: { appState.selectedPresetID = $0 }
            )) {
                ForEach(appState.presets) { preset in
                    Text(preset.name).tag(preset.id)
                }
            }
            .labelsHidden()
        }
    }

    private var ragSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("检索 / 监控")
            Stepper("检索数量: \(appState.topK)",
                    value: Binding(
                        get: { appState.topK },
                        set: { appState.topK = $0; appState.persistTopK() }
                    ), in: 1...20)
                .font(.caption)
            Stepper("检测间隔: \(Int(appState.pollingInterval)) 秒",
                    value: Binding(
                        get: { appState.pollingInterval },
                        set: { appState.pollingInterval = $0; appState.persistPollingInterval() }
                    ), in: 1...10)
                .font(.caption)
        }
    }

    // Only show the API Key field that the CURRENTLY SELECTED model actually uses.
    // This removes the four-slot lineup where users mis-filed a DeepSeek key into
    // the OpenAI slot (the root cause of "knowledge base can't be found").
    private var apiKeySection: some View {
        let provider = appState.models.first { $0.id == appState.selectedModelID }?.provider ?? .custom
        return VStack(alignment: .leading, spacing: 6) {
            sectionTitle("API Key")
            switch provider {
            case .claude:
                SecureField("Claude Key", text: $claudeKey)
                    .onChange(of: claudeKey) { _, v in _ = Keychain.save(key: "claude_api_key", value: v) }
            case .openai:
                SecureField("OpenAI Key", text: $openAIKey)
                    .onChange(of: openAIKey) { _, v in _ = Keychain.save(key: "openai_api_key", value: v) }
            case .custom:
                SecureField("API Key (DeepSeek / 自定义)", text: $customKey)
                    .onChange(of: customKey) { _, v in _ = Keychain.save(key: "custom_api_key", value: v) }
                TextField("Base URL", text: $customURL)
                    .onChange(of: customURL) { _, v in _ = Keychain.save(key: "custom_base_url", value: v) }
            }
            Text("仅显示当前模型「\(appState.models.first { $0.id == appState.selectedModelID }?.name ?? "?")」所需的 Key。")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .textFieldStyle(.roundedBorder)
        .font(.caption)
    }

    // Optional: a Chinese-capable embedding endpoint enables semantic (vector) search.
    // Leave blank to use BM25 keyword search + query expansion (no extra key needed).
    private var embeddingSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("向量检索（可选）")
            SecureField("Embedding API Key", text: $embKey)
                .onChange(of: embKey) { _, v in _ = Keychain.save(key: "embedding_api_key", value: v) }
            TextField("Base URL (如 https://api.siliconflow.cn/v1)", text: $embBaseURL)
                .onChange(of: embBaseURL) { _, v in _ = Keychain.save(key: "embedding_base_url", value: v) }
            TextField("模型 (如 BAAI/bge-large-zh-v1.5)", text: $embModel)
                .onChange(of: embModel) { _, v in _ = Keychain.save(key: "embedding_model", value: v) }
            Text("填了就启用「语义检索」(懂同义词)，与关键词检索融合。留空则只用关键词+查询扩写。改动后需重启应用生效。")
                .font(.caption2)
                .foregroundColor(.secondary)
        }
        .textFieldStyle(.roundedBorder)
        .font(.caption)
    }

    private var historySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("对话历史")
            Button(role: .destructive) {
                appState.clearMessages()
            } label: {
                Label("清空对话历史", systemImage: "trash")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundColor(.red)
        }
    }

    // Be upfront that captured/recognized text leaves the device. The user is
    // pointing this at exam screens, so where that text goes matters.
    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionTitle("隐私说明")
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "lock.shield")
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text("截图识别出的文字会发送到你配置的大模型服务（如 DeepSeek）以生成回答。识别和检索在本机完成，但提问内容会离开设备。请勿用于含敏感信息的场景。")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func sectionTitle(_ t: String) -> some View {
        Text(t).font(.subheadline).fontWeight(.semibold)
    }
}


// MARK: - Message Bubble

struct MessageBubble: View {
    let message: ChatMessage
    @State private var showSources = false

    var body: some View {
        HStack(alignment: .top) {
            if message.role == .assistant {
                Image(systemName: "brain.head.profile")
                    .font(.caption)
                    .foregroundColor(.purple)
                    .frame(width: 24)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(message.role == .user ? "你" : "ScreenSage")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Text(message.content)
                    .font(.body)
                    .padding(10)
                    .background(message.role == .user
                                ? Color.blue.opacity(0.15)
                                : Color.primary.opacity(0.06))
                    .cornerRadius(8)
                    .textSelection(.enabled)

                // Collapsible "sources" panel for assistant answers backed by the KB.
                if message.role == .assistant, !message.sources.isEmpty {
                    sourcesPanel
                }
            }

            if message.role == .user {
                Image(systemName: "person.circle")
                    .font(.caption)
                    .foregroundColor(.blue)
                    .frame(width: 24)
            }
        }
        .padding(.horizontal)
    }

    private var sourcesPanel: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation { showSources.toggle() }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: showSources ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                    Image(systemName: "books.vertical")
                        .font(.caption2)
                    Text("\(message.sources.count) 条知识库来源")
                        .font(.caption2)
                }
                .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)

            if showSources {
                ForEach(Array(message.sources.enumerated()), id: \.offset) { (i, src) in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text("[参考 \(i+1)] \(src.filename)")
                                .font(.caption2).fontWeight(.semibold)
                                .foregroundColor(.secondary)
                            Spacer()
                            Text(String(format: "%.2f", src.score))
                                .font(.caption2)
                                .foregroundColor(.secondary.opacity(0.7))
                        }
                        Text(src.snippet)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(4)
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04))
                    .cornerRadius(6)
                }
            }
        }
    }
}
