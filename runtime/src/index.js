/**
 * nvim-dataview 运行时入口：stdio NDJSON 服务（docs/protocol.md §1、§2）。
 *
 * - 按行缓冲（容忍 CRLF 与 chunk 半行，readline 处理）；
 * - 每条消息校验 protocol===1、request_id 非空 string、type 已知，否则回
 *   ProtocolError 响应行（进程不退出）；
 * - `hello` → 协议 §2.2 hello（luxon 模式如实上报 npm|fallback）；
 * - `execute_dataviewjs` → 入参校验 → engine/executor（独立 worker + 超时）；
 * - `shutdown` → 尽力回一条成功响应后 exit(0)（写回调触发，防截断）；
 * - stdin EOF → exit(0)（上游消失，避免孤儿进程）；
 * - **stdout 只写协议行**：进程内劫持 console.* 到 stderr，前缀
 *   `[nvim-dataview]`；未捕获异常/拒绝也只落 stderr，服务保持存活。
 *
 * @module index
 */

import readline from "node:readline";
import { Buffer } from "node:buffer";
import { format } from "node:util";
import { loadLuxon } from "./adapters/luxon.js";
import {
  PROTOCOL_VERSION, RUNTIME_VERSION, DEFAULT_LIMITS, MAX_REQUEST_BYTES,
  parseRequest, validateExecute, makeResponse, encodeResponse,
} from "./protocol.js";
import { executeDataviewjs } from "./engine/executor.js";
import { toErrorInfo } from "./utils/errors.js";

const LOG_PREFIX = "[nvim-dataview] ";

// stdout 只允许协议行：进程内劫持 console.* → stderr。
for (const method of ["log", "info", "debug", "warn", "error", "trace", "dir", "table"]) {
  console[method] = (...args) => {
    try {
      process.stderr.write(`${LOG_PREFIX}${format(...args)}\n`);
    } catch {
      // stderr 不可用时忽略
    }
  };
}

// 服务健壮性：一切未捕获异常/拒绝只落 stderr，进程不退出（协议错误另有明确响应）。
process.on("uncaughtException", (err) => {
  try {
    process.stderr.write(`${LOG_PREFIX}uncaughtException: ${err && err.stack ? err.stack : String(err)}\n`);
  } catch { /* ignore */ }
});
process.on("unhandledRejection", (reason) => {
  try {
    process.stderr.write(`${LOG_PREFIX}unhandledRejection: ${reason && reason.stack ? reason.stack : String(reason)}\n`);
  } catch { /* ignore */ }
});

/** luxon 加载（hello 时读取 mode；worker 内自行再加载）。 */
const luxonReady = loadLuxon();

/**
 * 写一条响应行（恰好一次语义由调用方闭包保证）。
 * @param {string} request_id
 * @param {boolean} success
 * @param {any} result
 * @param {any[]} errors
 * @param {{timeout_ms:number, max_output_bytes:number}} limits
 * @returns {string} 已写出的行
 */
function writeResponse(request_id, success, result, errors, limits) {
  const line = encodeResponse(makeResponse(request_id, success, result, errors), limits);
  process.stdout.write(line + "\n");
  return line;
}

/**
 * 处理一行请求；任何路径对同一行至多响应一次。
 * @param {string} rawLine
 * @returns {Promise<void>}
 */
async function handleLine(rawLine) {
  // 防御性复核请求行大小（协议 §1；Lua 侧主责）。
  if (Buffer.byteLength(rawLine, "utf8") > MAX_REQUEST_BYTES) {
    writeResponse("", false, null,
      [{ type: "ProtocolError", message: `request line exceeds max_request_bytes ${MAX_REQUEST_BYTES}`, line: null }],
      DEFAULT_LIMITS);
    return;
  }

  const parsed = parseRequest(rawLine);
  if (!parsed.ok) {
    writeResponse(parsed.request_id, false, null, [parsed.error], DEFAULT_LIMITS);
    return;
  }
  const msg = parsed.msg;
  const requestId = msg.request_id;
  let responded = false;
  /** @param {boolean} success @param {any} result @param {any[]} errors @param {any} limits */
  const respond = (success, result, errors, limits) => {
    if (responded) return;
    responded = true;
    writeResponse(requestId, success, result, errors, limits);
  };

  try {
    switch (msg.type) {
      case "hello": {
        const lux = await luxonReady;
        respond(true, {
          type: "hello",
          runtime: "nvim-dataview-runtime",
          version: RUNTIME_VERSION,
          node: process.version,
          luxon: lux.mode,
        }, [], DEFAULT_LIMITS);
        break;
      }
      case "execute_dataviewjs": {
        let exec;
        try {
          exec = validateExecute(msg);
        } catch (err) {
          respond(false, null, [toErrorInfo(err, 0)], DEFAULT_LIMITS);
          break;
        }
        const out = await executeDataviewjs(msg, exec.limits);
        if (out.ok) respond(true, out.result, [], exec.limits);
        else respond(false, null, [out.error], exec.limits);
        break;
      }
      case "shutdown": {
        // 尽力回一条成功响应后 exit(0)；write 回调保证已刷出。
        const line = encodeResponse(
          makeResponse(requestId, true, { type: "shutdown" }, []),
          DEFAULT_LIMITS,
        );
        responded = true;
        process.stdout.write(line + "\n", () => process.exit(0));
        // 兜底：回调异常未触发时 500ms 后仍退出。
        setTimeout(() => process.exit(0), 500).unref();
        break;
      }
      default: {
        // KNOWN_TYPES 之外（parseRequest 已挡，双保险）。
        respond(false, null,
          [{ type: "ProtocolError", message: `unknown message type: ${String(msg.type)}`, line: null }],
          DEFAULT_LIMITS);
      }
    }
  } catch (err) {
    // 执行器/运行时自身异常：转为错误响应，服务继续。
    respond(false, null, [toErrorInfo(err, 0)], DEFAULT_LIMITS);
  }
}

const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
rl.on("line", (line) => {
  void handleLine(line).catch((err) => {
    try {
      process.stderr.write(`${LOG_PREFIX}handleLine failed: ${err && err.stack ? err.stack : String(err)}\n`);
    } catch { /* ignore */ }
  });
});
rl.on("close", () => {
  // stdin 关闭（上游消失）→ 退出，避免孤儿常驻进程。
  process.exit(0);
});
