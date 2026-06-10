# ScreenSage — 屏幕内容感知 + RAG 考试助手

## 1. 产品定义

**一句话：** 一款 macOS 菜单栏应用，可选定屏幕区域并持续监测内容变化，自动 OCR 提取文字，结合用户自建 RAG 知识库，通过多模型对话窗口给出答案。

**使用场景：** 网页/桌面客户端考试答题。用户在考卷区域画框，题目更新时自动识别、检索知识库、生成答案。支持追问。

**核心交互：**
- 菜单栏图标 → 点击画框选取监测区域
- 区域内容更新 → 自动 OCR → 拼接 RAG 检索结果 → 发给大模型 → 流式显示答案
- 多轮追问聊天窗口，随时切换模型、预设 prompt、管理知识库

**非目标（v1 不做）：**
- 全屏 OCR 归档/搜索
- 定时自动截屏（非考试场景）
- 插件系统
- 多显示器精细化支持（先做主屏）

---

## 2. 架构

```
菜单栏图标 🧠
    │
    ├── 选区管理器 (RegionSelector.swift)
    │   └── 全屏 overlay + 十字光标拖拽画框
    │
    ├── 区域监控器 (RegionMonitor.swift)
    │   └── 定时截屏 → 像素对比 → 变化时触发 OCR
    │
    ├── OCR 引擎 (OCREngine.swift)
    │   └── Apple Vision VNRecognizeTextRequest, .accurate, zh-Hans/zh-Hant/en
    │
    ├── RAG 管道 (KnowledgeBase.swift)
    │   ├── 文档摄入：PDF/MD/TXT/DOCX 拖拽导入
    │   ├── 分块器：滑动窗口 512 token / 128 重叠
    │   ├── 向量化：Apple NLEmbedding（macOS 15+ 内置）
    │   ├── 存储：SQLite（chunks + vectors + metadata）
    │   └── 检索：余弦相似度 top-k（k=5, 可配）
    │
    ├── LLM 路由器 (LLMRouter.swift)
    │   ├── Claude (Anthropic Messages API, streaming)
    │   ├── OpenAI (Chat Completions API, streaming)
    │   └── 自定义 API（兼容 OpenAI 格式的任意 endpoint）
    │
    ├── 模型配置 (ModelConfig.swift)
    │   └── API Key 持久化（macOS Keychain）
    │
    └── UI 层
        ├── ChatView.swift — 对话气泡 + 预设切换 + 模型选择 + 输入框
        ├── KnowledgeBaseView.swift — 拖拽导入 + 知识库列表
        └── SettingsView.swift — API Key 配置 + 预设 prompt 编辑
```

---

## 3. 组件规格

### 3.1 选区管理器

- 点击菜单栏「选区」或首次启动触发
- 全屏半透明 overlay，十字光标
- 拖拽画矩形框，实时显示选框坐标
- 确认后保存为归一化坐标（0–1，适配分辨率变化）
- 再次画框时覆盖旧选区
- 选区持久化：UserDefaults

### 3.2 区域监控器

- 检测间隔：**2 秒**（可配 1-10s）
- 截屏命令：`screencapture -R x,y,w,h -x /tmp/screensage_capture.png`
- 像素对比：对比当前截图与上一次截图的 PNG 二进制 SHA256
- 相同 → 跳过；不同 → 触发 OCR → RAG → LLM 管道
- 去抖动：连续变化时合并，2 秒内只触发一次

### 3.3 OCR 引擎

```swift
let request = VNRecognizeTextRequest()
request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en"]
request.recognitionLevel = .accurate
request.usesLanguageCorrection = true
```

- 输出：按阅读顺序排序的文本（从上到下、从左到右）
- 保留候选文本（topCandidates），当置信度 < 0.3 时标记
- OCR 耗时预估：1080p 区域 < 500ms

### 3.4 RAG 管道

**文档摄入支持：**
- PDF：PDFKit 提取文本
- Markdown/Text：原生读取
- DOCX：NSAttributedString 解析（macOS 内置）
- 拖拽文件到知识库窗口即可导入

