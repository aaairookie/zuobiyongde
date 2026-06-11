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
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                // Cmd+Return to submit (modifier flags checked in keyDown)
                return false // let default handling proceed
            }
            return false
        }
    }
}

// MARK: - ChatView

struct ChatView: View {
    @Environment(AppState.self) private var appState
    @State private var inputText: String = ""
    @FocusState private var textFieldFocused: Bool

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

            // Input area using native AppKit text view
            HStack(alignment: .bottom, spacing: 8) {
                AppKitTextView(text: $inputText,
                               placeholder: "输入问题... (⌘↵ 发送)",
                               onSubmit: sendMessage)
                    .frame(minHeight: 28, maxHeight: 140)
                    .padding(6)
                    .background(Color.primary.opacity(0.06))
                    .cornerRadius(8)

                Button(action: sendMessage) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(inputText.trimmingCharacters(in: .whitespaces).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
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
