import readline from "node:readline";
import { ActivityStore } from "./store.ts";
import { DossierBuilder } from "./dossier.ts";
import { defaultConfig, getLocalDateKey } from "./config.ts";
import type { OtusConfig } from "./config.ts";

/**
 * 零依赖本地只读 MCP Server (JSON-RPC 2.0 over stdio)。
 * 严格遵循最小权限原则：仅提供检索、读取证据、生成素材包与轻标记(pin)，
 * 绝不暴露删库、改配置或执行命令接口。
 */

const TOOLS = [
  {
    name: "otus_search",
    description: "全文检索 Otus 本地工作记忆（SQLite FTS5 trigram），同时返回匹配会话上下文、URL 与全屏截图路径。",
    inputSchema: {
      type: "object",
      properties: {
        query: { type: "string", description: "检索关键词（中英文均可，3 字以上走 FTS5，1-2 字自动回退 LIKE）" },
        days: { type: "number", description: "可选：仅检索最近 N 天" },
        app: { type: "string", description: "可选：按应用名过滤" },
        project: { type: "string", description: "可选：按项目名过滤" },
        limit: { type: "number", description: "返回条数上限（默认 15）" }
      },
      required: ["query"]
    }
  },
  {
    name: "otus_get_day_overview",
    description: "获取指定日期的 DayIR 全局概览（主题列表、KPI 统计、时间线）。",
    inputSchema: {
      type: "object",
      properties: {
        dateKey: { type: "string", description: "日期 YYYY-MM-DD（省略则为今日）" }
      }
    }
  },
  {
    name: "otus_get_session_evidence",
    description: "钻取单个会话的完整一手证据链（窗口标题、浏览器访问、OCR 帧、memory_notes、全屏截图列表）。",
    inputSchema: {
      type: "object",
      properties: {
        sessionId: { type: "string", description: "会话 ID（如 sess_...）" },
        includeOcr: { type: "boolean", description: "是否返回 OCR 文本（默认 true）" }
      },
      required: ["sessionId"]
    }
  },
  {
    name: "otus_build_dossier",
    description: "按主题/项目/日期生成面向写作的图文素材包（含时间线、Git Commits、参考 URL、踩坑决策与精选全屏配图）。",
    inputSchema: {
      type: "object",
      properties: {
        dateKey: { type: "string", description: "日期 YYYY-MM-DD" },
        topic: { type: "string", description: "跨天主题关键词" },
        project: { type: "string", description: "项目 slug" },
        days: { type: "number", description: "时间范围天数（默认主题 7 天、日期 1 天）" },
        exportImages: { type: "boolean", description: "是否导出 PNG 发布版打码配图（默认 false）" },
        cropWindow: { type: "boolean", description: "是否额外按 window_bounds 导出裁窗图（默认 false）" }
      }
    }
  },
  {
    name: "otus_pin_snapshot",
    description: "锁定或解锁某张快照（或某会话关键帧），锁定后永久免受轮转降质与清理。",
    inputSchema: {
      type: "object",
      properties: {
        id: { type: "string", description: "snapshotId (snap_...) 或 sessionId (sess_...)" },
        pinned: { type: "boolean", description: "true 锁定，false 取消锁定" }
      },
      required: ["id", "pinned"]
    }
  }
];

function send(msg: Record<string, any>): void {
  process.stdout.write(JSON.stringify(msg) + "\n");
}

function toolResult(id: any, payload: any, isError = false): void {
  send({
    jsonrpc: "2.0",
    id,
    result: {
      content: [{ type: "text", text: typeof payload === "string" ? payload : JSON.stringify(payload, null, 2) }],
      isError
    }
  });
}