**分块策略（语言感知）：**
- 导入时检测文档主要语言（NSLinguisticTagger）
- 中文/日文：768 tokens/块（~384 字），256 tokens 重叠
- 英文/其他：512 tokens/块（~384 词），128 tokens 重叠
- 语义边界优先：`\n\n`（段落）> `\n`（行）> `。！？.!?`（句末）> 自然断点
- 最小块长：100 tokens（短于此时合并到前一块）
- 每块带 metadata：源文件名、页码（PDF）、块序号、语言

**向量化（三级降级策略）：**

```swift
// Level 1: macOS 15+ NLEmbedding（本地、免费、最快）
if #available(macOS 15.0, *) {
    NLEmbedding.sentenceEmbedding(for: .english)
}
// Level 2: macOS < 15 + OpenAI API Key → text-embedding-3-small
else if let openAIKey = keychain.get("openai") {
    OpenAIEmbeddingAPI(key: openAIKey, model: "text-embedding-3-small")
}
// Level 3: 纯本地 BM25 关键词检索（无 embedding，仍可用）
else {
    BM25Retriever()  // TF-IDF based, no ML required
}
```

- 优先 NLEmbedding → OpenAI embeddings → BM25 关键词
- BM25 为最终兜底：无需 embedding、无需 GPU、macOS 10.15+ 即可运行
- 设置页显示当前使用的 embedding 层级
- **拆分结果：** macOS 最低版本降低为 **macOS 13.0 (Ventura)**，仅 NLEmbedding 最优路径需要 15.0

**存储：** SQLite 单文件
```sql
CREATE TABLE knowledge_bases (id TEXT PRIMARY KEY, name TEXT, created_at INTEGER);
CREATE TABLE chunks (id TEXT PRIMARY KEY, kb_id TEXT, content TEXT, 
    embedding BLOB, metadata JSON, created_at INTEGER);
CREATE INDEX idx_chunks_kb ON chunks(kb_id);
```

**检索：**
- Query = OCR 提取的完整文本
- Query 向量化 → 与知识库内所有 chunk 做余弦相似度
- 返回 top-k（默认 5），拼接为上下文
- 模板：
```
【参考资料】
{chunk_1} (来源: {filename}, 页码{p})
{chunk_2} ...
---
【当前屏幕内容】
{ocr_text}
---
【问题】
{user_question 或预设 prompt}
```

### 3.5 LLM 路由器

**约束：**
- 不预设任何 API Key，全部由用户配置
- 支持流式（SSE），逐字显示
- 请求超时 60s；首 token 超时 15s（超时自动重试）
- 错误时显示可读提示（非 raw error）

**容错策略：**
```
指数退避重试：1s → 2s → 4s（最多 3 次）
模型降级链：主模型 → 备用模型（用户可配置）→ 报错
熔断器：连续 5 次失败 → 冷却 30s → 显示「服务暂时不可用」
```

**延迟优化（目标 P95 < 4s 从变化到首 token）：**
- OCR 和 RAG 检索**并行执行**（均依赖截屏，但互不依赖）
- 延迟 = max(OCR, RAG) + LLM，而非 OCR + RAG + LLM
- 预估：max(500ms, 200ms) + 2s(首 token) ≈ **2.5s 首 token 到达**
- OCR 文本先返回也先发送，RAG 结果到达后作为追加消息注入
- 聊天窗口显示进度指示：`🔍 识别中... → 📚 检索中... → 🤖 思考中...`

**⚡ 快速模式（可选）：**
- 跳过 RAG 检索，直接屏幕文字 → LLM
- 适用场景：限时考试，题目简单，不需要参考资料

**Claude：**
```http
POST https://api.anthropic.com/v1/messages
Headers: x-api-key, anthropic-version: 2023-06-01
Body: { model, max_tokens: 4096, messages, stream: true }
```

**OpenAI / 兼容 API：**
```http
POST {base_url}/chat/completions
Headers: Authorization: Bearer {key}
Body: { model, messages, stream: true }
```

