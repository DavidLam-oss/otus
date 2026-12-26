import { spawn, type ChildProcess } from "node:child_process";
import fs from "node:fs";
import crypto from "node:crypto";
import type { WindowBounds } from "./store.ts";

export interface AgentCaptureRequest {
  trigger: string;
  outPath: string;
  format?: "heic" | "jpg";
  maxWidth?: number;
  quality?: number;
  runOcr?: boolean;
  force?: boolean;
  languages?: string[];
  bundleId?: string;
  histThreshold?: number;
  pixelThreshold?: number;
  tiledThreshold?: number;
  pixelTolerance?: number;
}

export interface AgentCaptureResult {
  status: "saved" | "duplicate" | "error";
  filePath?: string;
  width?: number;
  height?: number;
  sizeBytes?: number;
  diffPct?: number;
  globalDiff?: number;
  maxTileDiff?: number;
  bundleId?: string;
  windowTitle?: string;
  documentPath?: string;
  windowBounds?: WindowBounds;
  ocrText?: string;
  ocrLines?: Array<{ text: string; box: [number, number, number, number] }>;
  error?: string;
}

/**
 * OtusAgent.app 的异步 NDJSON 客户端（Phase 2b）。
 * 将捕获、内存 8×5 判重、硬件 HEIC 编码、AX 上下文、内存 Vision OCR 与 AppleScript
 * 全部收拢到单一原生 Swift 进程通道，彻底消灭 Node 主线程 execSync 阻塞。
 */
export class OtusAgentClient {
  private binPath: string;
  private proc: ChildProcess | null = null;
  private buffer: string = "";
  private pending: Map<string, (resp: any) => void> = new Map();
  private stopping = false;
  private restartTimer: NodeJS.Timeout | null = null;
  private restartFailures = 0;
  public onEvent?: (ev: any) => void;
  public onReady?: (info: { screenAccess: boolean; axTrusted: boolean; heicSupported: boolean }) => void;

  constructor(binPath: string) {
    this.binPath = binPath;
  }

  public isRunning(): boolean {
    return this.proc !== null && !this.proc.killed;
  }

  public start(): boolean {
    if (this.proc) return true;
    if (!fs.existsSync(this.binPath)) return false;
    this.stopping = false;

    const proc = spawn(this.binPath, [], { stdio: ["pipe", "pipe", "pipe"] });
    this.proc = proc;
    this.buffer = "";

    proc.stdout?.on("data", (chunk: Buffer) => {
      this.buffer += chunk.toString("utf-8");
      const lines = this.buffer.split("\n");
      this.buffer = lines.pop() ?? "";
      for (const line of lines) {
        const trimmed = line.trim();
        if (!trimmed) continue;
        let msg: any;
        try {
          msg = JSON.parse(trimmed);
        } catch {
          continue;
        }
        if (msg.type === "ready") {
          this.restartFailures = 0;
          this.onReady?.({
            screenAccess: !!msg.screenAccess,
            axTrusted: !!msg.axTrusted,
            heicSupported: !!msg.heicSupported
          });
          continue;
        }
        if (msg.type === "event") {
          this.onEvent?.(msg);
          continue;
        }
        if (msg.id && this.pending.has(msg.id)) {
          const resolve = this.pending.get(msg.id)!;
          this.pending.delete(msg.id);
          resolve(msg);
        }
      }
    });

    proc.stderr?.on("data", (chunk: Buffer) => {
      const msg = chunk.toString("utf-8").trim();
      if (msg) console.error("[OtusAgent stderr]", msg);
    });

    proc.on("exit", () => {
      this.proc = null;
      const pending = [...this.pending.values()];
      this.pending.clear();
      for (const resolve of pending) resolve({ ok: false, status: "error", error: "agent_exited" });
      if (!this.stopping) {
        this.scheduleRestart();
      }
    });

    return true;
  }

  private scheduleRestart(): void {
    if (this.restartTimer || this.stopping) return;
    this.restartFailures = Math.min(this.restartFailures + 1, 10);
    const delayMs = Math.min(60_000, 2000 * Math.pow(2, this.restartFailures - 1));
    console.warn(`[${new Date().toISOString()}] [OtusAgent] 进程意外退出，${Math.round(delayMs / 1000)}s 后自动重启（第 ${this.restartFailures} 次）`);
    this.restartTimer = setTimeout(() => {
      this.restartTimer = null;
      if (this.stopping) return;
      if (!this.start()) {
        this.scheduleRestart();
      }
    }, delayMs);
  }

  public stop(): void {
    this.stopping = true;
    if (this.restartTimer) {
      clearTimeout(this.restartTimer);
      this.restartTimer = null;
    }
    if (this.proc) {
      try { this.proc.kill("SIGTERM"); } catch {}
      this.proc = null;
    }
    const pending = [...this.pending.values()];
    this.pending.clear();
    for (const resolve of pending) resolve({ ok: false, status: "error", error: "stopped" });
  }

  private request<T = any>(payload: Record<string, any>, timeoutMs: number): Promise<T> {
    if (!this.proc || !this.proc.stdin) {
      return Promise.resolve({ ok: false, status: "error", error: "agent_not_running" } as T);
    }
    const id = `r_${crypto.randomUUID().slice(0, 8)}`;
    return new Promise<T>((resolve) => {
      let settled = false;
      const done = (v: any) => {
        if (settled) return;
        settled = true;
        clearTimeout(timer);
        this.pending.delete(id);
        resolve(v as T);
      };
      const timer = setTimeout(() => {
        done({ ok: false, status: "error", error: "timeout" });
      }, timeoutMs);
      this.pending.set(id, done);
      try {
        this.proc!.stdin!.write(JSON.stringify({ ...payload, id }) + "\n");
      } catch (err: any) {
        done({ ok: false, status: "error", error: String(err?.message || err) });
      }
    });
  }

  public ping(): Promise<{ ok: boolean; screenAccess?: boolean; axTrusted?: boolean; heicSupported?: boolean }> {
    return this.request({ cmd: "ping" }, 3000);
  }

  public capture(req: AgentCaptureRequest): Promise<AgentCaptureResult> {
    // 适当放宽超时，避免系统刚唤醒或编码/OCR 竞争时过早放弃产生孤儿文件
    return this.request({ cmd: "capture", ...req }, req.runOcr ? 20_000 : 10_000);
  }

  public runAppleScript(script: string, timeoutMs = 2000): Promise<{ ok: boolean; out?: string; code?: number; error?: string }> {
    const scriptBase64 = Buffer.from(script, "utf-8").toString("base64");
    return this.request({ cmd: "applescript", scriptBase64 }, timeoutMs);
  }

  public resetDedup(): Promise<{ ok: boolean }> {
    return this.request({ cmd: "reset_dedup" }, 2000);
  }
}
