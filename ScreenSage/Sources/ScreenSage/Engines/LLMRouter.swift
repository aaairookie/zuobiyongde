import Foundation

// MARK: - LLMError

enum LLMError: LocalizedError {
    case circuitBreakerOpen
    case maxRetriesExceeded
    case invalidResponse
    case httpError(Int)

    var errorDescription: String? {
        switch self {
        case .circuitBreakerOpen: return "熔断器已打开，暂时拒绝请求"
        case .maxRetriesExceeded: return "已达到最大重试次数"
        case .invalidResponse: return "无效的 API 响应"
        case .httpError(let code): return "HTTP 错误: \(code)"
        }
    }
}

// MARK: - RetryStrategy

struct RetryStrategy {
    let maxRetries: Int
    var baseDelay: TimeInterval = 1.0

    func delayForAttempt(_ attempt: Int) -> TimeInterval {
        baseDelay * pow(2.0, Double(attempt - 1))
    }

    func shouldRetry(attempt: Int) -> Bool {
        attempt <= maxRetries
    }
}

// MARK: - CircuitBreaker

final class CircuitBreaker {
    let threshold: Int
    let cooldown: TimeInterval

    var isOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isOpen
    }

    private var _isOpen: Bool = false
    private var failureCount: Int = 0
    private var lastFailureTime: Date?
    private let lock = NSLock()

    init(threshold: Int = 5, cooldown: TimeInterval = 30) {
        self.threshold = threshold
        self.cooldown = cooldown
    }

    func recordFailure() {
        lock.lock()
        defer { lock.unlock() }
        failureCount += 1
        lastFailureTime = Date()
        if failureCount >= threshold {
            _isOpen = true
        }
    }

    func recordSuccess() {
        lock.lock()
        defer { lock.unlock() }
        failureCount = 0
        _isOpen = false
    }

    func allowRequest() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if !_isOpen { return true }
        if let lastFailure = lastFailureTime,
           Date().timeIntervalSince(lastFailure) >= cooldown {
            _isOpen = false
            failureCount = 0
            return true
        }
        return false
    }
}

// MARK: - SSEParser (OpenAI format)

struct SSEParser {
    func parse(data: Data) -> [String] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var tokens: [String] = []
        let events = text.components(separatedBy: "\n\n")
        for event in events {
            let lines = event.components(separatedBy: "\n")
            for line in lines {
                guard line.hasPrefix("data: ") else { continue }
                let jsonStr = String(line.dropFirst(6))
                guard jsonStr != "[DONE]" else { continue }
                guard let jsonData = jsonStr.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                      let choices = json["choices"] as? [[String: Any]],
                      let delta = choices.first?["delta"] as? [String: Any],
                      let content = delta["content"] as? String else { continue }
                tokens.append(content)
            }
        }
        return tokens
    }
}

// MARK: - AnthropicSSEParser

struct AnthropicSSEParser {
    func parse(data: Data) -> [String] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        var tokens: [String] = []
        let events = text.components(separatedBy: "\n\n")
        for event in events {
            let lines = event.components(separatedBy: "\n")
            var isContentBlockDelta = false
            for line in lines {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed == "event: content_block_delta" {
                    isContentBlockDelta = true
                }
                guard line.hasPrefix("data: ") else { continue }
                guard isContentBlockDelta else { continue }
                let jsonStr = String(line.dropFirst(6))
                guard let jsonData = jsonStr.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
                      let delta = json["delta"] as? [String: Any],
                      let text = delta["text"] as? String else { continue }
                tokens.append(text)
            }
        }
        return tokens
    }
}

// MARK: - LLMRouter

