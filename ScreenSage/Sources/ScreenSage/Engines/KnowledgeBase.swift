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

    /// A self-contained indexed document: each row carries its own id + metadata,
    /// so search results never depend on external array-index alignment.
    private struct Doc {
        let id: String
        let content: String
        let metadata: [String: String]
        let length: Int
        let tf: [String: Int]
    }
    private var docs: [Doc] = []
    private var avgdl: Double = 0
    private var termDocFreq: [String: Int] = [:] // df(t): docs containing term

    // MARK: Indexing

    mutating func addDocuments(_ items: [(id: String, content: String, metadata: [String: String])]) {
        for item in items {
            let tokens = tokenize(item.content)
            var tf: [String: Int] = [:]
            var seen: Set<String> = []
            for t in tokens {
                tf[t, default: 0] += 1
                if seen.insert(t).inserted {
                    termDocFreq[t, default: 0] += 1
                }
            }
            docs.append(Doc(id: item.id, content: item.content,
                            metadata: item.metadata, length: tokens.count, tf: tf))
        }

        let totalLen = docs.reduce(0) { $0 + $1.length }
        avgdl = Double(totalLen) / Double(max(docs.count, 1))
    }

    // MARK: Search

    func search(query: String, topK: Int = 5) -> [(id: String, content: String, metadata: [String: String], score: Double)] {
        guard !docs.isEmpty else { return [] }

        let queryTokens = tokenize(query)
        guard !queryTokens.isEmpty else { return [] }

        let N = Double(docs.count)

        // IDF per query term
        var idfs: [String: Double] = [:]
        for t in queryTokens {
            let df = Double(termDocFreq[t] ?? 0)
            idfs[t] = log((N - df + 0.5) / (df + 0.5) + 1.0)
        }

        // Score each document
        var scores: [(index: Int, score: Double)] = []
        for i in 0..<docs.count {
            var score: Double = 0
            let tf = docs[i].tf
            let dl = Double(docs[i].length)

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
        return top.map { (id: docs[$0.index].id,
                          content: docs[$0.index].content,
                          metadata: docs[$0.index].metadata,
                          score: $0.score) }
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

final class KnowledgeStore: @unchecked Sendable {
    var db: OpaquePointer?
    private var retriever = BM25Retriever()
    /// Serializes all DB + in-memory index access so the store is safe to use
    /// from background tasks (imports run off the main thread).
    private let queue = DispatchQueue(label: "com.screensage.knowledgestore")

    // MARK: Init

    init(path: String) throws {
        if sqlite3_open(path, &db) != SQLITE_OK {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw KBError.databaseError(msg)
        }
        try createTables()
        loadIndexFromDB()
    }

    /// Rebuild the in-memory BM25 index from persisted chunks. Without this, the
    /// index is empty after every app restart (it's only populated in addDocument),
    /// so search returns nothing even though chunks exist on disk.
    private func loadIndexFromDB() {
        let sql = "SELECT id, content, metadata, kb_id FROM chunks ORDER BY rowid;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }

        var items: [(id: String, content: String, metadata: [String: String])] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let chunkID = String(cString: sqlite3_column_text(stmt, 0))
            let content = String(cString: sqlite3_column_text(stmt, 1))
            let metaStr = String(cString: sqlite3_column_text(stmt, 2))
            let kbID = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
            var metadata = (try? JSONDecoder().decode([String: String].self,
                from: metaStr.data(using: .utf8) ?? Data())) ?? [:]
            metadata["kb_id"] = kbID
            items.append((id: chunkID, content: content, metadata: metadata))
        }
        retriever.addDocuments(items)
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
        try queue.sync {
            let lang = detectLanguage(content)
            let chunks = Chunker.chunk(text: content, language: lang)
            guard !chunks.isEmpty else { return }

            let kbID = UUID().uuidString
            // Name the KB row after the source file so the UI can list real names.
            let kbName = metadata["filename"] ?? kbID
            let metadataData = try JSONSerialization.data(withJSONObject: metadata, options: [])
            let metadataJSON = String(data: metadataData, encoding: .utf8) ?? "{}"
            let now = ISO8601DateFormatter().string(from: Date())

            // Insert knowledge base entry
            try exec(sql: "INSERT INTO knowledge_bases (id, name, created_at) VALUES (?, ?, ?);",
                     params: [.text(kbID), .text(kbName), .text(now)])

            // Insert each chunk + build the BM25 index rows (id + metadata inline).
            var items: [(id: String, content: String, metadata: [String: String])] = []
            for (i, chunk) in chunks.enumerated() {
                let chunkID = UUID().uuidString
                try exec(sql: "INSERT INTO chunks (id, kb_id, chunk_index, content, metadata) VALUES (?, ?, ?, ?, ?);",
                         params: [.text(chunkID), .text(kbID), .integer(Int64(i)), .text(chunk), .text(metadataJSON)])
                var meta = metadata
                meta["kb_id"] = kbID
                items.append((id: chunkID, content: chunk, metadata: meta))
            }

            // Index chunks in BM25
            retriever.addDocuments(items)
        }
    }

    func search(query: String, topK: Int = 5, kbFilter: String? = nil) async throws -> [SearchResult] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        return queue.sync {
            // Over-fetch when filtering so we still get topK after dropping other KBs.
            let fetch = kbFilter == nil ? topK : topK * 4
            let results = retriever.search(query: query, topK: fetch)
            return results.compactMap { r -> SearchResult? in
                if let kbFilter, r.metadata["kb_id"] != kbFilter { return nil }
                // Drop weak/incidental matches. Chinese is tokenised per-character,
                // so a greeting like "你好" matches any chunk containing "好" at a
                // low score (~3) while a real question scores ~15+. Without this
                // floor that noise reaches the model as authoritative 参考资料.
                if r.score < Self.bm25ScoreFloor { return nil }
                return SearchResult(content: r.content, score: r.score, metadata: r.metadata)
            }.prefix(topK).map { $0 }
        }
    }

    /// Minimum BM25 score for a chunk to count as a real match. Measured against
    /// the user's corpus: chitchat tops out at ~3.2, real questions score ≥14.
    private static let bm25ScoreFloor: Double = 5.0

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

// MARK: - OpenAI-Compatible Embedding API (OpenAI / SiliconFlow / DashScope …)

struct OpenAIEmbeddingProvider: EmbeddingProvider {
    let apiKey: String
    let model: String
    /// Base URL up to and including `/v1`. Defaults to OpenAI; point this at a
    /// Chinese provider (e.g. https://api.siliconflow.cn/v1) for Chinese text.
    var baseURL: String = "https://api.openai.com/v1"

    func embed(_ text: String) async throws -> [Float] {
        guard let url = URL(string: "\(baseURL)/embeddings") else {
            throw KBError.embeddingError("Invalid embeddings URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": model, "input": text]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.timeoutInterval = 30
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

    func configureOpenAI(key: String, model: String = "text-embedding-3-small") {
        self.provider = OpenAIEmbeddingProvider(apiKey: key, model: model)
        self.currentTier = "openai"
    }

    /// Configure an OpenAI-compatible embedding endpoint (SiliconFlow, DashScope,
    /// etc.) that handles Chinese well. `baseURL` includes the `/v1` suffix.
    func configureCompatible(key: String, model: String, baseURL: String) {
        self.provider = OpenAIEmbeddingProvider(apiKey: key, model: model, baseURL: baseURL)
        self.currentTier = "compatible"
    }

    /// Compute and persist embeddings for any chunks that don't have one yet.
    /// No-op for the BM25 tier (no provider). Returns the number of chunks embedded.
    @discardableResult
    func embedPendingChunks() async throws -> Int {
        guard let provider = provider else { return 0 }
        let pending = try store.chunksMissingEmbeddings()
        for chunk in pending {
            let vector = try await provider.embed(chunk.content)
            try store.updateEmbedding(chunkID: chunk.id, vector: vector)
        }
        return pending.count
    }

    func searchWithEmbedding(query: String, topK: Int = 5, kbFilter: String? = nil) async throws -> [SearchResult] {
        guard let provider = provider else {
            // No embedding provider configured → keyword search.
            return try await store.search(query: query, topK: topK, kbFilter: kbFilter)
        }

        // Always compute BM25 results — they're the backstop and one half of the
        // hybrid fusion below.
        let keywordResults = try await store.search(query: query, topK: topK, kbFilter: kbFilter)

        // Vector search only works if chunks actually have embeddings. If none do
        // (e.g. nothing was ever embedded, or the configured key is invalid), fall
        // back to BM25 rather than silently returning nothing.
        let allChunks = try store.allChunksWithEmbeddings()
        let embedded = allChunks.filter { chunk in
            (chunk.embedding?.isEmpty == false)
                && (kbFilter == nil || chunk.metadata["kb_id"] == kbFilter)
        }
        guard !embedded.isEmpty else { return keywordResults }

        // Embedding the query can fail (bad/mismatched API key). Fall back to BM25.
        let queryVector: [Float]
        do {
            queryVector = try await provider.embed(query)
        } catch {
            return keywordResults
        }

        var vectorScored: [(content: String, metadata: [String: String], score: Float)] = []
        for chunk in embedded {
            guard let emb = chunk.embedding else { continue }
            let similarity = cosineSimilarity(queryVector, emb)
            if similarity > 0.3 {
                vectorScored.append((chunk.content, chunk.metadata, similarity))
            }
        }
        let vectorResults = vectorScored
            .sorted { $0.score > $1.score }
            .prefix(topK)
            .map { SearchResult(content: $0.content, score: Double($0.score), metadata: $0.metadata) }

        if vectorResults.isEmpty { return keywordResults }

        // Hybrid: fuse keyword + vector rankings with Reciprocal Rank Fusion.
        // RRF is rank-based so it doesn't need the two score scales to match.
        return reciprocalRankFusion(vectorResults, keywordResults, topK: topK)
    }

    /// Reciprocal Rank Fusion: score(doc) = Σ 1/(k + rank) across both lists.
    /// Documents appearing in both rankings bubble to the top. Dedup by content.
    private func reciprocalRankFusion(_ a: [SearchResult], _ b: [SearchResult], topK: Int, k: Double = 60) -> [SearchResult] {
        var fused: [String: (result: SearchResult, score: Double)] = [:]
        for list in [a, b] {
            for (rank, r) in list.enumerated() {
                let contribution = 1.0 / (k + Double(rank + 1))
                if let existing = fused[r.content] {
                    fused[r.content] = (existing.result, existing.score + contribution)
                } else {
                    fused[r.content] = (r, contribution)
                }
            }
        }
        return fused.values
            .sorted { $0.score > $1.score }
            .prefix(topK)
            .map { SearchResult(content: $0.result.content, score: $0.score, metadata: $0.result.metadata) }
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
        queue.sync {
            var results: [ChunkWithEmbedding] = []
            let sql = "SELECT content, embedding, metadata, kb_id FROM chunks;"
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
                var metadata = (try? JSONDecoder().decode([String: String].self,
                    from: metadataStr.data(using: .utf8) ?? Data())) ?? [:]
                metadata["kb_id"] = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
                results.append(ChunkWithEmbedding(content: content, embedding: embedding, metadata: metadata))
            }
            return results
        }
    }

    /// Total number of imported documents (one row per addDocument call).
    func documentCount() throws -> Int {
        queue.sync {
            var count = 0
            let sql = "SELECT COUNT(*) FROM knowledge_bases;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                count = Int(sqlite3_column_int(stmt, 0))
            }
            return count
        }
    }

    /// Cheap chunk count via COUNT(*) — avoids loading every embedding BLOB just
    /// to call .count on the array (which the UI used to do).
    func chunkCount() throws -> Int {
        queue.sync {
            var count = 0
            let sql = "SELECT COUNT(*) FROM chunks;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            if sqlite3_step(stmt) == SQLITE_ROW {
                count = Int(sqlite3_column_int(stmt, 0))
            }
            return count
        }
    }

    struct KBRow { let id: String; let name: String; let chunkCount: Int }

    /// One row per imported document, with its chunk count — for the KB list UI.
    func listKnowledgeBases() throws -> [KBRow] {
        queue.sync {
            var rows: [KBRow] = []
            let sql = """
            SELECT kb.id, kb.name, COUNT(c.id)
            FROM knowledge_bases kb
            LEFT JOIN chunks c ON c.kb_id = kb.id
            GROUP BY kb.id, kb.name
            ORDER BY kb.created_at;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return rows }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = String(cString: sqlite3_column_text(stmt, 0))
                let rawName = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? id
                let count = Int(sqlite3_column_int(stmt, 2))
                // Pre-Batch-2 imports named the KB row after a UUID. Fall back to the
                // source filename stored in chunk metadata so the picker reads sensibly.
                let name = (rawName == id) ? (firstChunkFilename(kbID: id) ?? rawName) : rawName
                rows.append(KBRow(id: id, name: name, chunkCount: count))
            }
            return rows
        }
    }

    /// The `filename` recorded in the first chunk's metadata for a KB, if any.
    /// Caller already holds `queue`; this runs a plain query without re-entering it.
    private func firstChunkFilename(kbID: String) -> String? {
        let sql = "SELECT metadata FROM chunks WHERE kb_id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, kbID, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW,
              let cStr = sqlite3_column_text(stmt, 0) else { return nil }
        let json = String(cString: cStr)
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let filename = obj["filename"] as? String else { return nil }
        return filename
    }

    /// Wipe all documents + chunks from disk AND reset the in-memory index.
    /// Without resetting the index, search would keep matching deleted content.
    func clearAll() throws {
        try queue.sync {
            try exec(sql: "DELETE FROM chunks;", params: [])
            try exec(sql: "DELETE FROM knowledge_bases;", params: [])
            retriever = BM25Retriever()
        }
    }

    /// Delete a single knowledge base (one imported document) and rebuild the index.
    func deleteKnowledgeBase(id: String) throws {
        try queue.sync {
            try exec(sql: "DELETE FROM chunks WHERE kb_id = ?;", params: [.text(id)])
            try exec(sql: "DELETE FROM knowledge_bases WHERE id = ?;", params: [.text(id)])
            // Rebuild the in-memory index from what's left on disk.
            retriever = BM25Retriever()
            loadIndexFromDB()
        }
    }

    /// Chunk ids + content for rows that don't yet have an embedding stored.
    func chunksMissingEmbeddings() throws -> [(id: String, content: String)] {
        queue.sync {
            var results: [(id: String, content: String)] = []
            let sql = "SELECT id, content FROM chunks WHERE embedding IS NULL;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return results }
            defer { sqlite3_finalize(stmt) }
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = String(cString: sqlite3_column_text(stmt, 0))
                let content = String(cString: sqlite3_column_text(stmt, 1))
                results.append((id, content))
            }
            return results
        }
    }

    func updateEmbedding(chunkID: String, vector: [Float]) throws {
        try queue.sync {
            let vectorData = vector.withUnsafeBytes { Data($0) }
            let sql = "UPDATE chunks SET embedding = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw KBError.databaseError("Failed to prepare embedding update")
            }
            defer { sqlite3_finalize(stmt) }
            // SQLITE_TRANSIENT: sqlite must copy now, because step() runs after these
            // temporary buffers (withUnsafeBytes ptr / String bridge) are gone.
            vectorData.withUnsafeBytes { ptr in
                _ = sqlite3_bind_blob(stmt, 1, ptr.baseAddress, Int32(vectorData.count), SQLITE_TRANSIENT)
            }
            sqlite3_bind_text(stmt, 2, (chunkID as NSString).utf8String, -1, SQLITE_TRANSIENT)
            if sqlite3_step(stmt) != SQLITE_DONE {
                throw KBError.databaseError("Failed to update embedding")
            }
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