**模型配置数据结构：**
```swift
struct ModelConfig: Codable {
    let id: String
    let name: String          // 显示名称
    let provider: Provider    // .claude | .openai | .custom
    let apiKey: String        // 从 Keychain 读取
    let baseURL: String?      // provider == .custom 时使用
    let modelName: String     // API model id
}
```

**预设 prompt（3 个槽位，用户可编辑）：**
1. 解答模式：「请根据参考资料，详细解答这道题，给出答案和解题过程」
2. 提示模式：「请根据参考资料，只给出解题的关键思路和知识点，不要直接给答案」
3. 答案模式：「请根据参考资料，只给出最终答案，不需要解题过程」

---

## 4. 数据流

```
用户画框 → 保存选区坐标
    ↓
区域监控器 每 2s 截屏
    ↓
像素对比: 变化?
    ├── 否 → 等待下一轮
    └── 是 → ┬─ OCR 提取文字 ─────────┐
              └─ RAG 向量检索 ────────┐│
              (OCR 和 RAG 并行执行)    ││
              ↓                       ↓↓
         进度: 🔍 识别中... 📚 检索中...
              ↓
         OCR 文字先到达 → 先发送给 LLM
         RAG 结果到达 → 作为追加消息注入
              ↓
         LLM 流式返回（首 token 目标 < 4s）
              ↓
         聊天窗口逐字显示 → 用户可追问
```

**追问模式：** 用户手动输入问题时，携带当前「屏幕 OCR 文本 + RAG 检索结果」作为上下文。

**自动回答模式：** 使用当前选中的预设 prompt（默认「解答模式」），变化时自动发送。

**快速模式（⚡）：** 跳过 RAG，屏幕文字直送 LLM，首 token < 2.5s。
**追问模式：** 用户手动输入问题时，携带当前「屏幕 OCR 文本 + RAG 检索结果」作为上下文（不重新 OCR/检索，保持上下文稳定性）。

**更新时自动回答：** 使用当前选中的预设 prompt（默认「解答模式」），自动发送。

---

## 5. 错误处理

| 场景 | 处理 |
|---|---|
| OCR 无文字结果 | 聊天窗口显示「未识别到文字」，不调用 LLM |
| RAG 无知识库 | 跳过 RAG，直接用屏幕文字 + 问题发给 LLM |
| API Key 未配置 | 聊天窗口显示「请先配置 API Key」+ 跳转设置按钮 |
| API 调用失败 | 显示错误信息 + 重试按钮 |
| 网络断开 | 显示「网络不可用」+ 恢复后自动重试 |
| 截屏失败 | 显示「无法截取屏幕，请检查权限」+ 跳转系统设置 |
| 知识库向量化失败 | 显示具体错误 + 跳过该文件继续处理其余文件 |

---

## 6. macOS 权限

- **屏幕录制权限**（Screen Recording）：截屏必需，首次使用时系统弹窗授权
- **辅助功能权限**（Accessibility）：可选，用于更精确的选区边框
- **Keychain 访问**：存储 API Key

---

## 7. 文件清单（10 个 Swift 文件）

| 文件 | 行数估算 | 职责 |
|---|---|---|
| `ScreenSageApp.swift` | ~80 | 入口、菜单栏、窗口管理、全局状态 |
| `RegionSelector.swift` | ~120 | 全屏 overlay、十字光标、矩形选区 |
| `RegionMonitor.swift` | ~100 | 定时截屏、像素对比、变化触发 |
| `OCREngine.swift` | ~60 | Vision 框架 OCR 封装 |
| `KnowledgeBase.swift` | ~250 | 文档摄入、分块、向量化、存储、检索 |
| `LLMRouter.swift` | ~200 | 多模型路由、流式请求、错误处理 |
| `ModelConfig.swift` | ~80 | 模型配置 CRUD、Keychain 持久化 |
| `ChatView.swift` | ~250 | 对话气泡、流式显示、输入框、预设切换 |
| `KnowledgeBaseView.swift` | ~150 | 知识库列表、拖拽导入、管理 |
| `SettingsView.swift` | ~120 | API Key 设置、模型管理、预设编辑 |

