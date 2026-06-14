import XCTest
@testable import ScreenSage

final class PipelineIntegrationTests: XCTestCase {
    func testChunkAndBM25SearchRoundtrip() async throws {
        let store = try KnowledgeStore.inMemory()
        try store.addDocument(
            content: "SwiftUI 是 Apple 推出的声明式 UI 框架。SwiftUI 声明式语法让 UI 开发更简洁，SwiftUI 支持 macOS 和 iOS。",
            metadata: ["file": "swift.md"]
        )
        try store.addDocument(
            content: "UIKit 是传统的 iOS UI 框架，基于命令式编程范式。",
            metadata: ["file": "uikit.md"]
        )
        try store.addDocument(
            content: "数据库索引用于加速查询，和界面开发无关。",
            metadata: ["file": "db.md"]
        )

        let results = try await store.search(query: "SwiftUI 声明式 UI 框架", topK: 3)
        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(results.first?.content.contains("SwiftUI") ?? false)
        // Every returned chunk must clear the relevance floor.
        for r in results {
            XCTAssertGreaterThanOrEqual(r.score, 5.0)
        }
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