export function startMcpServer(store: ActivityStore, config: OtusConfig = defaultConfig): void {
  const dossier = new DossierBuilder(store, config);
  const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });

  rl.on("line", (line) => {
    const trimmed = line.trim();
    if (!trimmed) return;
    let req: any;
    try {
      req = JSON.parse(trimmed);
    } catch {
      return;
    }

    const { id, method, params } = req;

    try {
      if (method === "initialize") {
        send({
          jsonrpc: "2.0",
          id,
          result: {
            protocolVersion: "2024-11-05",
            capabilities: { tools: {} },
            serverInfo: { name: "otus-mcp", version: "2.0.0" }
          }
        });
        return;
      }

      if (method === "notifications/initialized") {
        return;
      }

      if (method === "ping") {
        send({ jsonrpc: "2.0", id, result: {} });
        return;
      }

      if (method === "tools/list") {
        send({ jsonrpc: "2.0", id, result: { tools: TOOLS } });
        return;
      }

      if (method === "tools/call") {
        const name = String(params?.name || "");
        const args = (params?.arguments || {}) as Record<string, any>;

        if (name === "otus_search") {
          const query = String(args.query || "").trim();
          const days = typeof args.days === "number" && args.days > 0 ? args.days : undefined;
          const since = days ? Date.now() - days * 86400_000 : undefined;
          const results = store.searchMemory({
            query,
            since,
            app: typeof args.app === "string" ? args.app : undefined,
            project: typeof args.project === "string" ? args.project : undefined,
            limit: typeof args.limit === "number" ? args.limit : 15
          });
          toolResult(id, { query, count: results.length, results });
          return;
        }

        if (name === "otus_get_day_overview") {
          const dateKey = typeof args.dateKey === "string" && /^\d{4}-\d{2}-\d{2}$/.test(args.dateKey)
            ? args.dateKey
            : getLocalDateKey();
          const summary = store.getSummary("daily", dateKey);
          if (!summary) {
            toolResult(id, { dateKey, exists: false, message: "该日期暂无已生成报告" });
            return;
          }
          toolResult(id, {
            dateKey,
            exists: true,
            isPartial: summary.isPartial,
            dayIr: summary.stats?.dayIr || null,
            stats: summary.stats?.reportStats || null,
            insights: summary.stats?.insights || []
          });
          return;
        }

        if (name === "otus_get_session_evidence") {
          const sessionId = String(args.sessionId || "").trim();
          const ev = store.getSessionEvidence(sessionId);
          if (!ev) {
            toolResult(id, `未找到会话: ${sessionId}`, true);
            return;
          }
          const includeOcr = args.includeOcr !== false;
          toolResult(id, {
            ...ev,
            ocrFrames: includeOcr
              ? ev.ocrFrames.slice(0, 20).map((o) => ({
                  snapshotId: o.snapshotId,
                  charCount: o.charCount,
                  text: o.text.slice(0, 1200)
                }))
              : []
          });
          return;
        }

        if (name === "otus_build_dossier") {
          const res = dossier.build({
            dateKey: typeof args.dateKey === "string" ? args.dateKey : undefined,
            topic: typeof args.topic === "string" ? args.topic : undefined,
            project: typeof args.project === "string" ? args.project : undefined,
            days: typeof args.days === "number" ? args.days : undefined,
            exportImages: !!args.exportImages,
            cropWindow: !!args.cropWindow
          });
          toolResult(id, {
            outputDir: res.outputDir,
            markdownPath: res.markdownPath,
            jsonPath: res.jsonPath,
            sessionCount: res.sessionCount,
            totalMinutes: res.totalMinutes,
            imageCount: res.images.length,
            markdown: res.markdown
          });
          return;
        }

        if (name === "otus_pin_snapshot") {
          const targetId = String(args.id || "").trim();
          const pinned = !!args.pinned;
          if (targetId.startsWith("sess_")) {
            const count = store.setSessionKeyframesPinned(targetId, pinned);
            toolResult(id, { id: targetId, pinned, count });
          } else {
            const ok = store.setSnapshotPinned(targetId, pinned);
            toolResult(id, { id: targetId, pinned, ok }, !ok);
          }
          return;
        }

        toolResult(id, `未知工具: ${name}`, true);
        return;
      }

      if (id !== undefined) {
        send({
          jsonrpc: "2.0",
          id,
          error: { code: -32601, message: `Method not found: ${method}` }
        });
      }
    } catch (err: any) {
      if (id !== undefined) {
        send({
          jsonrpc: "2.0",
          id,
          error: { code: -32603, message: String(err?.message || err) }
        });
      }
    }
  });
}
