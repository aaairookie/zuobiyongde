import XCTest
@testable import ScreenSage

final class PipelineIntegrationTests: XCTestCase {
    func testChunkAndBM25SearchRoundtrip() async throws {
        let store = try KnowledgeStore.inMemory()
        try store.addDocument(
            content: "SwiftUI 是 Apple 的声明式 UI 框架。它支持 macOS 和 iOS。",
            metadata: ["file": "swift.md"]
        )
        try store.addDocument(
            content: "UIKit 是传统的 iOS UI 框架，基于命令式编程范式。",
            metadata: ["file": "uikit.md"]
        )

        let results = try await store.search(query: "Apple 声明式框架", topK: 3)
        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(results.first?.content.contains("SwiftUI") ?? false)
    }

    func testSSEParsingWithMalformedData() {
        let malformed = "garbage data\nnot valid sse\n".data(using: .utf8)!
        let parser = SSEParser()
        let tokens = parser.parse(data: malformed)
        XCTAssertTrue(tokens.isEmpty, "Malformed data should return empty tokens")
    }

    func testCircuitBreakerOpens() {
        let breaker = CircuitBreaker(threshold: 2, cooldown: 60)
        breaker.recordFailure()
        breaker.recordFailure()
        XCTAssertTrue(breaker.isOpen)
    }

    func testRetryStrategyExhaustion() {
        let strategy = RetryStrategy(maxRetries: 2)
        XCTAssertTrue(strategy.shouldRetry(attempt: 1))
        XCTAssertTrue(strategy.shouldRetry(attempt: 2))
        XCTAssertFalse(strategy.shouldRetry(attempt: 3))
    }
}
