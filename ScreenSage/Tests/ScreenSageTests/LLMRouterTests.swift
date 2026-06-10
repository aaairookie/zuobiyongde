import XCTest
@testable import ScreenSage

final class LLMRouterTests: XCTestCase {
    func testAnthropicURL() {
        let config = ModelConfig(name: "Claude", provider: .claude, modelName: "claude-sonnet-4-6")
        let router = LLMRouter(config: config, apiKey: "test-key")
        let request = router.buildRequest(messages: [["role": "user", "content": "hi"]])
        XCTAssertEqual(request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(request.value(forHTTPHeaderField: "x-api-key"), "test-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
    }

    func testOpenAIURL() {
        let config = ModelConfig(name: "GPT", provider: .openai, modelName: "gpt-4o")
        let router = LLMRouter(config: config, apiKey: "sk-test")
        let request = router.buildRequest(messages: [["role": "user", "content": "hi"]])
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test")
    }

    func testCustomBaseURL() {
        let config = ModelConfig(name: "Local", provider: .custom, modelName: "llama3", baseURL: "http://localhost:11434/v1")
        let router = LLMRouter(config: config, apiKey: "ollama")
        let request = router.buildRequest(messages: [["role": "user", "content": "hi"]])
        XCTAssertEqual(request.url?.absoluteString, "http://localhost:11434/v1/chat/completions")
    }

    func testSSEParsing() {
        let sseData = """
        data: {"choices":[{"delta":{"content":"Hello"}}]}

        data: {"choices":[{"delta":{"content":" World"}}]}

        data: [DONE]
        """.data(using: .utf8)!
        let parser = SSEParser()
        let tokens = parser.parse(data: sseData)
        XCTAssertEqual(tokens, ["Hello", " World"])
    }

    func testAnthropicSSEParsing() {
        let sseData = """
        event: content_block_delta
        data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"Hello"}}

        event: content_block_delta
        data: {"type":"content_block_delta","delta":{"type":"text_delta","text":" World"}}
        """.data(using: .utf8)!
        let parser = AnthropicSSEParser()
        let tokens = parser.parse(data: sseData)
        XCTAssertEqual(tokens, ["Hello", " World"])
    }

    func testRetryStrategy() {
        let strategy = RetryStrategy(maxRetries: 3)
        XCTAssertEqual(strategy.delayForAttempt(1), 1.0)
        XCTAssertEqual(strategy.delayForAttempt(2), 2.0)
        XCTAssertEqual(strategy.delayForAttempt(3), 4.0)
        XCTAssertFalse(strategy.shouldRetry(attempt: 4))
    }
}
