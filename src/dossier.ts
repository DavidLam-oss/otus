import fs from "node:fs";
import path from "node:path";
import { execFileSync } from "node:child_process";
import { ActivityStore } from "./store.ts";
import type { ActivitySession, ActivitySnapshot, MemoryNote } from "./store.ts";
import { defaultConfig, getLocalDateKey, isUserApp } from "./config.ts";
import type { OtusConfig } from "./config.ts";

export interface DossierOptions {
  dateKey?: string;
  topic?: string;
  project?: string;
  days?: number;
  exportImages?: boolean;
  cropWindow?: boolean;
  maxImages?: number;
  outDir?: string;
}

export interface DossierImageEntry {
  snapshotId: string;
  sessionId: string;
  timestamp: number;
  timeStr: string;
  windowTitle: string | null;
  appName: string | null;
  isKeyframe: boolean;
  pinned: boolean;
  sourcePath: string;
  exportedPath: string | null;
  croppedPath: string | null;
  redactedBoxCount: number;
  exportSkippedReason?: string;
}

export interface DossierResult {
  slug: string;
  title: string;
  outputDir: string;
  markdownPath: string;
  jsonPath: string;
  sessionCount: number;
  totalMinutes: number;
  dateRange: { from: string; to: string };
  gitCommits: Array<{ timestamp: number; repo: string; branch: string; hash: string; subject: string; files: string }>;
  references: Array<{ url: string; title: string; visits: number }>;
  notes: MemoryNote[];
  images: DossierImageEntry[];
  markdown: string;
}

/**
 * 图文写作素材包生成器（Phase 3）：
 * 从原始事实层（sessions / events / memory_notes / OCR / full-screen snapshots）
 * 直接装配「写文章拿来即用」的一手素材包，保留完整全屏截图与可选导出打码/裁窗版。
 */
export class DossierBuilder {
  private store: ActivityStore;
  private config: OtusConfig;

  constructor(store: ActivityStore, config: Partial<OtusConfig> = {}) {
    this.store = store;
    this.config = { ...defaultConfig, ...config };
  }

