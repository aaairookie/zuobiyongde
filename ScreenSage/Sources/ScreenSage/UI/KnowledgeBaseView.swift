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
                                Text("\(kb.documentCount) 文档 · \(kb.chunkCount) 分块")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    .onDelete { _ in /* future: individual delete */ }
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

    private func importFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard !urls.isEmpty else { return }
            isImportingFiles = true
            importProgress = "正在导入 \(urls.count) 个文件..."
            Task {
                var imported = 0
                var failed = 0
                guard let store = appState.knowledgeStore else {
                    importProgress = "❌ 知识库未初始化"
                    isImportingFiles = false
                    dismissProgressAfter(3)
                    return
                }
                for url in urls {
                        let filename = url.lastPathComponent
                        do {
                            guard url.startAccessingSecurityScopedResource() else {
                                importProgress = "❌ 无法访问: \(filename)"
                                failed += 1
                                continue
                            }
                            defer { url.stopAccessingSecurityScopedResource() }
                            let (content, metadata) = try FileImporter.importFile(url: url)
                            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                importProgress = "⚠️ 文件为空: \(filename)"
                                failed += 1
                                continue
                            }
                            try store.addDocument(content: content, metadata: metadata)
                            imported += 1
                            importProgress = "导入中: \(imported)/\(urls.count)"
                        } catch {
                            importProgress = "❌ \(filename): \(error.localizedDescription)"
                            failed += 1
                        }
                    }
                    // Update KB info
                    if imported > 0 {
                        let totalChunks = (try? store.allChunksWithEmbeddings().count) ?? 0
                        let kb = KnowledgeBaseInfo(
                            id: "default", name: "默认知识库",
                            documentCount: imported, chunkCount: totalChunks
                        )
                        if let idx = appState.knowledgeBases.firstIndex(where: { $0.id == "default" }) {
                            appState.knowledgeBases[idx] = kb
                        } else {
                            appState.knowledgeBases.append(kb)
                        }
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

    private func dismissProgressAfter(_ seconds: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            if !isImportingFiles { importProgress = "" }
        }
    }
}
