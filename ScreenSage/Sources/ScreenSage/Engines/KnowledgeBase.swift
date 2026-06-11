import Foundation
import SQLite3
import PDFKit
import NaturalLanguage
import AppKit

// MARK: - KBError

enum KBError: LocalizedError {
    case databaseError(String)
    case embeddingError(String)
    case importError(String)

    var errorDescription: String? {
        switch self {
        case .databaseError(let msg): return "数据库错误: \(msg)"
        case .embeddingError(let msg): return "向量化错误: \(msg)"
        case .importError(let msg): return "导入错误: \(msg)"
        }
    }
}

// MARK: - DocumentLanguage

enum DocumentLanguage {
    case chinese
    case english
    case japanese
    case unknown
}

// MARK: - SearchResult

struct SearchResult {
    let content: String
    let score: Double
    let metadata: [String: String]
}

// MARK: - Chunker

enum Chunker {
    // MARK: Public

    static func chunk(text: String, language: DocumentLanguage) -> [String] {
        let (chunkSize, overlapSize): (Int, Int) = {
            switch language {
            case .chinese, .japanese: return (384, 128)
            case .english, .unknown: return (512, 96)
            }
        }()

        let segments = splitToSegments(text)
        guard !segments.isEmpty else { return [] }

        // Merge segments into chunks with sliding window overlap
        var chunks: [String] = []
        var segmentIndex = 0

        while segmentIndex < segments.count {
            var currentSegments: [String] = []
            var charCount = 0
            let firstSegIndex = segmentIndex

            while segmentIndex < segments.count && charCount < chunkSize {
                let seg = segments[segmentIndex]
                currentSegments.append(seg)
                charCount += seg.count
                segmentIndex += 1
            }

            let chunk = currentSegments.joined()
            if !chunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                chunks.append(chunk)
            }

            // Compute overlap: rewind segmentIndex so next chunk overlaps
            if segmentIndex < segments.count && segmentIndex > firstSegIndex {
                var overlapChars = 0
                var rewind = segmentIndex - 1
                while rewind > firstSegIndex && overlapChars < overlapSize {
                    overlapChars += segments[rewind].count
                    rewind -= 1
                }
                segmentIndex = rewind + 1
                // Ensure forward progress
                if segmentIndex <= firstSegIndex {
                    segmentIndex = firstSegIndex + 1
                }
            }
        }

        // Ensure no chunk exceeds 500 chars (trim if needed)
        return chunks.map { chunk in
            if chunk.count <= 500 { return chunk }
            return String(chunk.prefix(500))
        }
    }

    // MARK: Private helpers

    /// Hierarchical split: \n\n → \n → sentence endings
    private static func splitToSegments(_ text: String) -> [String] {
        var segments: [String] = []

        let paragraphs = text.components(separatedBy: "\n\n")

        for (pIdx, para) in paragraphs.enumerated() {
            let trimmed = para.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                if pIdx < paragraphs.count - 1 {
                    segments.append("\n\n")
                }
                continue
            }

            let lines = para.components(separatedBy: "\n")
            if lines.count > 1 {
                for (lIdx, line) in lines.enumerated() {
                    let lt = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if lt.isEmpty {
                        if lIdx < lines.count - 1 { segments.append("\n") }
                        continue
                    }
                    segments.append(contentsOf: splitBySentenceEndings(line))
                    if lIdx < lines.count - 1 { segments.append("\n") }
                }
            } else {
                segments.append(contentsOf: splitBySentenceEndings(para))
            }

            if pIdx < paragraphs.count - 1 {
                segments.append("\n\n")
            }
        }

        return segments
    }

    /// Split on 。！？.!?
    private static func splitBySentenceEndings(_ text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if "。！？.!?\n".contains(ch) {
                if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    result.append(current)
                }
                current = ""
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.append(current)
        }
        return result
    }
}

// MARK: - BM25Retriever

struct BM25Retriever {
    private let k1: Double = 1.5
    private let b: Double = 0.75

    private var documents: [String] = []
    private var docLengths: [Int] = []           // token count per doc
    private var avgdl: Double = 0
    private var termDocFreq: [String: Int] = [:] // df(t): docs containing term
    private var termFreqs: [[String: Int]] = []  // tf(t, d) per doc

    // MARK: Indexing

    mutating func addDocuments(_ docs: [String]) {
        for doc in docs {
            let tokens = tokenize(doc)
            documents.append(doc)
            docLengths.append(tokens.count)

            var tf: [String: Int] = [:]
            var seen: Set<String> = []
            for t in tokens {
                tf[t, default: 0] += 1
                if seen.insert(t).inserted {
                    termDocFreq[t, default: 0] += 1
                }
            }
            termFreqs.append(tf)
        }

        let totalLen = docLengths.reduce(0, +)
        avgdl = Double(totalLen) / Double(max(documents.count, 1))
    }