final class LLMRouter {
    let config: ModelConfig
    let apiKey: String
    private let retryStrategy: RetryStrategy
    private let circuitBreaker: CircuitBreaker
    /// Dedicated session with explicit timeouts so a hung stream can't pin the UI
    /// in "思考中…" forever. resource timeout caps the whole streamed response.
    private static let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30      // no bytes for 30s → fail
        cfg.timeoutIntervalForResource = 180    // whole response must finish in 3min
        return URLSession(configuration: cfg)
    }()

    var baseURL: String {
        switch config.provider {
        case .claude: return "https://api.anthropic.com/v1"
        case .openai: return "https://api.openai.com/v1"
        case .custom: return config.baseURL ?? "http://localhost:11434/v1"
        }
    }

    init(config: ModelConfig, apiKey: String, retryStrategy: RetryStrategy? = nil, circuitBreaker: CircuitBreaker? = nil) {
        self.config = config
        self.apiKey = apiKey
        self.retryStrategy = retryStrategy ?? RetryStrategy(maxRetries: 3)
        self.circuitBreaker = circuitBreaker ?? CircuitBreaker()
    }

    // MARK: Public

    func buildRequest(messages: [[String: String]]) -> URLRequest {
        switch config.provider {
        case .claude:
            return buildAnthropicRequest(messages: messages)
        case .openai, .custom:
            return buildOpenAICompatibleRequest(messages: messages)
        }
    }

    func stream(messages: [[String: String]], onToken: @escaping (String) -> Void) async throws {
        guard circuitBreaker.allowRequest() else {
            throw LLMError.circuitBreakerOpen
        }

        var attempt = 1
        while true {
            do {
                try await streamOnce(messages: messages, onToken: onToken)
                circuitBreaker.recordSuccess()
                return
            } catch is CancellationError {
                // User stopped generation (or the task was cancelled). This isn't a
                // service failure — don't count it toward the circuit breaker or retry.
                throw CancellationError()
            } catch {
                circuitBreaker.recordFailure()
                if !retryStrategy.shouldRetry(attempt: attempt) {
                    throw LLMError.maxRetriesExceeded
                }
                guard circuitBreaker.allowRequest() else {
                    throw LLMError.circuitBreakerOpen
                }
                let delay = retryStrategy.delayForAttempt(attempt)
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                attempt += 1
            }
        }
    }

    /// Non-streaming convenience: accumulate the full response into one string.
    /// Reuses `stream` so retry/circuit-breaker behavior is identical.
    func complete(messages: [[String: String]]) async throws -> String {
        let box = TokenBox()
        try await stream(messages: messages) { token in
            box.append(token)
        }
        return box.value()
    }

    // MARK: Private — Request building

    private func buildAnthropicRequest(messages: [[String: String]]) -> URLRequest {
        let url = URL(string: "\(baseURL)/messages") ?? URL(string: "https://api.anthropic.com/v1/messages")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var systemContent: String?
        var anthropicMessages: [[String: String]] = []
        for msg in messages {
            if msg["role"] == "system" {
                if systemContent == nil {
                    systemContent = msg["content"] ?? ""
                } else {
                    systemContent = (systemContent ?? "") + "\n" + (msg["content"] ?? "")
                }
            } else {
                anthropicMessages.append(msg)
            }
        }

        var body: [String: Any] = [
            "model": config.modelName,
            "max_tokens": 4096,
            "messages": anthropicMessages,
            "stream": true
        ]
        if let system = systemContent, !system.isEmpty {
            body["system"] = system
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func buildOpenAICompatibleRequest(messages: [[String: String]]) -> URLRequest {
        guard let url = URL(string: "\(baseURL)/chat/completions") else {
            // Return an empty request; caller handles via streamOnce error
            let req = URLRequest(url: URL(string: "about:blank")!)
            return req
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "model": config.modelName,
            "messages": messages,
            "stream": true
        ]
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    // MARK: Private — Streaming

    private func streamOnce(messages: [[String: String]], onToken: @escaping (String) -> Void) async throws {
        let request = buildRequest(messages: messages)
        let (bytes, response) = try await Self.session.bytes(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw LLMError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw LLMError.httpError(httpResponse.statusCode)
        }

        let isAnthropic = config.provider == .claude

        var buffer = Data()
        let doubleNewline = Data([0x0A, 0x0A])
        var currentEventType = ""

        for try await byte in bytes {
            try Task.checkCancellation()   // honor "停止生成"
            buffer.append(byte)

            while let range = buffer.range(of: doubleNewline) {
                let eventData = buffer[..<range.lowerBound]
                buffer = Data(buffer[range.upperBound...])

                guard let eventBlock = String(data: eventData, encoding: .utf8) else { continue }
                let lines = eventBlock.components(separatedBy: "\n")

                for line in lines {
                    if line.hasPrefix("event: ") {
                        currentEventType = String(line.dropFirst(7)).trimmingCharacters(in: .whitespaces)
                    }
                    guard line.hasPrefix("data: ") else { continue }
                    let jsonStr = String(line.dropFirst(6))

                    if isAnthropic {
                        guard currentEventType == "content_block_delta" else { continue }
                        guard let data = jsonStr.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let delta = json["delta"] as? [String: Any],
                              let text = delta["text"] as? String else { continue }
                        onToken(text)
                    } else {
                        guard jsonStr != "[DONE]" else { continue }
                        guard let data = jsonStr.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let choices = json["choices"] as? [[String: Any]],
                              let delta = choices.first?["delta"] as? [String: Any],
                              let content = delta["content"] as? String else { continue }
                        onToken(content)
                    }
                }
            }
        }
    }
}

/// Thread-safe string accumulator for `LLMRouter.complete`. The streaming
/// callback may be invoked from arbitrary threads, so guard with a lock.
final class TokenBox: @unchecked Sendable {
    private var buffer = ""
    private let lock = NSLock()
    func append(_ s: String) { lock.lock(); buffer += s; lock.unlock() }
    func value() -> String { lock.lock(); defer { lock.unlock() }; return buffer }
}