  public build(opts: DossierOptions = {}): DossierResult {
    const now = new Date();
    const todayKey = getLocalDateKey(now);
    const days = Math.max(1, opts.days ?? (opts.topic || opts.project ? 7 : 1));

    let since: number;
    let until: number;
    let fromKey: string;
    let toKey: string;

    if (opts.dateKey && !opts.topic && !opts.project) {
      const [y, m, d] = opts.dateKey.split("-").map(Number);
      since = new Date(y, m - 1, d, 0, 0, 0, 0).getTime();
      until = new Date(y, m - 1, d + 1, 0, 0, 0, 0).getTime();
      fromKey = opts.dateKey;
      toKey = opts.dateKey;
    } else {
      const startDate = new Date(now.getFullYear(), now.getMonth(), now.getDate() - (days - 1), 0, 0, 0, 0);
      since = startDate.getTime();
      until = Date.now() + 60_000;
      fromKey = getLocalDateKey(startDate);
      toKey = todayKey;
    }

    // 1. 收集候选会话
    let sessions: ActivitySession[] = [];
    if (opts.topic) {
      const hits = this.store.searchMemory({ query: opts.topic, since, until, project: opts.project, limit: 100 });
      const ids = new Set(hits.map((h) => h.sessionId));
      sessions = [...ids]
        .map((id) => this.store.getSession(id))
        .filter((s): s is ActivitySession => !!s && s.analysisStatus === "analyzed" && isUserApp(s.appNames[0] || ""))
        .sort((a, b) => a.startedAt - b.startedAt);
    } else {
      sessions = this.store
        .listSessions({ since, until, analysisStatus: "analyzed", limit: 2000 })
        .filter((s) => {
          if (opts.project && (s.project || "").toLowerCase() !== opts.project.toLowerCase()) return false;
          const app = s.appNames[0] || "";
          return isUserApp(app);
        })
        .sort((a, b) => a.startedAt - b.startedAt);
    }

    const label = opts.topic || opts.project || fromKey;
    const slug = `${label.toLowerCase().replace(/[^a-z0-9\u4e00-\u9fff_-]/g, "_").replace(/_+/g, "_").replace(/^_|_$/g, "") || "dossier"}_${toKey}`;
    const outputDir = opts.outDir || path.join(this.config.outputDir, "dossiers", slug);
    const imagesDir = path.join(outputDir, "images");
    fs.mkdirSync(outputDir, { recursive: true });
    if (opts.exportImages) fs.mkdirSync(imagesDir, { recursive: true });

    // 2. 聚合一手证据：Git Commits / URL / Memory Notes / 候选全屏截图
    const gitCommits: DossierResult["gitCommits"] = [];
    const seenCommits = new Set<string>();
    const refMap = new Map<string, { url: string; title: string; visits: number }>();
    const notes: MemoryNote[] = [];
    const seenNotes = new Set<string>();
    const candidateSnaps: Array<{ snap: ActivitySnapshot; sess: ActivitySession }> = [];

    let totalMs = 0;
    for (const sess of sessions) {
      totalMs += sess.durationMs || (sess.endedAt ? sess.endedAt - sess.startedAt : 0);
      const ev = this.store.getSessionEvidence(sess.id);
      if (!ev) continue;

      const rawEvents = this.store.listEvents(sess.id, 1000);
      for (const e of rawEvents) {
        if (e.kind === "git_commit" && e.data?.hash) {
          const key = `${e.data.repo || ""}:${e.data.hash}`;
          if (!seenCommits.has(key)) {
            seenCommits.add(key);
            gitCommits.push({
              timestamp: e.timestamp,
              repo: String(e.data.repo || ""),
              branch: String(e.data.branch || ""),
              hash: String(e.data.hash || ""),
              subject: String(e.data.subject || ""),
              files: String(e.data.files || "")
            });
          }
        }
      }

      for (const b of ev.browserVisits) {
        const cur = refMap.get(b.url) || { url: b.url, title: b.title || b.url, visits: 0 };
        cur.visits++;
        refMap.set(b.url, cur);
      }

      for (const n of ev.memoryNotes) {
        const dk = `${n.kind}:${n.content}`;
        if (!seenNotes.has(dk)) {
          seenNotes.add(dk);
          notes.push(n);
        }
      }

      const liveSnaps = ev.snapshots.filter((sn) => sn.storageTier !== "purged" && sn.filePath && fs.existsSync(sn.filePath));
      for (const sn of liveSnaps) {
        candidateSnaps.push({ snap: sn, sess });
      }
    }

    gitCommits.sort((a, b) => a.timestamp - b.timestamp);
    // 按访问频次降序（当前 browser_visit 未记录单页停留秒数，以去重访问次数近似关注度）
    const references = [...refMap.values()].sort((a, b) => b.visits - a.visits).slice(0, 30);

    // 3. 精选全屏截图（pinned 优先 → is_keyframe → diffPct 高；相邻间隔 ≥ 60s）
    const maxImages = Math.max(1, Math.min(opts.maxImages ?? 15, 50));
    const scored = [...candidateSnaps].sort((a, b) => {
      if (a.snap.pinned !== b.snap.pinned) return a.snap.pinned ? -1 : 1;
      if (a.snap.isKeyframe !== b.snap.isKeyframe) return a.snap.isKeyframe ? -1 : 1;
      return (b.snap.diffPct ?? 0) - (a.snap.diffPct ?? 0);
    });

    const picked: Array<{ snap: ActivitySnapshot; sess: ActivitySession }> = [];
    for (const item of scored) {
      if (picked.length >= maxImages) break;
      const tooClose = !item.snap.pinned && picked.some((p) => Math.abs(p.snap.timestamp - item.snap.timestamp) < 60_000);
      if (tooClose) continue;
      picked.push(item);
    }
    picked.sort((a, b) => a.snap.timestamp - b.snap.timestamp);

    const redactBin = path.join(this.config.binDir, "otus-redact-image");
    const images: DossierImageEntry[] = [];
    for (let i = 0; i < picked.length; i++) {
      const { snap, sess } = picked[i];
      const dt = new Date(snap.timestamp);
      const hhmm = `${String(dt.getHours()).padStart(2, "0")}${String(dt.getMinutes()).padStart(2, "0")}`;
      const timeStr = `${getLocalDateKey(dt)} ${String(dt.getHours()).padStart(2, "0")}:${String(dt.getMinutes()).padStart(2, "0")}`;
      const idxStr = String(i + 1).padStart(2, "0");
      const boxes = snap.sensitiveBoxes || [];

      let exportedPath: string | null = null;
      let croppedPath: string | null = null;
      let redactedBoxCount = 0;
      let exportSkippedReason: string | undefined;

      if (opts.exportImages) {
        const fullOut = path.join(imagesDir, `${idxStr}_${hhmm}_full.png`);
        const fullRes = this.exportProcessedImage(redactBin, snap.filePath, fullOut, boxes, null);
        if (fullRes.ok) {
          exportedPath = fullOut;
          redactedBoxCount = fullRes.redacted ? boxes.length : 0;
          if (opts.cropWindow && snap.windowBounds && snap.windowBounds.w > 0 && snap.windowBounds.h > 0) {
            const cropOut = path.join(imagesDir, `${idxStr}_${hhmm}_window.png`);
            const cropRes = this.exportProcessedImage(redactBin, snap.filePath, cropOut, boxes, snap.windowBounds);
            if (cropRes.ok) croppedPath = cropOut;
          }
        } else {
          exportSkippedReason = fullRes.error || "打码导出失败";
          console.warn(`[DossierBuilder] 跳过快照 ${snap.id} 导出（fail-closed）：${exportSkippedReason}`);
        }
      }

      images.push({
        snapshotId: snap.id,
        sessionId: sess.id,
        timestamp: snap.timestamp,
        timeStr,
        windowTitle: snap.windowTitle,
        appName: snap.appName,
        isKeyframe: snap.isKeyframe,
        pinned: snap.pinned,
        sourcePath: snap.filePath,
        exportedPath,
        croppedPath,
        redactedBoxCount,
        exportSkippedReason
      });
    }

    // 4. 渲染结构化 Markdown 素材包
    const totalMinutes = Math.round(totalMs / 60000);
    const title = opts.topic
      ? `主题写作素材包：${opts.topic}`
      : opts.project
      ? `项目写作素材包：${opts.project}`
      : `每日写作素材包：${fromKey}`;

    const mdLines: string[] = [];
    mdLines.push(`# ${title}`);
    mdLines.push("");
    mdLines.push(`- **时间范围**：${fromKey}${fromKey === toKey ? "" : ` ~ ${toKey}`}`);
    mdLines.push(`- **投入概览**：${totalMinutes} 分钟 · ${sessions.length} 个实质会话`);
    mdLines.push(`- **精选配图**：${images.length} 张全屏现场图${opts.exportImages ? "（已导出 PNG 发布版）" : ""}`);
    const totalRedactedBoxes = images.reduce((acc, im) => acc + im.redactedBoxCount, 0);
    if (totalRedactedBoxes > 0) {
      mdLines.push(`- **隐私打码提示**：导出副本已自动模糊 ${totalRedactedBoxes} 处命中规则的敏感区域（本地原图未改动，发文前仍建议人工复核非正则隐私）。`);
    }
    mdLines.push("");

    mdLines.push("## 1. 演进时间线");
    if (sessions.length === 0) {
      mdLines.push("暂无匹配的实质会话。");
    } else {
      for (const s of sessions) {
        const dt = new Date(s.startedAt);
        const ts = `${getLocalDateKey(dt)} ${String(dt.getHours()).padStart(2, "0")}:${String(dt.getMinutes()).padStart(2, "0")}`;
        const dur = Math.max(1, Math.round((s.durationMs || 0) / 60000));
        mdLines.push(`- **${ts}**（${dur}m）· ${s.analysisTitle || s.id}${s.project ? ` \`${s.project}\`` : ""}`);
        if (s.analysisDescription) mdLines.push(`  - ${s.analysisDescription}`);
      }
    }
    mdLines.push("");

    mdLines.push("## 2. 踩坑与决策链");
    if (notes.length === 0) {
      mdLines.push("暂无已沉淀的 memory_notes（新分析会话会自动提取）。");
    } else {
      for (const n of notes) {
        mdLines.push(`- **[${n.kind}]** ${n.content}${n.project ? ` (\`${n.project}\`)` : ""}`);
      }
    }
    mdLines.push("");

    mdLines.push("## 3. 代码与工程产物（Git Commits）");
    if (gitCommits.length === 0) {
      mdLines.push("本时间范围内未检测到关联的 Git 提交记录。");
    } else {
      for (const c of gitCommits) {
        mdLines.push(`- \`${c.hash}\` (${c.repo}${c.branch ? `/${c.branch}` : ""}): ${c.subject}${c.files ? ` — _${c.files}_` : ""}`);
      }
    }
    mdLines.push("");

