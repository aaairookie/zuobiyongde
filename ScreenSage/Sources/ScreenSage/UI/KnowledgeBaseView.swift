import SwiftUI
import UniformTypeIdentifiers

struct KnowledgeBaseView: View {
    @Environment(AppState.self) private var appState
    @State private var isImporting = false
    @State private var importProgress = ""
    @State private var isImportingFiles = false

    private var nonEmptyFiles: [KnowledgeBaseInfo] {
        appState.knowledgeBases.filter { $0.documentCount > 0 }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("知识库")
                    .font(.headline)
                Spacer()
                Button(action: { isImporting = true }) {
                    Label("导入文件", systemImage: "plus")
                }
                .disabled(isImportingFiles)
            }
            .padding()

            Divider()

            if nonEmptyFiles.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary)
                    Text("还没有知识库")
                        .font(.title3)
                    Text("点击「导入文件」添加 PDF、Markdown、TXT 或 DOCX")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("导入后可用于自动答题参考")
                        .font(.caption2)
                        .foregroundColor(.secondary.opacity(0.7))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(nonEmptyFiles) { kb in
                        HStack {
                            Image(systemName: "doc.text.fill")
                                .foregroundColor(.blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kb.name).font(.body)
                                Text("\(kb.chunkCount) 分块")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in deleteKBs(offsets) }
                }
            }

            // Status / progress bar
            if !importProgress.isEmpty || isImportingFiles {
                HStack {
                    if isImportingFiles {
                        ProgressView().scaleEffect(0.6)
                    } else if importProgress.contains("失败") || importProgress.contains("未初始化") {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.red)
                            .font(.caption)
                    } else {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                            .font(.caption)
                    }
                    Text(importProgress)
                        .font(.caption)
                        .foregroundColor(importProgress.contains("失败") ? .red : .secondary)
                }
                .padding(.horizontal)
                .padding(.vertical, 6)
            }

            HStack(spacing: 8) {
                if !nonEmptyFiles.isEmpty {
                    Button("清空知识库") {
                        try? appState.knowledgeStore?.clearAll()
                        appState.knowledgeBases.removeAll()
                        importProgress = ""
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundColor(.red)
                }
                Spacer()
                Text("共 \(nonEmptyFiles.count) 个知识库 · \(nonEmptyFiles.reduce(0) { $0 + $1.documentCount }) 文档")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal)
            .padding(.bottom, 8)
        }
        .frame(minWidth: 320, minHeight: 350)
        .onAppear { loadExistingKB() }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.pdf, .plainText, .data,
                UTType(filenameExtension: "md") ?? .plainText,
                UTType(filenameExtension: "docx") ?? .data],
            allowsMultipleSelection: true
        ) { result in
            importFiles(result)
        }
    }

    /// Rebuild the KB list from what's persisted on disk. Without this the view
    /// shows "还没有知识库" after every restart even though the DB still has data.
    private func loadExistingKB() {
        guard let store = appState.knowledgeStore else { return }
        refreshKBList(store)
    }

    /// One row per imported document, with a cheap COUNT(*)-based chunk count.
    private func refreshKBList(_ store: KnowledgeStore) {
        let rows = (try? store.listKnowledgeBases()) ?? []
        appState.knowledgeBases = rows.map {
            KnowledgeBaseInfo(id: $0.id, name: $0.name, documentCount: 1, chunkCount: $0.chunkCount)
        }
    }

    private func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            guard let store = appState.knowledgeStore else {
                importProgress = "❌ 知识库未初始化"
                dismissProgressAfter(3)
                return
            }
            let embMgr = appState.embeddingManager
            isImportingFiles = true
            importProgress = "正在导入 \(urls.count) 个文件..."
            Task {
                var imported = 0
                var failed = 0
                for url in urls {
                    let filename = url.lastPathComponent
                    // Parse + DB write are blocking; run off the main thread so the
                    // UI (progress spinner) stays responsive.
                    let outcome = await Task.detached { () -> Result<Void, Error> in
                        do {
                            guard url.startAccessingSecurityScopedResource() else {
                                return .failure(KBError.importError("无法访问: \(filename)"))
                            }
                            defer { url.stopAccessingSecurityScopedResource() }
                            let (content, metadata) = try FileImporter.importFile(url: url)
                            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                return .failure(KBError.importError("文件为空: \(filename)"))
                            }
                            try store.addDocument(content: content, metadata: metadata)
                            return .success(())
                        } catch {
                            return .failure(error)
                        }
                    }.value

                    switch outcome {
                    case .success:
                        imported += 1
                        importProgress = "导入中: \(imported)/\(urls.count)"
                    case .failure(let error):
                        failed += 1
                        importProgress = "❌ \(filename): \(error.localizedDescription)"
                    }
                }

                // Backfill vector embeddings for newly added chunks (no-op on BM25 tier).
                if imported > 0, let embMgr = embMgr {
                    importProgress = "正在生成向量索引..."
                    _ = try? await embMgr.embedPendingChunks()
                }

                // Refresh KB info with cumulative totals from the store.
                if imported > 0 {
                    refreshKBList(store)
                }

                if failed == 0 {
                    importProgress = "✅ 导入完成: \(imported) 个文件"
                } else {
                    importProgress = "⚠️ 完成: \(imported) 成功, \(failed) 失败"
                }
                isImportingFiles = false
                dismissProgressAfter(5)
            }
        case .failure(let error):
            importProgress = "❌ 选择文件失败: \(error.localizedDescription)"
            dismissProgressAfter(5)
        }
    }

    /// Delete the documents at the given list offsets, then refresh.
    private func deleteKBs(_ offsets: IndexSet) {
        guard let store = appState.knowledgeStore else { return }
        let ids = offsets.map { nonEmptyFiles[$0].id }
        for id in ids {
            try? store.deleteKnowledgeBase(id: id)
        }
        refreshKBList(store)
    }

    private func dismissProgressAfter(_ seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            if !isImportingFiles { importProgress = "" }
        }
    }
}
