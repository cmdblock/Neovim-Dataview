/**
 * spawn 运行时子进程的 NDJSON 测试客户端。
 *
 * - `spawn(process.execPath, [indexPath], {stdio:[...]})` 参数数组启动（不经 shell）；
 * - stdout 按行缓冲（容忍 CRLF、chunk 半行），保留全部行供按 request_id 配对；
 * - 等待超时抛错并附 stderr，便于诊断。
 *
 * @module tests/runtime-client
 */

import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";

const INDEX_JS = fileURLToPath(new URL("../../runtime/src/index.js", import.meta.url));

/** 默认等待超时（毫秒）。 */
const DEFAULT_TIMEOUT = 15000;

export class RuntimeClient {
  /**
   * @param {import("node:child_process").ChildProcess} child
   */
  constructor(child) {
    this.child = child;
    /** @type {any[]} 已收到的全部响应 */
    this.lines = [];
    /** @type {{id: string, resolve: (v: any) => void, reject: (e: Error) => void, timer: NodeJS.Timeout}[]} */
    this.waiters = [];
    this.stderr = "";
    this.exited = false;
    this.exitCode = null;
    this.exitSignal = null;

    let buf = "";
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (chunk) => {
      buf += chunk;
      let idx;
      while ((idx = buf.indexOf("\n")) >= 0) {
        const raw = buf.slice(0, idx).replace(/\r$/, "");
        buf = buf.slice(idx + 1);
        if (raw === "") continue;
        let msg;
        try {
          msg = JSON.parse(raw);
        } catch {
          // stdout 只允许协议行：解析失败记录原始行，供断言捕获。
          msg = { __unparsed: raw };
        }
        this.lines.push(msg);
        const pending = this.waiters.filter((w) => w.id === msg.request_id);
        for (const w of pending) {
          this.waiters = this.waiters.filter((x) => x !== w);
          clearTimeout(w.timer);
          w.resolve(msg);
        }
      }
    });
    child.stderr.setEncoding("utf8");
    child.stderr.on("data", (c) => { this.stderr += c; });
    child.on("exit", (code, signal) => {
      this.exited = true;
      this.exitCode = code;
      this.exitSignal = signal;
      for (const w of this.waiters.splice(0)) {
        clearTimeout(w.timer);
        w.reject(new Error(`runtime exited (code=${code}, signal=${signal}) while waiting for ${w.id}\nstderr:\n${this.stderr}`));
      }
    });
  }

  /** 启动运行时子进程。 @returns {Promise<RuntimeClient>} */
  static start() {
    const child = spawn(process.execPath, [INDEX_JS], {
      stdio: ["pipe", "pipe", "pipe"],
      windowsHide: true,
    });
    return Promise.resolve(new RuntimeClient(child));
  }

  /**
   * 发送一条请求对象（单行 JSON）。
   * @param {any} obj
   */
  send(obj) {
    this.child.stdin.write(JSON.stringify(obj) + "\n");
  }

  /**
   * 发送原始行（含换行）——用于坏 JSON 等负例。
   * @param {string} line
   */
  sendRaw(line) {
    this.child.stdin.write(line.endsWith("\n") ? line : line + "\n");
  }

  /**
   * 等待指定 request_id 的响应。
   * @param {string} requestId
   * @param {number} [timeoutMs]
   * @returns {Promise<any>}
   */
  waitFor(requestId, timeoutMs = DEFAULT_TIMEOUT) {
    const existing = this.lines.find((l) => l.request_id === requestId);
    if (existing) return Promise.resolve(existing);
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.waiters = this.waiters.filter((w) => w.timer !== timer);
        reject(new Error(`timeout waiting for request_id=${requestId}\nreceived: ${JSON.stringify(this.lines)}\nstderr:\n${this.stderr}`));
      }, timeoutMs);
      this.waiters.push({ id: requestId, resolve, reject, timer });
    });
  }

  /**
   * 等待进程退出。
   * @param {number} [timeoutMs]
   * @returns {Promise<{code: number|null, signal: NodeJS.Signals|null}>}
   */
  waitForExit(timeoutMs = DEFAULT_TIMEOUT) {
    if (this.exited) return Promise.resolve({ code: this.exitCode, signal: this.exitSignal });
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        reject(new Error(`timeout waiting for exit\nstderr:\n${this.stderr}`));
      }, timeoutMs);
      this.child.on("exit", (code, signal) => {
        clearTimeout(timer);
        resolve({ code, signal });
      });
    });
  }

  /** 强杀子进程（测试收尾）。 */
  kill() {
    if (!this.exited) {
      try {
        this.child.kill();
      } catch {
        // 已退出
      }
    }
  }
}

/**
 * 便捷：构造 execute_dataviewjs 请求。
 * @param {string} id
 * @param {string} code
 * @param {Partial<{pages: any[], current: any, limits: any, context: any}>} [extra]
 * @returns {any}
 */
export function execRequest(id, code, extra = {}) {
  return {
    protocol: 1,
    request_id: id,
    type: "execute_dataviewjs",
    context: { vault_root: "D:/notes", current_file: "10-Work/index.md" },
    pages: extra.pages ?? [],
    current: extra.current ?? null,
    code,
    ...(extra.limits ? { limits: extra.limits } : {}),
    ...(extra.context ? { context: extra.context } : {}),
  };
}
