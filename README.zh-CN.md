<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/DavidLam-oss/otus@main/assets/logo.png" alt="Otus Logo" width="128" />
</p>

<h1 align="center">Otus</h1>

<p align="center">
  <strong>本地优先的 macOS 个人工作记忆与日终折腾日记引擎</strong><br>
  <em>白天后台静默记录你的研发轨迹，晚间自动生成可视化心流报告、可检索的个人 Context 与可直接成文的图文素材包。</em>
</p>

<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2013%2B-black?style=flat-square" alt="macOS 13+" />
  <img src="https://img.shields.io/badge/node-%3E%3D26-339933?style=flat-square&logo=node.js&logoColor=white" alt="Node.js 26+" />
  <img src="https://img.shields.io/badge/npm%20dependencies-0-3fb950?style=flat-square" alt="Zero npm deps" />
  <img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="MIT License" />
</p>

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/DavidLam-oss/otus@main/assets/screenshots/zh-overview.png" alt="Otus 个人折腾日记总览" width="100%" />
</p>

---

## Otus 能帮你做什么？

每天写代码、查报错、看文档、切工具，忙完一转眼就忘了自己具体踩了哪些坑；过两天想写复盘或教程，还得把流程重新走一遍补截图。

**Otus 静默常驻在 macOS 顶部菜单栏（零 Electron、0 外部 NPM 依赖）**，直接解决这 4 件事：

1. **自动生成「个人折腾日记」**  
   每天晚间 23:50（或次日开机自动补齐）产出可视化 HTML 报告：KPI 概览、**180 格绿阶心流矩阵**、时段专注节律、**彩色主题光谱**、主题深度记录与工作流洞察。
2. **随时搜得到（`otus search` / `otus show`）**  
   毫秒级全文检索历史会话、OCR 画面文本、浏览器访问、窗口标题、Git 提交与踩坑决策，同时返回上下文片段和对应的全屏截图路径。
3. **一键出写作素材包（`otus dossier`）**  
   按日期、主题或项目跨多天打包时间线、报错、Git Commit、参考链接、决策链与精选 PNG 配图——**导出副本自动模糊打码敏感密钥**，支持按窗口无损裁剪，本地原图永不改动。
4. **给 AI Agent 接上你的真实 Context（`otus mcp`）**  
   内置零依赖本地只读 MCP Server（stdio JSON-RPC 2.0），Claude、Cursor 或写作 Agent 可以直接向 Otus 取证，帮你回顾昨天做了什么、总结排坑笔记或起草图文教程。

---

## 效果一览

### 彩色主题光谱热力图
右上角一键在「专注度（绿）」和「主题光谱（彩）」之间切换，一眼看清全天时间是如何分布在各个项目与主题里的。

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/DavidLam-oss/otus@main/assets/screenshots/zh-themes-color.png" alt="Otus 彩色主题光谱热力图" width="100%" />
</p>

### 主题深度折腾记录 & 工作流洞察
只忠实陈述你当天**实际产出了什么**和**怎么用工具的**，不做「注意力被切碎」「需要强制休息」之类的评判式说教。

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/DavidLam-oss/otus@main/assets/screenshots/zh-insights.png" alt="Otus 主题深度记录与工作流洞察" width="100%" />
</p>

### 从日常折腾 → 个人 Context → 可直接成文
通过 `otus mcp`（或仓库内置的 `.agents/skills/otus-journal/` Skill），直接让 Agent 基于你的真实工作轨迹生成复盘和教程草稿。

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/DavidLam-oss/otus@main/assets/screenshots/zh-agent-workflow.png" alt="Otus Agent MCP 与图文素材包工作流" width="100%" />
</p>

---

## 快速开始 (macOS)

### 方式 1：下载预编译 DMG（推荐）

