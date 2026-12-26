<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/DavidLam-oss/otus@main/assets/logo.png" alt="Otus Logo" width="128" />
</p>

<h1 align="center">Otus</h1>

<p align="center">
  <strong>Local-first macOS work memory & daily developer journal</strong><br>
  <em>Silently records your day on-device, turns it into visual flow reports, searchable context, and ready-to-publish writing material.</em>
</p>

<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/platform-macOS%2013%2B-black?style=flat-square" alt="macOS 13+" />
  <img src="https://img.shields.io/badge/node-%3E%3D26-339933?style=flat-square&logo=node.js&logoColor=white" alt="Node.js 26+" />
  <img src="https://img.shields.io/badge/npm%20dependencies-0-3fb950?style=flat-square" alt="Zero npm deps" />
  <img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="MIT License" />
</p>

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/DavidLam-oss/otus@main/assets/screenshots/en-overview.png" alt="Otus Daily Developer Journal Overview" width="100%" />
</p>

---

## What Otus Does for You

You spend hours coding, debugging, researching, and switching tools. By the next day, half the context is gone—and when you want to write a postmortem or tutorial, you end up retracing your steps just to recover screenshots and notes.

**Otus runs quietly in your macOS menu bar with zero Electron and zero external npm dependencies**, and gives you four things:

1. **Daily Developer Journal (Automated at Night)**  
   A visual HTML report with KPI cards, a **180-slot green focus heatmap**, hourly focus rhythm, a **color-coded theme spectrum**, thematic deep dives, and workflow insights.
2. **Instant Recall (`otus search` / `otus show`)**  
   Sub-second full-text search across past sessions, OCR text, browser visits, window titles, git commits, and extracted decisions—returning both context snippets and the exact full-screen snapshot path.
3. **Writing Material Packs (`otus dossier`)**  
   Pull a timeline, errors, git commits, reference URLs, decisions, and curated PNG screenshots for any topic or project across days—with **automatic blur redaction** for detected API keys and optional lossless window cropping. Local originals are never modified.
4. **Personal Context for AI Agents (`otus mcp`)**  
   A zero-dependency, read-only local MCP server (stdio JSON-RPC 2.0) so Claude, Cursor, or your writing agent can query your real work history and draft accurate technical write-ups directly from evidence.

---

## Visual Tour

### Color-Coded Theme Spectrum
Switch the 180-slot matrix from focus intensity (green) to clustered themes (color) to see exactly how your day broke down across projects and tools.

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/DavidLam-oss/otus@main/assets/screenshots/en-themes-color.png" alt="Otus Color-Coded Theme Spectrum Heatmap" width="100%" />
</p>

### Thematic Deep Dive & Workflow Insights
Every evening, Otus synthesizes what you actually produced—along with observations about how you used your tools (no judgmental productivity scores).

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/DavidLam-oss/otus@main/assets/screenshots/en-insights.png" alt="Otus Thematic Deep Dive and Workflow Insights" width="100%" />
</p>

### From Raw Work → Personal Context → Publishable Draft
Connect Otus to your AI agent via `otus mcp` (or the built-in skill in `.agents/skills/otus-journal/`) to turn messy multi-day tinkering into structured drafts backed by real screenshots and commits.

<p align="center">
  <img src="https://cdn.jsdelivr.net/gh/DavidLam-oss/otus@main/assets/screenshots/en-agent-workflow.png" alt="Otus Agent MCP and Dossier Workflow" width="100%" />
</p>

---

## Quick Start (macOS)

### Option 1: Prebuilt DMG (Recommended)

