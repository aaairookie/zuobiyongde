<div align="center">

# 🧠 ScreenSage

**框选屏幕 → 自动识别文字 → 检索你的知识库 → 大模型流式作答**

一款常驻菜单栏的 macOS 智能阅读 / 答题助手。选中屏幕上的任意区域，它就能自动 OCR 出文字，结合你导入的资料（PDF / Word / Markdown / TXT）做检索增强（RAG），再调用大模型给出有理有据的回答。

[![CI](https://github.com/aaairookie/ScreenSage/actions/workflows/ci.yml/badge.svg)](https://github.com/aaairookie/ScreenSage/actions/workflows/ci.yml)
![Platform](https://img.shields.io/badge/macOS-14.0%2B-blue)
![Swift](https://img.shields.io/badge/Swift-6.0-orange)
![Dependencies](https://img.shields.io/badge/第三方依赖-0-brightgreen)
![License](https://img.shields.io/badge/License-MIT-lightgrey)

</div>

---

## ✨ 这是什么

ScreenSage 把「**看屏幕 → 提问 → 查资料 → 回答**」这条链路完全自动化，全程不用手动复制粘贴：

1. 你框选一块屏幕区域（一道题、一段文档、一张图里的文字……）。
2. 应用每隔几秒自动截取该区域，内容一变就用本机 OCR 识别出文字。
3. 识别结果作为问题，先在你导入的**个人知识库**里做混合检索，找出最相关的资料片段。
4. 把「问题 + 命中的资料」一起交给你配置的大模型，**流式**输出答案，并标注答案依据了哪几条资料。

整个识别与检索过程都在本机完成，**零第三方依赖**，只有最终提问会发送到你自己配置的大模型服务。

> 适用场景：边读文档边问答、对着自己的资料库做知识问答、辅助学习与复习、长文阅读理解、把截图里的文字快速转成可检索的提问。

---

## 🎯 核心特性

| 能力 | 说明 |
| --- | --- |
| 🖱️ **屏幕区域监控** | 拖拽框选任意区域，支持多显示器；可设 1–10 秒轮询间隔，内容变化才触发识别 |
| 🔤 **本机 OCR** | 基于 Apple Vision 框架，支持简体中文、繁体中文、英文混排，按阅读顺序还原文字 |
| 📚 **个人知识库** | 导入 PDF / DOCX / Markdown / TXT，自动分块入库，可多文档管理、按单个文档限定检索范围 |
| 🔍 **混合检索（RAG）** | BM25 关键词检索（针对中文做了一元 + 二元分词）打底；配置向量 Embedding 后启用语义检索，用 RRF 融合两路排序 |
| 🧩 **查询扩写** | 用大模型把问题扩写成同义词 / 近义表述，弥补「问法」与「资料用词」之间的差距 |
| 🤖 **多模型路由** | 内置 Claude、OpenAI、以及任意 OpenAI 兼容服务（DeepSeek、SiliconFlow、本地 Ollama 等），流式输出 |
| 🛡️ **稳定性** | 内置重试 + 熔断器（Circuit Breaker），网络抖动时自动退避，连续失败时快速失败 |
| 🎚️ **两种答题模式** | 「仅知识库」严格依据资料、查不到就明说不编造；「知识库 + 补充」优先资料、不足时用模型自身知识并标注来源 |
| 💬 **连续对话 / 单题模式** | 可开启多轮上下文（追问「第二问呢」），也可每题独立互不干扰 |
| 🪟 **半透明悬浮窗** | 对话窗口悬浮置顶且半透明，能透出底下的内容，方便边看边问 |
| 🔐 **密钥安全** | 所有 API Key 存入系统 Keychain，不落明文配置文件 |

---

## 🏗️ 技术架构

```
┌─────────────┐   截图    ┌─────────────┐   文字   ┌──────────────────┐
│ RegionMonitor│ ───────> │  OCREngine   │ ──────> │  RAG 检索流水线    │
│ 屏幕区域轮询  │  变化检测  │ Vision OCR   │         │ 扩写→BM25+向量→RRF │
└─────────────┘           └─────────────┘         └────────┬─────────┘
                                                            │ 问题 + 命中资料
                                                            v
                          ┌─────────────┐   流式 token  ┌──────────────┐
                          │  对话窗口 UI  │ <─────────── │  LLMRouter    │
                          │ 半透明悬浮    │              │ 重试 + 熔断    │
                          └─────────────┘              └──────────────┘
```

- **语言 / 框架**：Swift 6.0、SwiftUI `MenuBarExtra`、AppKit、Vision、PDFKit、NaturalLanguage
- **存储**：SQLite（C API，串行队列保证线程安全），知识库落盘在 `~/Documents/screensage_kb.sqlite`
- **检索**：BM25（k1=1.5, b=0.75）+ 可选余弦相似度向量检索，RRF（k=60）融合；带相关性下限过滤闲聊噪声
- **依赖**：**0 个第三方库**，全部基于系统框架

---

## 📦 安装与构建

### 环境要求

- macOS 14.0 (Sonoma) 及以上
- Xcode 16 或 Xcode Command Line Tools（提供 Swift 6.0+）

### 一键构建并打包成 App

```bash
git clone https://github.com/aaairookie/ScreenSage.git
cd ScreenSage/ScreenSage

# 构建 + 组装 ScreenSage.app + 代码签名（release 优化构建）
./build-app.sh release
```

构建完成后：

```bash
open ScreenSage.app    # 或在 Finder 里双击
```

> **为什么要打包成 .app？** macOS 的屏幕录制权限（TCC）按「App Bundle ID + 签名」授予，裸的命令行可执行文件既拿不到稳定权限、也抢不到键盘焦点。打包并签名后这两个问题都解决了。

### 建议：先建一个稳定的自签名证书（可选但强烈推荐）

```bash
./setup-cert.sh        # 只需运行一次
```

不做这步也能用（脚本会退回 ad-hoc 签名），但**每次重新构建后屏幕录制权限会失效、需要重新授权**。建了自签名证书后授权一次即可长期生效。

---

## 🚀 快速上手（5 步）

#### 1. 首次启动，授予屏幕录制权限

第一次运行会弹出权限请求。前往
**系统设置 → 隐私与安全性 → 屏幕录制 → 打开 ScreenSage**，然后重启应用。

#### 2. 配置大模型与 API Key

点菜单栏 🧠 图标 → **打开对话** → 右上角 **配置** 面板：

- 在「模型」里选一个模型（内置 DeepSeek V3/R1、Claude Sonnet、GPT-4o）。
- 在「API Key」里填入**当前所选模型对应的** Key（面板只显示当前模型需要的那一个，避免填错位）。
  - DeepSeek / 其它兼容服务：填 Key + Base URL（如 `https://api.deepseek.com/v1`）
  - Claude：填 Claude Key
  - OpenAI：填 OpenAI Key

#### 3.（可选）导入你的知识库

菜单栏 → **知识库** → **导入文件**，选择 PDF / DOCX / Markdown / TXT。
导入后自动分块入库，之后的提问会优先从这些资料里找答案。

#### 4. 框选屏幕区域

菜单栏 → **🎯 选取区域**，在屏幕上拖拽出要识别的范围。

#### 5. 开始监控 / 提问

- **自动**：菜单栏 → **▶️ 开始监控**。区域内容变化时自动 OCR；在配置里把「提交方式」设为「自动提交」，内容稳定后会自动发问。
- **手动**：识别出的文字会填进对话框，你确认后点发送。
- 也可以直接在对话框里打字提问，把它当普通的知识库问答助手用。

---

## ⚙️ 配置项详解

所有配置都在对话窗口右上角的 **配置** 面板里：

| 配置 | 选项 | 说明 |
| --- | --- | --- |
| **答题模式** | 仅知识库 / 知识库+补充 | 严格只用资料 vs. 资料不足时用模型知识补充并标注 |
| **对话模式** | 单题 / 连续对话 | 连续对话会带最近几轮上下文，可追问 |
| **知识库范围** | 全部 / 指定文档 | 多个文档时可只在某一个里检索（导入 ≥2 个才出现） |
| **提交方式** | 手动 / 自动 | 自动模式下，内容稳定 N 秒后自动发问（N 可调 1–15s） |
| **模型** | 下拉选择 | 切换当前使用的大模型 |
| **预设 Prompt** | 解答 / 提示 / 答案模式 | 控制回答风格：给完整过程 / 只给思路 / 只给结论；可自定义 |
| **检索数量 topK** | 1–20 | 每次召回多少条资料片段 |
| **检测间隔** | 1–10 秒 | 屏幕区域多久轮询一次 |
| **向量检索** | 可选 | 填入 Embedding 服务即启用语义检索，留空则用关键词+扩写 |

### 启用语义（向量）检索

默认用 BM25 关键词检索 + 查询扩写，**无需额外配置**，对中文效果已经不错。
若想要「懂同义词」的语义检索，在配置面板「向量检索」里填：

- **Embedding API Key**：如 SiliconFlow 的 Key
- **Base URL**：如 `https://api.siliconflow.cn/v1`
- **模型**：如 `BAAI/bge-large-zh-v1.5`（中文友好）

填好后**重启应用**生效，系统会自动为已入库的内容生成向量索引，检索时与关键词结果用 RRF 融合。

---

## 🧩 项目结构

```
ScreenSage/                            # 仓库根
├── ScreenSage/                        # SwiftPM 包
│   ├── Sources/ScreenSage/
│   │   ├── ScreenSageApp.swift        # 入口 + 菜单栏 + 流水线编排
│   │   ├── Models/ModelConfig.swift   # AppState、模型/预设配置、Keychain
│   │   ├── Engines/
│   │   │   ├── RegionMonitor.swift     # 屏幕区域轮询 + 变化检测
│   │   │   ├── OCREngine.swift         # Vision OCR
│   │   │   ├── KnowledgeBase.swift     # 分块 / BM25 / 向量 / SQLite / 导入
│   │   │   └── LLMRouter.swift         # 多模型路由 / 流式 / 重试 / 熔断
│   │   └── UI/
│   │       ├── ChatView.swift          # 对话窗口 + 配置面板
│   │       ├── KnowledgeBaseView.swift # 知识库管理
│   │       ├── SettingsView.swift      # 设置
│   │       └── RegionSelector.swift    # 框选浮层
│   ├── Tests/ScreenSageTests/          # 单元 / 集成测试
│   ├── build-app.sh                    # 构建 + 打包 + 签名
│   └── setup-cert.sh                   # 创建稳定自签名证书
└── .github/workflows/ci.yml            # GitHub Actions CI
```

---

## 🧪 测试

```bash
cd ScreenSage
swift test -Xswiftc -Xfrontend -Xswiftc -disable-round-trip-debug-types
```

覆盖：中英文分块、BM25 检索与相关性下限、SSE 流式解析（OpenAI / Anthropic 两种格式）、重试与熔断、模型配置编解码、OCR 错误路径等。CI 在每次推送 `main` 时自动跑构建 + 测试。

---

## 🔒 隐私说明

- **本机完成**：屏幕截取、OCR 识别、知识库检索全部在你的电脑上进行。
- **会离开设备的**：最终的「提问 + 命中的资料片段」会发送到**你自己配置的**大模型服务（如 DeepSeek、Claude、OpenAI）以生成回答。
- **密钥**：所有 API Key 存储在 macOS Keychain，不写入明文文件。
- 请勿在涉及敏感、机密或受保护信息的场景中使用。是否将内容发送给第三方大模型服务，由你的配置决定。

---

## 📌 使用须知

ScreenSage 是一个**通用的屏幕识别 + 知识库问答工具**，适合用于学习、复习、文档阅读理解、个人资料检索等场景。请在合法合规、且符合相关平台/机构规定的前提下使用；对于任何考试、测评等场景，请遵守对应的规则与诚信要求。工具本身不对使用方式负责。

---

## 🛠️ 技术亮点（给工程师看的）

- **零依赖**：完全基于系统框架，没有任何 SPM / CocoaPods 第三方包，构建快、攻击面小。
- **中文 BM25**：针对中文「无空格分词」问题，采用一元 + 二元混合分词；并设相关性下限，过滤掉「你好」之类闲聊误命中知识库的噪声。
- **两路融合检索**：BM25（精确词匹配）与向量（语义相似）用 Reciprocal Rank Fusion 融合，排名互补，不依赖两边分数量纲一致。
- **优雅降级**：没配 Embedding → 退回 BM25；向量化失败 / Key 失效 → 退回关键词；查询扩写失败 → 用原始问题。每一层都有兜底。
- **流式 + 韧性**：SSE 增量渲染；重试用指数退避，熔断器在连续失败时快速失败、冷却后自动恢复。
- **MenuBarExtra 焦点处理**：`.accessory` 与 `.regular` 激活策略动态切换，解决菜单栏应用窗口拿不到键盘焦点、文本框无法输入的经典问题。

---

## 📄 License

[MIT](LICENSE) © 2026 ScreenSage

---

<div align="center">
用 Swift 与 SwiftUI 构建 · 零第三方依赖 · 纯本地 OCR 与检索
</div>