1. 前往 [GitHub Releases](https://github.com/DavidLam-oss/otus/releases) 下载最新的 `Otus-Installer.dmg`；
2. 将 `Otus.app` 拖入 `Applications`（应用程序）并启动，顶部菜单栏会出现夜枭图标；
3. 按系统提示在「系统设置 → 隐私与安全性」中开启 **屏幕录制** 与 **辅助功能** 权限。

> **关于 ad-hoc 签名：** 开源 Release 提供的 DMG 为 **ad-hoc 签名**（未购买苹果年费证书公证）。首次打开若提示「无法验证开发者」，在访达中 **按住 Control 键点按 `Otus.app` → 打开**，或执行：
> ```bash
> xattr -cr /Applications/Otus.app
> ```
> 如果你从源码本地构建且不想每次重编掉权限，可在 Keychain Access 创建一个名为 `Otus Local Dev` 的 10 年期自签名 `Code Signing` 证书，`scripts/build_app.sh` 会自动探测并统一签名。

### 方式 2：从源码构建

环境要求：**macOS 13+** 与 **Node.js >= 26**（依赖原生 `node:sqlite` 与 `--experimental-strip-types`）。

```bash
# 构建 /Applications/Otus.app（自动探测本机签名证书）
./scripts/build_app.sh

# 注册为 launchd 后台静默守护服务
./scripts/install.sh
```

---

## 常用命令

```bash
otus status                        # 查看守护进程状态与今日统计
otus report [today|yesterday|date] # 终端打印 Markdown 个人折腾日记
otus export [today|yesterday|date] # 生成并在浏览器打开 HTML 心流报告

otus search "ScreenCaptureKit"     # 基于 SQLite FTS5 trigram 全文检索
otus show <sessionId>              # 查看单会话完整证据链与截图
otus pin <snapshotId|sessionId>    # 永久锁定高价值配图（防降质防清理）
otus reindex                       # 幂等重建 FTS5 索引

otus dossier --topic "架构" --days 7 --export-imgs --crop-window
otus mcp                           # 启动本地只读 MCP Server (stdio)
```

---

## 配置 LLM（可选）

支持任意 OpenAI 兼容接口（本地 **Ollama**、**DeepSeek**、**OpenAI**、**SiliconFlow** 或本地网关）。未配置或离线时自动无缝回退本地启发式引擎，零报错。

```bash
# 示例 1：本地 100% 离线 Ollama
otus config set url http://127.0.0.1:11434/v1
otus config set key ollama
otus config set analysis qwen2.5:7b
otus config set report qwen2.5:14b

# 示例 2：DeepSeek
otus config set url https://api.deepseek.com/v1
otus config set key sk-your-key
otus config set analysis deepseek-chat
otus config set report deepseek-chat
```

环境变量（`OTUS_LLM_URL` / `OTUS_LLM_KEY` / `OTUS_ANALYSIS_MODEL` / `OTUS_REPORT_MODEL`）优先级高于 `~/.otus/config.json`。

---

## 接入 AI Agent（MCP & Skill）

在任意支持 stdio MCP 的客户端（Claude Desktop、Cursor 等）中加入：

```json
{
  "mcpServers": {
    "otus": {
      "command": "otus",
      "args": ["mcp"]
    }
  }
}
```

提供 5 个只读 / 轻标记工具：`otus_search`、`otus_get_day_overview`、`otus_get_session_evidence`、`otus_build_dossier`、`otus_pin_snapshot`。

也可以使用仓库内置的 Agent Skill（[`.agents/skills/otus-journal/`](.agents/skills/otus-journal/SKILL.md)），直接问 *“我今天干了些啥？”* 或 *“昨天调试某个报错怎么解决的？”*。

---

## 隐私与本地优先

- **100% 本地存储**：所有记录仅保存在 `~/.otus/data.db` 和 `~/.otus/snapshots/`，除你显式配置的 LLM 接口外零外发；
- **全链路自动脱敏**：API Key、Token、多行 PEM 私钥、数据库 URL 密码与 OAuth 查询参数在入库和送入 LLM 前全部自动遮蔽；
- **导出副本无损打码**：本地原图保持完整清晰便于回溯，`otus dossier --export-imgs` 仅在导出的 PNG 副本上模糊敏感框（打码失败时 fail-closed，绝不导出未打码图）；
- **开屏静默 & 笔记本友好**：锁屏/休眠完全静默；输入与画面均闲置时自动跳过冗余心跳；唤醒与插拔扩展屏自动缓冲并让首帧跳过 OCR，避免与 `WindowServer` 争抢资源。

---

<details>
<summary><strong>技术实现与架构细节（v2.0）</strong></summary>

<br>

| 层级 | 实现细节 |
| :--- | :--- |
| **运行时与存储** | Node.js 26+（`--experimental-strip-types`），原生 `node:sqlite`（WAL + `busy_timeout=5000`），**0 外部 NPM 依赖** |
| **统一原生捕获 (`OtusAgent.app`)** | 单一 Swift Bundle（`captureBackend: "agent"`）：`ScreenCaptureKit` 真 Retina 2x 抓拍、硬件 **HEIC** 编码、`8×5` 局部网格判重、内存直通 Apple Vision OCR（带归一化敏感坐标）、`AXTitle` / `AXDocument` / 按 `CGDirectDisplayID` 精确匹配的像素级 `window_bounds` |
| **确定性工程信号** | 会话闭合增量采集 `git_commit`（`%x1e` 分隔正确处理 merge commit，跨重启去重）与 `file_context`（排除浏览器 URL/OAuth） |
| **全文检索索引** | 原生 SQLite **FTS5 `trigram`** 统一索引会话、OCR、浏览器访问、窗口标题、Git 提交与 `memory_notes`（1–2 字自动回退转义 `LIKE`） |
| **分析与单一事实源** | 微会话分析（首尾锚定 + 峰值 OCR 采样）+ HAC 凝聚层次聚类（TF-IDF + MMR 去重）+ **`DayIR`（`schemaVersion=2`）** 统一报告口径 |
| **轮转与安全** | Soft-purge 永久保留 OCR 与元数据；`hot` 7d → `warm` 30d → `cold` 60d → 关键帧 90d（纯视觉跳变 `diffPct >= 0.50` 每会话限 5 帧）→ `pinned` 永久；10 GiB 上限 / 7.5 GiB 目标水位；自动清理 `>1h` 孤儿文件 |
| **导出打码器** | 原生 Swift CoreImage `otus-redact-image`（敏感框高斯模糊、可选 `window_bounds` 裁窗、HEIC→PNG、fail-closed） |

</details>

---

## 参与开发

```bash
# 类型检查（不写进 package.json 的 dependencies）
npm i --no-save --no-package-lock typescript@5 @types/node@22
npm run typecheck

# 数学自测（TF-IDF / 余弦 / HAC / MMR）
node --experimental-strip-types scripts/test-math.mjs

# 热更新 src/ 与 native/ 到 /Applications/Otus.app 并重启 daemon
./scripts/sync.sh
```

工程约束与提示词规范详见 [`AGENTS.md`](AGENTS.md)。

## License

MIT © David Lin