**总计估算：~1400 行 Swift**

---

## 8. 技术约束

- 最低系统版本：macOS 13.0（Ventura）；NLEmbedding 最优路径需要 15.0；BM25 兜底 10.15+
- 开发语言：Swift 5.9+
- UI 框架：SwiftUI
- 构建工具：Xcode 16+ 或 `swift build`
- 零第三方依赖（全部使用 Apple 原生框架）
- 应用体积目标：< 10MB
- 内存占用目标：< 200MB（含知识库向量）

---

## 9. 测试策略

### 单元测试（XCTest，零依赖）

| 组件 | 测试内容 | 方式 |
|---|---|---|
| `OCREngine` | mock 截屏图片 → 验证文字提取结果 | 预制测试图片 + 预期文本 |
| `KnowledgeBase` | 分块逻辑（各语言 chunk size）、BM25 检索精度、余弦相似度计算 | 纯逻辑测试 |
| `LLMRouter` | 请求构建（header/body 正确性）、SSE 流解析（分片/断连/畸形数据） | Mock URLSession |
| `ModelConfig` | CRUD 操作、Keychain 读写、模型切换 | 内存 Keychain mock |

### 集成测试

| 管道 | 测试内容 |
|---|---|
| 截屏→OCR→RAG→LLM | 端到端 mock 管道，验证数据在各组件间正确传递 |
| 区域监控→变化检测 | 两张不同截屏 → 验证触发 OCR；两张相同 → 验证跳过 |

### 手动测试清单

```markdown
## 权限流程
- [ ] 首次启动 → 系统弹窗 Screen Recording 授权
- [ ] 拒绝权限 → 显示引导页面 + 跳转系统设置按钮
- [ ] 授权后 → 选区功能正常

## 选区交互
- [ ] 拖拽画框 → 实时显示选框 + 坐标
- [ ] 确认选区 → 保存到 UserDefaults，重启不丢失
- [ ] 重新画框 → 覆盖旧选区

## 监控 & OCR
- [ ] 区域内容变化 → 2s 内触发 OCR
- [ ] 区域无变化 → 不触发
- [ ] 中文/英文/混合内容 → 正确识别

## RAG
- [ ] 拖拽 PDF/MD/TXT 导入 → 显示处理进度
- [ ] 含知识库 → 答案引用来源
- [ ] 无知识库 → 仍然正常回答（仅基于屏幕内容）

## 对话
- [ ] 自动回答 → 流式逐字显示
- [ ] 追问 → 保持上下文
- [ ] 模型切换 → 下次请求生效
- [ ] 预设切换 → 下次自动回答使用新预设
```

---

## 10. 风险缓解措施（Pre-Mortem 结果）

> 2026-06-10 Deep Pre-Mortem 发现 5 Tigers + 2 Elephants，以下为已纳入方案的缓解措施：

| 风险 | 级别 | 缓解措施 | 状态 |
|---|---|---|---|
| T1: macOS 15 硬依赖 | HIGH | 三级 embedding 降级：NLEmbedding → OpenAI → BM25；最低系统降至 13.0 | ✅ 已缓解 |
| T2: 零测试策略 | HIGH | 新增 §9 测试策略：XCTest 单元测试 + 集成测试 + 手动清单 | ✅ 已缓解 |
| T3: 延迟 SLA 缺失 | HIGH | OCR/RAG 并行化 + 首 token SLA 目标 4s + 快速模式 + 进度指示 | ✅ 已缓解 |
| T4: API 无容错 | MEDIUM | 指数退避重试 + 模型降级链 + 熔断器 | ✅ 已缓解 |
| T5: 中文分块粗糙 | MEDIUM | 语言感知 chunk size（中文 768/256, 英文 512/128）+ 语义边界优先 | ✅ 已缓解 |
| E1: 考试作弊伦理 | HIGH | 接受风险。应用定位为「学习辅助」，用户自行负责使用场景 | ⚠️ 已标注 |
| E2: 反作弊检测 | MEDIUM | 接受风险。技术层面无法规避，文档中提示用户注意监考规则 | ⚠️ 已标注 |