    // MARK: Search

    func search(query: String, topK: Int = 5) -> [(index: Int, content: String, score: Double)] {
        guard !documents.isEmpty else { return [] }

        let queryTokens = tokenize(query)
        guard !queryTokens.isEmpty else { return [] }

        let N = Double(documents.count)

        // IDF per query term
        var idfs: [String: Double] = [:]
        for t in queryTokens {
            let df = Double(termDocFreq[t] ?? 0)
            idfs[t] = log((N - df + 0.5) / (df + 0.5) + 1.0)
        }

        // Score each document
        var scores: [(index: Int, score: Double)] = []
        for i in 0..<documents.count {
            var score: Double = 0
            let tf = termFreqs[i]
            let dl = Double(docLengths[i])

            for t in queryTokens {
                guard let idf = idfs[t], idf > 0 else { continue }
                let ft = Double(tf[t] ?? 0)
                guard ft > 0 else { continue }
                let numerator = ft * (k1 + 1.0)
                let denominator = ft + k1 * (1.0 - b + b * dl / avgdl)
                score += idf * numerator / denominator
            }

            if score > 0 {
                scores.append((index: i, score: score))
            }
        }

        scores.sort { $0.score > $1.score }
        let top = scores.prefix(topK)
        return top.map { (index: $0.index, content: documents[$0.index], score: $0.score) }
    }

    // MARK: Tokenizer

    private func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        let chars = Array(text)
        var i = 0

        while i < chars.count {
            if chars[i].isCJK {
                // Collect consecutive CJK chars, produce unigrams + bigrams
                var block: [Character] = []
                while i < chars.count && chars[i].isCJK {
                    block.append(chars[i])
                    i += 1
                }
                // Unigrams
                for c in block {
                    tokens.append(String(c))
                }
                // Bigrams
                for j in 0..<(block.count - 1) {
                    tokens.append(String(block[j]) + String(block[j + 1]))
                }
            } else if chars[i].isWhitespace || chars[i].isAsciiPunctuation {
                i += 1
            } else {
                // Collect ASCII word
                var word = ""
                while i < chars.count,
                      !chars[i].isWhitespace,
                      !chars[i].isAsciiPunctuation,
                      !chars[i].isCJK {
                    word.append(chars[i])
                    i += 1
                }
                let lower = word.lowercased()
                if !lower.isEmpty {
                    tokens.append(lower)
                }
            }
        }

        return tokens
    }
}

// MARK: - Character helpers

private extension Character {
    var isCJK: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        let v = scalar.value
        return (0x4E00...0x9FFF).contains(v)      // CJK Unified Ideographs
            || (0x3400...0x4DBF).contains(v)      // CJK Extension A
            || (0xF900...0xFAFF).contains(v)      // CJK Compatibility
            || (0x3040...0x309F).contains(v)      // Hiragana
            || (0x30A0...0x30FF).contains(v)      // Katakana
            || (0xAC00...0xD7AF).contains(v)      // Hangul
    }

    var isAsciiPunctuation: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        return CharacterSet.punctuationCharacters.contains(scalar)
    }
}

// MARK: - KnowledgeStore

final class KnowledgeStore {
    var db: OpaquePointer?
    private var retriever = BM25Retriever()
    private var chunkIDByIndex: [String] = []
    private var metadataByChunkID: [String: [String: String]] = [:]

    // MARK: Init

    init(path: String) throws {
        if sqlite3_open(path, &db) != SQLITE_OK {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw KBError.databaseError(msg)
        }
        try createTables()
    }

    static func inMemory() throws -> KnowledgeStore {
        return try KnowledgeStore(path: ":memory:")
    }

    deinit {
        if let db = db {
            sqlite3_close(db)
        }
    }

    // MARK: Public API

    func addDocument(content: String, metadata: [String: String]) throws {
        let lang = detectLanguage(content)
        let chunks = Chunker.chunk(text: content, language: lang)
        guard !chunks.isEmpty else { return }

        let kbID = UUID().uuidString
        let metadataData = try JSONSerialization.data(withJSONObject: metadata, options: [])
        let metadataJSON = String(data: metadataData, encoding: .utf8) ?? "{}"
        let now = ISO8601DateFormatter().string(from: Date())

        // Insert knowledge base entry
        try exec(sql: "INSERT INTO knowledge_bases (id, name, created_at) VALUES (?, ?, ?);",
                 params: [.text(kbID), .text(kbID), .text(now)])

        // Insert each chunk
        for (i, chunk) in chunks.enumerated() {
            let chunkID = UUID().uuidString
            try exec(sql: "INSERT INTO chunks (id, kb_id, chunk_index, content, metadata) VALUES (?, ?, ?, ?, ?);",
                     params: [.text(chunkID), .text(kbID), .integer(Int64(i)), .text(chunk), .text(metadataJSON)])
            chunkIDByIndex.append(chunkID)
            metadataByChunkID[chunkID] = metadata
        }

        // Index chunks in BM25
        retriever.addDocuments(chunks)
    }

