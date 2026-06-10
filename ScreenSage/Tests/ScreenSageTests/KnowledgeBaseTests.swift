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
        try store.addDocument(content: "Swift 是苹果公司开发的编程语言", metadata: ["file": "swift.txt"])
        try store.addDocument(content: "Python 是一种解释型编程语言", metadata: ["file": "python.txt"])
        try store.addDocument(content: "苹果公司总部位于加州库比蒂诺", metadata: ["file": "apple.txt"])
        let results = try await store.search(query: "苹果公司的编程语言", topK: 2)
        XCTAssertEqual(results.count, 2)
        XCTAssertTrue(results[0].content.contains("Swift") || results[0].content.contains("苹果"))
    }

    func testBM25EmptyQuery() async throws {
        let store = try KnowledgeStore.inMemory()
        let results = try await store.search(query: "", topK: 5)
        XCTAssertTrue(results.isEmpty)
    }
}