1. Download the latest `Otus-Installer.dmg` from [GitHub Releases](https://github.com/DavidLam-oss/otus/releases).
2. Drag `Otus.app` into `Applications` and launch it—the owl icon appears in your menu bar.
3. Grant **Screen Recording** and **Accessibility** permissions when prompted in **System Settings → Privacy & Security**.

> **Note on ad-hoc signing:** Open-source release DMGs are **ad-hoc signed** (not notarized with a paid Apple Developer account). If macOS warns on first launch, **Control-click `Otus.app` → Open**, or run:
> ```bash
> xattr -cr /Applications/Otus.app
> ```
> Building from source for personal use? Create a self-signed `Code Signing` certificate named `Otus Local Dev` in Keychain Access—`scripts/build_app.sh` automatically detects it so rebuilds never drop macOS permissions.

### Option 2: Build from Source

Requirements: **macOS 13+** and **Node.js >= 26** (uses native `node:sqlite` and `--experimental-strip-types`).

```bash
# Build /Applications/Otus.app (auto-detects local signing cert if present)
./scripts/build_app.sh

# Install as a background launchd daemon
./scripts/install.sh
```

---

## Everyday Commands

```bash
otus status                        # Check daemon status & today's summary
otus report [today|yesterday|date] # Print Markdown daily journal in terminal
otus export [today|yesterday|date] # Render & open the HTML flow report

otus search "ScreenCaptureKit"     # Full-text recall via SQLite FTS5 trigram
otus show <sessionId>              # Inspect full evidence chain & screenshots
otus pin <snapshotId|sessionId>    # Lock high-value screenshots forever
otus reindex                       # Rebuild the FTS5 search index

otus dossier --topic "sync" --days 7 --export-imgs --crop-window
otus mcp                           # Start read-only local MCP server (stdio)
```

---

## Configure Your LLM (Optional)

Otus works with any OpenAI-compatible API (local **Ollama**, **DeepSeek**, **OpenAI**, **SiliconFlow**, or a local gateway). If no LLM is configured or reachable, it falls back gracefully to a local offline heuristic.

```bash
# Example: local 100% offline Ollama
otus config set url http://127.0.0.1:11434/v1
otus config set key ollama
otus config set analysis qwen2.5:7b
otus config set report qwen2.5:14b

# Example: DeepSeek
otus config set url https://api.deepseek.com/v1
otus config set key sk-your-key
otus config set analysis deepseek-chat
otus config set report deepseek-chat
```

Environment variables (`OTUS_LLM_URL`, `OTUS_LLM_KEY`, `OTUS_ANALYSIS_MODEL`, `OTUS_REPORT_MODEL`) override `~/.otus/config.json`.

---

## Connect to AI Agents (MCP & Skill)

Point any stdio MCP client (Claude Desktop, Cursor, etc.) at:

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

Exposed read-only / light-tag tools: `otus_search`, `otus_get_day_overview`, `otus_get_session_evidence`, `otus_build_dossier`, and `otus_pin_snapshot`.

You can also use the included Agent Skill at [`.agents/skills/otus-journal/`](.agents/skills/otus-journal/SKILL.md) to ask natural-language questions like *"What did I work on yesterday?"* or *"Summarize how I fixed that build error today."*

---

## Privacy & Local-First Design

- **100% local storage**: Everything lives in `~/.otus/data.db` and `~/.otus/snapshots/`. Nothing leaves your Mac except prompts sent to the LLM endpoint you explicitly configure.
- **Automatic redaction**: API keys, tokens, private keys (including multi-line PEM blocks), DB URL credentials, and OAuth query parameters are redacted before storage and before any LLM call.
- **Non-destructive export blurring**: Local originals remain unblurred for debugging; `otus dossier --export-imgs` blurs detected sensitive boxes only on exported PNG copies (fail-closed if the redactor fails).
- **Idle-silent & laptop-friendly**: Stops completely on lock/sleep, skips redundant heartbeats when both input and screen are idle, and pauses briefly on wake or external-display hot-plug to avoid competing with `WindowServer`.

---

<details>
<summary><strong>Under the Hood · Architecture & Engineering Details (v2.0)</strong></summary>

<br>

| Layer | Implementation |
| :--- | :--- |
| **Runtime & Storage** | Node.js 26+ (`--experimental-strip-types`), native `node:sqlite` (WAL + `busy_timeout=5000`), **0 external npm dependencies** |
| **Native Capture (`OtusAgent.app`)** | Unified Swift bundle (`captureBackend: "agent"`): `ScreenCaptureKit` Retina 2x physical-pixel capture, hardware **HEIC** encoding, `8×5` tiled diff, in-memory Apple Vision OCR with normalized bounding boxes, `AXTitle` / `AXDocument` / pixel-accurate `window_bounds` matched by `CGDirectDisplayID` |
| **Deterministic Signals** | `git_commit` watcher (runs on session close, `%x1e` delimiter handles merge commits cleanly, cross-restart dedup) and `file_context` (excludes browser/OAuth URLs) |
| **Search Index** | Native SQLite **FTS5 `trigram`** across sessions, OCR, browser visits, window titles, git commits, and `memory_notes` (auto-fallback to escaped `LIKE` for 1–2 char queries) |
| **Synthesis & IR** | Micro-session analysis with head/tail/peak OCR sampling + HAC agglomerative clustering (TF-IDF + MMR dedup) + unified **`DayIR` (`schemaVersion=2`)** single source of truth |
| **Retention & Safety** | Soft-purge preserves OCR & metadata forever; `hot` 7d → `warm` 30d → `cold` 60d → keyframe 90d (capped at max 5 visual jumps/session at `diffPct >= 0.50`) → `pinned` forever; 10 GiB hard cap with 7.5 GiB target watermark; automatic orphan `.heic`/`.tmp` cleanup |
| **Export Redactor** | Native Swift CoreImage `otus-redact-image` (Gaussian blur on `sensitive_boxes`, optional `window_bounds` crop, HEIC→PNG, fail-closed) |

</details>

---

## Development

```bash
# Typecheck (installs type deps temporarily without touching package.json)
npm i --no-save --no-package-lock typescript@5 @types/node@22
npm run typecheck

# Run math self-tests (TF-IDF, cosine, HAC, MMR)
node --experimental-strip-types scripts/test-math.mjs

# Hot-sync src/ & native/ to /Applications/Otus.app and restart daemon
./scripts/sync.sh
```

See [`AGENTS.md`](AGENTS.md) for engineering constraints, prompt guidelines, and asset rules.

## License

MIT © David Lin
