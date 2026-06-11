import SwiftUI
import UniformTypeIdentifiers

struct KnowledgeBaseView: View {
    @Environment(AppState.self) private var appState
    @State private var isImporting = false
    @State private var importProgress = ""
    @State private var store: KnowledgeStore?
    @State private var embeddingManager: EmbeddingManager?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("知识库")
                    .font(.headline)
                Spacer()
                Button(action: { isImporting = true }) {
                    Label("导入文件", systemImage: "plus")
                }
            }
            .padding()

            Divider()

            if appState.knowledgeBases.isEmpty {
                VStack(spacing: 16) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 40))
                        .foregroundColor(.secondary)
                    Text("还没有知识库")
                        .font(.title3)
                    Text("拖拽 PDF、Markdown、TXT 或 DOCX 文件到此处")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(appState.knowledgeBases) { kb in
                        HStack {
                            Image(systemName: "doc.text")
                            VStack(alignment: .leading) {
                                Text(kb.name).font(.body)
                                Text("\(kb.documentCount) 文档 · \(kb.chunkCount) 分块")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    .onDelete { indices in
                        appState.knowledgeBases.remove(atOffsets: indices)
                    }
                }
            }

            if !importProgress.isEmpty {
                HStack {
                    ProgressView().scaleEffect(0.6)
                    Text(importProgress).font(.caption)
                }
                .padding(8)
            }
        }
        .frame(minWidth: 300, minHeight: 300)
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: [.pdf, .plainText, .data],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                importFiles(urls)
            case .failure(let error):
                importProgress = "导入失败: \(error.localizedDescription)"
            }
        }
    }

    private func importFiles(_ urls: [URL]) {
        Task {
            do {
                if store == nil {
                    let docsPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
                    let dbPath = docsPath.appendingPathComponent("screensage_kb.sqlite").path
                    store = try KnowledgeStore(path: dbPath)
                    embeddingManager = EmbeddingManager(store: store!)
                }
                for url in urls {
                    importProgress = "正在导入: \(url.lastPathComponent)"
                    let (content, metadata) = try FileImporter.importFile(url: url)
                    try store!.addDocument(content: content, metadata: metadata)
                }
                let kb = KnowledgeBaseInfo(
                    id: "default", name: "默认知识库",
                    documentCount: urls.count, chunkCount: 0
                )
                if !appState.knowledgeBases.contains(where: { $0.id == "default" }) {
                    appState.knowledgeBases.append(kb)
                }
                importProgress = "导入完成: \(urls.count) 个文件"
            } catch {
                importProgress = "导入失败: \(error.localizedDescription)"
            }
        }
    }
}
