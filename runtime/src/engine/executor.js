/**
 * 执行器：为每个 execute_dataviewjs 请求启动独立 worker 线程，
 * 竞速「worker 结果」vs「limits.timeout_ms 定时器」。
 *
 * 保证：
 * - 同一请求**恰好一次** settle（message/error/exit/timeout 互斥守卫）；
 * - 超时 → `worker.terminate()` → TimeoutError（死循环兜底，协议 §1）；
 * - worker error / 未响应即退出 → Crash；
 * - worker 用完 terminate 回收；
 * - 并发请求各用各的 worker，响应经 request_id 配对，互不串扰。
 *
 * @module engine/executor
 */

import { Worker } from "node:worker_threads";
import { ERROR_TYPES } from "../utils/errors.js";

/** stack 截断（Crash 错误内嵌）。 */
const MAX_STACK = 2000;

/**
 * 执行一次 DataviewJS 请求。
 * @param {any} request 已通过 protocol.validateExecute 校验的请求
 * @param {{timeout_ms: number, max_output_bytes: number}} limits
 * @returns {Promise<{ok: true, result: any}|{ok: false, error: {type:string,message:string,line:number|null,stack?:string}}>}
 */
export function executeDataviewjs(request, limits) {
  return new Promise((resolve) => {
    let settled = false;
    /** @type {Worker|null} */
    let worker = null;

    /** @param {{ok: boolean, result?: any, error?: any}} outcome */
    const finish = (outcome) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      if (worker) {
        // 回收：无论结果如何都终止 worker 线程。
        try {
          void worker.terminate();
        } catch {
          // 已终止
        }
      }
      resolve(outcome);
    };

    try {
      worker = new Worker(new URL("./worker.js", import.meta.url), {
        workerData: { request },
      });
    } catch (err) {
      resolve({
        ok: false,
        error: {
          type: "Crash",
          message: `failed to spawn worker: ${err && err.message ? err.message : String(err)}`,
          line: null,
        },
      });
      return;
    }

    const timer = setTimeout(() => {
      finish({
        ok: false,
        error: {
          type: "TimeoutError",
          message: `DataviewJS execution timed out after ${limits.timeout_ms}ms`,
          line: null,
        },
      });
    }, limits.timeout_ms);

    worker.on("message", (msg) => {
      if (settled) return;
      if (msg && typeof msg === "object" && msg.error) {
        finish({ ok: false, error: normalizeError(msg.error) });
      } else if (msg && typeof msg === "object" && "result" in msg) {
        finish({ ok: true, result: msg.result });
      } else {
        finish({
          ok: false,
          error: { type: "RuntimeError", message: "worker sent a malformed message", line: null },
        });
      }
    });

    worker.on("error", (err) => {
      finish({
        ok: false,
        error: {
          type: "Crash",
          message: `worker crashed: ${err && err.message ? err.message : String(err)}`,
          line: null,
          stack: typeof err?.stack === "string" ? err.stack.slice(0, MAX_STACK) : undefined,
        },
      });
    });

    worker.on("exit", (code) => {
      // 正常完成会在 postMessage 后先 settle；走到这里说明未响应即退出。
      if (settled) return;
      finish({
        ok: false,
        error: {
          type: "Crash",
          message: `worker exited with code ${code} before responding`,
          line: null,
        },
      });
    });
  });
}

/**
 * 校正 worker 上报的 error 对象（协议 error.type 取值域）。
 * @param {any} e
 * @returns {{type: string, message: string, line: number|null, stack?: string}}
 */
function normalizeError(e) {
  const type = e && typeof e.type === "string" && ERROR_TYPES.has(e.type) ? e.type : "RuntimeError";
  const message = e && typeof e.message === "string" && e.message ? e.message : "unknown worker error";
  const line = e && Number.isInteger(e.line) && e.line >= 1 ? e.line : null;
  const out = { type, message, line };
  if (e && typeof e.stack === "string" && e.stack) out.stack = e.stack.slice(0, MAX_STACK);
  return out;
}
