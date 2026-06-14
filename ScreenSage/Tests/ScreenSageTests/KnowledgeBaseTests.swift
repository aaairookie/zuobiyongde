import XCTest
@testable import ScreenSage

final class KnowledgeBaseTests: XCTestCase {
    func testChunkChineseText() {
        let text = String(repeating: "这是一段中文测试文本。", count: 100)
        let chunks = Chunker.chunk(text: text, language: .chinese)
        XCTAssertFalse(chunks.isEmpty)
        for chunk in chunks {
            XCTAssertLessThanOrEqual(chunk.count, 500)
        }
    }

    func testChunkEnglishText() {
        let text = String(repeating: "This is a test sentence for chunking. ", count: 200)
        let chunks = Chunker.chunk(text: text, language: .english)
        XCTAssertFalse(chunks.isEmpty)
    }

    func testChunkPreservesOverlap() {
        let text = "第一段内容。\n\n第二段内容。\n\n第三段内容。"
        let chunks = Chunker.chunk(text: text, language: .chinese)
        if chunks.count >= 2 {
            XCTAssertFalse(chunks[1].isEmpty)
        }
    }

    func testBM25BasicRetrieval() async throws {
        let store = try KnowledgeStore.inMemory()
        try store.addDocument(content: "Swift 是苹果公司开发的编程语言，Swift 编程语言用于苹果生态开发", metadata: ["file": "swift.txt"])
        try store.addDocument(content: "Python 是一种解释型编程语言，Python 编程语言广泛用于数据科学", metadata: ["file": "python.txt"])
        try store.addDocument(content: "苹果公司总部位于加州库比蒂诺，与编程语言无关", metadata: ["file": "apple.txt"])
        try store.addDocument(content: "今天天气很好，适合出去散步喝咖啡", metadata: ["file": "weather.txt"])

        let results = try await store.search(query: "苹果公司的编程语言", topK: 3)
        // The Swift doc is the strongest match and must rank first.
        XCTAssertFalse(results.isEmpty)
        XCTAssertTrue(results[0].content.contains("Swift"))
        // The score floor drops weak/incidental matches, so every returned
        // chunk clears it and the unrelated weather doc never appears.
        for r in results {
            XCTAssertGreaterThanOrEqual(r.score, 5.0)
            XCTAssertFalse(r.content.contains("天气"))
        }
    }

    func testBM25EmptyQuery() async throws {
        let store = try KnowledgeStore.inMemory()
        let results = try await store.search(query: "", topK: 5)
        XCTAssertTrue(results.isEmpty)
    }

    func testChitchatFilteredByScoreFloor() async throws {
        // Regression: a greeting like "你好" tokenises to "你"/"好"/"你好" and
        // incidentally matches any chunk containing "好" at a very low BM25
        // score (~0.2). The score floor must drop those so chitchat never
        // reaches the model dressed up as authoritative 参考资料.
        let store = try KnowledgeStore.inMemory()
        try store.addDocument(content: "员工收到礼品应当好好按照公司规定上交并登记，礼品处理流程包括申报和审批。", metadata: ["file": "gift.txt"])
        try store.addDocument(content: "好的报销流程需要提交发票和审批单，财务部门负责审核。", metadata: ["file": "reimburse.txt"])

        let results = try await store.search(query: "你好", topK: 5)
        XCTAssertTrue(results.isEmpty, "Chitchat must not retrieve knowledge-base chunks")
    }
}