    mdLines.push("## 4. 参考资料");
    if (references.length === 0) {
      mdLines.push("暂无关联浏览器参考链接。");
    } else {
      for (const r of references) {
        mdLines.push(`- [${r.title}](${r.url})${r.visits > 1 ? ` _(${r.visits}x)_` : ""}`);
      }
    }
    mdLines.push("");

    mdLines.push("## 5. 精选全屏视觉素材");
    if (images.length === 0) {
      mdLines.push("暂无可用未清理的快照文件。");
    } else {
      for (let i = 0; i < images.length; i++) {
        const im = images[i];
        const tag = [im.pinned ? "pinned" : "", im.isKeyframe ? "keyframe" : "", im.redactedBoxCount > 0 ? `已打码${im.redactedBoxCount}处` : ""]
          .filter(Boolean)
          .join(" · ");
        mdLines.push(`### 图 ${i + 1} · ${im.timeStr}${im.appName ? ` · ${im.appName}` : ""}`);
        if (im.windowTitle) mdLines.push(`- 窗口：${im.windowTitle}`);
        if (tag) mdLines.push(`- 标记：${tag}`);
        if (im.exportedPath) {
          mdLines.push(`- 发布版：![](images/${path.basename(im.exportedPath)})`);
          if (im.croppedPath) mdLines.push(`- 裁窗版：![](images/${path.basename(im.croppedPath)})`);
        } else if (im.exportSkippedReason) {
          mdLines.push(`- ⚠️ 发布版已跳过（fail-closed）：因打码失败未导出发布图（${im.exportSkippedReason}）`);
        }
        mdLines.push(`- 原始全屏：\`${im.sourcePath}\` (\`${im.snapshotId}\`)`);
        mdLines.push("");
      }
    }

