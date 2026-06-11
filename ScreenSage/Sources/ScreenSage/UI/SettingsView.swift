import SwiftUI

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @State private var claudeKey: String = ""
    @State private var openAIKey: String = ""
    @State private var customURL: String = ""
    @State private var customKey: String = ""
    @State private var customModel: String = ""
    @State private var editingPreset: PresetPrompt?
    @State private var statusMessage: String?
    @State private var editPresetName: String = ""
    @State private var editPresetPrompt: String = ""

    var body: some View {
        TabView {
            // API Keys tab
            Form {
                Section("Claude API") {
                    SecureField("API Key", text: $claudeKey)
                        .onChange(of: claudeKey) { _, v in
                            if Keychain.save(key: "claude_api_key", value: v) {
                                flashStatus("Claude Key 已保存")
                            }
                        }
                }
                Section("OpenAI API") {
                    SecureField("API Key", text: $openAIKey)
                        .onChange(of: openAIKey) { _, v in
                            if Keychain.save(key: "openai_api_key", value: v) {
                                flashStatus("OpenAI Key 已保存")
                            }
                        }
                }
                Section("自定义 API (OpenAI 兼容)") {
                    TextField("Base URL (如 http://localhost:11434/v1)", text: $customURL)
                        .onChange(of: customURL) { _, v in
                            _ = Keychain.save(key: "custom_base_url", value: v)
                        }
                    SecureField("API Key", text: $customKey)
                        .onChange(of: customKey) { _, v in
                            if Keychain.save(key: "custom_api_key", value: v) {
                                flashStatus("自定义 Key 已保存")
                            }
                        }
                }
            }
            .tabItem { Label("API", systemImage: "key") }
            .padding()

            // Models tab
            VStack {
                List {
                    ForEach(appState.models) { model in
                        HStack {
                            Image(systemName: providerIcon(model.provider))
                            Text(model.name)
                            Spacer()
                            Text(model.modelName).font(.caption).foregroundColor(.secondary)
                        }
                    }
                }
                HStack {
                    Button("添加模型") {
                        addDefaultModels()
                        appState.persistModels()
                        flashStatus("模型已添加并保存")
                    }
                    Spacer()
                }
                .padding()
            }
            .tabItem { Label("模型", systemImage: "cpu") }

            // Presets tab
            VStack {
                List {
                    ForEach(appState.presets) { preset in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(preset.name).font(.headline)
                            Text(preset.prompt).font(.caption).foregroundColor(.secondary).lineLimit(2)
                        }
                        .onTapGesture {
                            editingPreset = preset
                            editPresetName = preset.name
                            editPresetPrompt = preset.prompt
                        }
                    }
                }
            }
            .tabItem { Label("预设", systemImage: "text.bubble") }
            .sheet(item: $editingPreset) { preset in
                VStack(spacing: 16) {
                    TextField("名称", text: $editPresetName)
                    TextEditor(text: $editPresetPrompt).frame(height: 100).border(.secondary.opacity(0.3))
                    HStack {
                        Button("取消") { editingPreset = nil }
                        Spacer()
                        Button("保存") {
                            if let idx = appState.presets.firstIndex(where: { $0.id == preset.id }) {
                                appState.presets[idx].name = editPresetName
                                appState.presets[idx].prompt = editPresetPrompt
                                appState.persistPresets()
                            }
                            editingPreset = nil
                        }
                        .keyboardShortcut(.return)
                    }
                }
                .padding()
                .frame(width: 400)
            }

            // General tab
            Form {
                Section("监控") {
                    Stepper("检测间隔: \(Int(appState.pollingInterval)) 秒",
                            value: Binding(
                                get: { appState.pollingInterval },
                                set: {
                                    appState.pollingInterval = $0
                                    UserDefaults.screensage.set($0, forKey: "pollingInterval")
                                }
                            ), in: 1...10)
                }
                Section("RAG") {
                    Stepper("检索数量: \(appState.topK)",
                            value: Binding(
                                get: { appState.topK },
                                set: { appState.topK = $0 }
                            ), in: 1...20)
                }
            }
            .tabItem { Label("通用", systemImage: "gear") }
            .padding()
        }
        .frame(width: 450, height: 400)
        .overlay(alignment: .bottom) {
            if let msg = statusMessage {
                Text(msg)
                    .font(.caption)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial)
                    .clipShape(Capsule())
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(.easeInOut, value: statusMessage)
            }
        }
        .onAppear {
            claudeKey = Keychain.read(key: "claude_api_key") ?? ""
            openAIKey = Keychain.read(key: "openai_api_key") ?? ""
            customURL = Keychain.read(key: "custom_base_url") ?? ""
            customKey = Keychain.read(key: "custom_api_key") ?? ""
            // Auto-add default models if none exist
            if appState.models.isEmpty {
                addDefaultModels()
                flashStatus("已自动添加默认模型")
            }
        }
    }

    private func flashStatus(_ msg: String) {
        statusMessage = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            if statusMessage == msg { statusMessage = nil }
        }
    }

    private func providerIcon(_ provider: Provider) -> String {
        switch provider {
        case .claude: return "brain"
        case .openai: return "circle.grid.3x3"
        case .custom: return "server.rack"
        }
    }

    private func addDefaultModels() {
        if !appState.models.contains(where: { $0.name == "Claude Sonnet" }) {
            appState.models.append(ModelConfig(name: "Claude Sonnet", provider: .claude, modelName: "claude-sonnet-4-6"))
        }
        if !appState.models.contains(where: { $0.name == "GPT-4o" }) {
            appState.models.append(ModelConfig(name: "GPT-4o", provider: .openai, modelName: "gpt-4o"))
        }
    }
}