    func search(query: String, topK: Int = 5) async throws -> [SearchResult] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let results = retriever.search(query: query, topK: topK)

        return results.compactMap { result in
            guard result.index < chunkIDByIndex.count else { return nil }
            let chunkID = chunkIDByIndex[result.index]
            guard let meta = metadataByChunkID[chunkID] else { return nil }
            return SearchResult(content: result.content, score: result.score, metadata: meta)
        }
    }

    // MARK: Private

    private func createTables() throws {
        let sql = """
        CREATE TABLE IF NOT EXISTS knowledge_bases (
            id TEXT PRIMARY KEY,
            name TEXT,
            created_at TEXT
        );
        CREATE TABLE IF NOT EXISTS chunks (
            id TEXT PRIMARY KEY,
            kb_id TEXT,
            chunk_index INTEGER,
            content TEXT,
            metadata TEXT
        );
        CREATE INDEX IF NOT EXISTS idx_chunks_kb_id ON chunks(kb_id);
        """
        try execRaw(sql: sql)

        // Add embedding column if not present (migration)
        let alterSQL = "ALTER TABLE chunks ADD COLUMN embedding BLOB;"
        do {
            try execRaw(sql: alterSQL)
        } catch {
            // Column already exists — ignore
        }
    }

    private func detectLanguage(_ text: String) -> DocumentLanguage {
        let cjkCount = text.unicodeScalars.filter { scalar in
            let v = scalar.value
            return (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0xF900...0xFAFF).contains(v)
        }.count
        let total = text.unicodeScalars.count
        guard total > 0 else { return .unknown }
        let ratio = Double(cjkCount) / Double(total)
        return ratio > 0.3 ? .chinese : .english
    }

    // MARK: SQLite helpers

    private enum BindValue {
        case text(String)
        case integer(Int64)
        case null
    }

    private func execRaw(sql: String) throws {
        guard let db = db else { throw KBError.databaseError("数据库未打开") }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(errMsg)
            throw KBError.databaseError(msg)
        }
    }

    private func exec(sql: String, params: [BindValue]) throws {
        guard let db = db else { throw KBError.databaseError("数据库未打开") }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw KBError.databaseError(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        for (i, param) in params.enumerated() {
            let idx = Int32(i + 1)
            switch param {
            case .text(let s):
                sqlite3_bind_text(stmt, idx, (s as NSString).utf8String, -1, SQLITE_TRANSIENT)
            case .integer(let n):
                sqlite3_bind_int64(stmt, idx, n)
            case .null:
                sqlite3_bind_null(stmt, idx)
            }
        }

        if sqlite3_step(stmt) != SQLITE_DONE {
            throw KBError.databaseError(String(cString: sqlite3_errmsg(db)))
        }
    }
}

/// SQLITE_TRANSIENT: tells SQLite to copy the string
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// MARK: - Embedding Provider Protocol

protocol EmbeddingProvider {
    func embed(_ text: String) async throws -> [Float]
}

// MARK: - Native Embedding (macOS 15+)

@available(macOS 15.0, *)
struct NativeEmbeddingProvider: EmbeddingProvider {
    func embed(_ text: String) async throws -> [Float] {
        guard let embedding = NLEmbedding.sentenceEmbedding(for: .english) else {
            throw KBError.embeddingError("NLEmbedding not available")
        }
        guard let vector = embedding.vector(for: text) else {
            throw KBError.embeddingError("Failed to create vector")
        }
        return vector.map { Float($0) }
    }
}

// MARK: - OpenAI Embedding API Fallback

struct OpenAIEmbeddingProvider: EmbeddingProvider {
    let apiKey: String
    let model: String

