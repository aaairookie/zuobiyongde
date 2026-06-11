import SwiftUI

struct ChatView: View {
    @Environment(AppState.self) private var appState
    @State private var inputText: String = ""

    var body: some View {
        VStack(spacing: 0) {
            // Top bar: model & preset selector + status
            HStack {
                Picker("模型", selection: Binding(
                    get: { appState.selectedModelID ?? "" },
                    set: { appState.selectedModelID = $0 }
                )) {
                    ForEach(appState.models) { model in
                        Text(model.name).tag(model.id)
                    }
                }
                .frame(width: 150)

                Picker("预设", selection: Binding(
                    get: { appState.selectedPresetID ?? "" },
                    set: { appState.selectedPresetID = $0 }
                )) {
                    ForEach(appState.presets) { preset in
                        Text(preset.name).tag(preset.id)
                    }
                }
                .frame(width: 120)

                Spacer()

                Text(appState.statusText)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)

            Divider()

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

            // Input area
            HStack(alignment: .bottom, spacing: 8) {
                TextField("输入问题...", text: $inputText, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .padding(8)
                    .background(Color.primary.opacity(0.06))
                    .cornerRadius(8)
                    .onSubmit { sendMessage() }

                Button(action: sendMessage) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(inputText.trimmingCharacters(in: .whitespaces).isEmpty)
                .keyboardShortcut(.return, modifiers: [])
            }
            .padding()
        }
        .frame(minWidth: 400, minHeight: 500)
    }

    private func sendMessage() {
        let text = inputText.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        let message = ChatMessage(role: .user, content: text)
        appState.messages.append(message)
        inputText = ""
        // Trigger pipeline via callback
        Task {
            await appState.onUserMessage?(text)
        }
    }
}

// MARK: - Message Bubble

struct MessageBubble: View {
    let message: ChatMessage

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
}