    const markdown = mdLines.join("\n").trim() + "\n";
    const markdownPath = path.join(outputDir, "dossier.md");
    const jsonPath = path.join(outputDir, "dossier.json");

    const result: DossierResult = {
      slug,
      title,
      outputDir,
      markdownPath,
      jsonPath,
      sessionCount: sessions.length,
      totalMinutes,
      dateRange: { from: fromKey, to: toKey },
      gitCommits,
      references,
      notes,
      images,
      markdown
    };

    fs.writeFileSync(markdownPath, markdown, "utf-8");
    fs.writeFileSync(jsonPath, JSON.stringify({ ...result, markdown: undefined }, null, 2), "utf-8");
    return result;
  }

  private exportProcessedImage(
    redactBin: string,
    inputPath: string,
    outputPath: string,
    boxes: Array<{ x: number; y: number; w: number; h: number }>,
    crop: { x: number; y: number; w: number; h: number } | null
  ): { ok: boolean; redacted: boolean; error?: string } {
    const needsRedaction = boxes.length > 0;
    try {
      if (fs.existsSync(redactBin)) {
        const args = [inputPath, outputPath];
        if (needsRedaction) args.push("--boxes", JSON.stringify(boxes));
        if (crop) args.push("--crop", JSON.stringify(crop));
        execFileSync(redactBin, args, { stdio: "ignore", timeout: 10_000 });
        return { ok: true, redacted: needsRedaction };
      }
      if (needsRedaction) {
        return { ok: false, redacted: false, error: `otus-redact-image 缺失，已拒绝导出含敏感框的未打码图 (${redactBin})` };
      }
    } catch (err: any) {
      if (fs.existsSync(outputPath)) {
        try { fs.unlinkSync(outputPath); } catch {}
      }
      if (needsRedaction) {
        return { ok: false, redacted: false, error: `打码失败，已拒绝回退未打码图：${String(err?.message || err)}` };
      }
    }
    // 仅当无敏感框时才允许回退到 sips 纯格式转换
    try {
      execFileSync("/usr/bin/sips", ["-s", "format", "png", inputPath, "--out", outputPath], {
        stdio: "ignore",
        timeout: 10_000
      });
      return { ok: true, redacted: false };
    } catch {
      try {
        fs.copyFileSync(inputPath, outputPath);
        return { ok: true, redacted: false };
      } catch (err: any) {
        return { ok: false, redacted: false, error: String(err?.message || err) };
      }
    }
  }
}