    func embed(_ text: String) async throws -> [Float] {
        guard let url = URL(string: "https://api.openai.com/v1/embeddings") else {
            throw KBError.embeddingError("Invalid embeddings URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": model, "input": text]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200 else {
            throw KBError.embeddingError("OpenAI API error")
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dataArr = json["data"] as? [[String: Any]],
              let embedding = dataArr.first?["embedding"] as? [Double] else {
            throw KBError.embeddingError("Invalid response format")
        }
        return embedding.map { Float($0) }
    }
}

// MARK: - Embedding Manager

final class EmbeddingManager {
    private let store: KnowledgeStore
    private var provider: EmbeddingProvider?
    private(set) var currentTier: String = "bm25"

    init(store: KnowledgeStore) {
        self.store = store
    }

    func configureNative() throws {
        guard #available(macOS 15.0, *) else {
            throw KBError.embeddingError("macOS 15+ required for native embeddings")
        }
        self.provider = NativeEmbeddingProvider()
        self.currentTier = "native"
    }

    func configureOpenAI(key: String, model: String = "text-embedding-3-small") {
        self.provider = OpenAIEmbeddingProvider(apiKey: key, model: model)
        self.currentTier = "openai"
    }

    func searchWithEmbedding(query: String, topK: Int = 5) async throws -> [SearchResult] {
        guard let provider = provider else {
            // Fallback to BM25
            return try await store.search(query: query, topK: topK)
        }
        let queryVector = try await provider.embed(query)
        let allChunks = try store.allChunksWithEmbeddings()
        var scored: [(chunk: String, metadata: [String: String], score: Float)] = []
        for chunk in allChunks {
            guard let emb = chunk.embedding, !emb.isEmpty else { continue }
            let similarity = cosineSimilarity(queryVector, emb)
            if similarity > 0.3 {
                scored.append((chunk.content, chunk.metadata, similarity))
            }
        }
        return scored
            .sorted { $0.score > $1.score }
            .prefix(topK)
            .map { SearchResult(content: $0.chunk, score: Double($0.score), metadata: $0.metadata) }
    }

    private func cosineSimilarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot: Float = 0, normA: Float = 0, normB: Float = 0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        guard normA > 0, normB > 0 else { return 0 }
        return dot / (sqrt(normA) * sqrt(normB))
    }
}

// MARK: - KnowledgeStore Extensions

extension KnowledgeStore {
    struct ChunkWithEmbedding {
        let content: String
        let embedding: [Float]?
        let metadata: [String: String]
    }

    func allChunksWithEmbeddings() throws -> [ChunkWithEmbedding] {
        var results: [ChunkWithEmbedding] = []
        let sql = "SELECT content, embedding, metadata FROM chunks;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return results }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let content = String(cString: sqlite3_column_text(stmt, 0))
            var embedding: [Float]?
            if let blob = sqlite3_column_blob(stmt, 1) {
                let count = sqlite3_column_bytes(stmt, 1) / Int32(MemoryLayout<Float>.size)
                if count > 0 {
                    let ptr = blob.bindMemory(to: Float.self, capacity: Int(count))
                    embedding = Array(UnsafeBufferPointer(start: ptr, count: Int(count)))
                }
            }
            let metadataStr = String(cString: sqlite3_column_text(stmt, 2))
            let metadata = (try? JSONDecoder().decode([String: String].self,
                from: metadataStr.data(using: .utf8) ?? Data())) ?? [:]
            results.append(ChunkWithEmbedding(content: content, embedding: embedding, metadata: metadata))
        }
        return results
    }

    func updateEmbedding(chunkID: String, vector: [Float]) throws {
        let vectorData = vector.withUnsafeBytes { Data($0) }
        let sql = "UPDATE chunks SET embedding = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw KBError.databaseError("Failed to prepare embedding update")
        }
        defer { sqlite3_finalize(stmt) }
        vectorData.withUnsafeBytes { ptr in
            _ = sqlite3_bind_blob(stmt, 1, ptr.baseAddress, Int32(vectorData.count), nil)
        }
        sqlite3_bind_text(stmt, 2, chunkID, -1, nil)
        if sqlite3_step(stmt) != SQLITE_DONE {
            throw KBError.databaseError("Failed to update embedding")
        }
    }
}

// MARK: - File Import

struct FileImporter {
    static func importFile(url: URL) throws -> (content: String, metadata: [String: String]) {
        let ext = url.pathExtension.lowercased()
        let filename = url.lastPathComponent
        switch ext {
        case "txt", "md", "markdown":
            let content = try String(contentsOf: url, encoding: .utf8)
            return (content, ["filename": filename, "type": "text"])
        case "pdf":
            guard let pdf = PDFDocument(url: url) else {
                throw KBError.importError("无法读取 PDF: \(filename)")
            }
            var text = ""
            for i in 0..<pdf.pageCount {
                if let page = pdf.page(at: i), let pageText = page.string {
                    text += pageText + "\n"
                }
            }
            return (text, ["filename": filename, "type": "pdf", "pages": "\(pdf.pageCount)"])
        case "docx":
            let docData = try Data(contentsOf: url)
            let attributed = try NSAttributedString(
                data: docData,
                options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                documentAttributes: nil
            )
            return (attributed.string, ["filename": filename, "type": "docx"])
        default:
            throw KBError.importError("不支持的文件格式: .\(ext)")
        }
    }
}
