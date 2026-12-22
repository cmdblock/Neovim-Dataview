/**
 * 协议 v1：请求校验、响应信封、输出字节上限（docs/protocol.md §1、§2）。
 *
 * - 响应信封 `{protocol:1, request_id, success, result, errors}`，恰好单行
 *   JSON + `\n`（由 index.js 写出）。
 * - 入参校验：pages 数组、code string、limits 缺省补
 *   `timeout_ms:5000` / `max_output_bytes:1048576`。
 * - 序列化后字节数 > `limits.max_output_bytes` → 改写为最小 OutputLimit
 *   错误响应（完整 JSON，**绝不输出半截**；极端小限额下宁可完整超限也不截断）。
 *
 * @module protocol
 */

import { Buffer } from "node:buffer";
import { ProtocolError } from "./utils/errors.js";

/** 协议版本（固定整数 1）。 */
export const PROTOCOL_VERSION = 1;
/** 运行时版本（:DataviewInfo 展示用）。 */
export const RUNTIME_VERSION = "0.1.0";
/** 已知消息类型。 */
export const KNOWN_TYPES = Object.freeze(new Set(["hello", "execute_dataviewjs", "shutdown"]));
/** limits 缺省值。 */
export const DEFAULT_LIMITS = Object.freeze({ timeout_ms: 5000, max_output_bytes: 1048576 });
/** 请求行大小上限（协议 §1；Lua 侧主责，运行时防御性复核）。 */
export const MAX_REQUEST_BYTES = 33554432;

/**
 * 解析并校验一行请求（结构层：JSON、protocol、request_id、type）。
 * @param {string} line
 * @returns {{ok: true, msg: any}|{ok: false, request_id: string, error: {type:string,message:string,line:null}}}
 */
export function parseRequest(line) {
  let msg;
  try {
    msg = JSON.parse(line);
  } catch (err) {
    return fail("", `invalid JSON request line: ${err && err.message ? err.message : String(err)}`);
  }
  if (!msg || typeof msg !== "object" || Array.isArray(msg)) {
    return fail("", "request must be a JSON object");
  }
  const rid = typeof msg.request_id === "string" && msg.request_id.length > 0 ? msg.request_id : "";
  if (rid === "") {
    return fail("", "request_id must be a non-empty string");
  }
  if (msg.protocol !== PROTOCOL_VERSION) {
    return fail(rid, `unsupported protocol version: ${JSON.stringify(msg.protocol)} (expected ${PROTOCOL_VERSION})`);
  }
  if (typeof msg.type !== "string" || !KNOWN_TYPES.has(msg.type)) {
    return fail(rid, `unknown message type: ${JSON.stringify(msg.type)}`);
  }
  return { ok: true, msg };
}

/**
 * @param {string} request_id
 * @param {string} message
 * @returns {{ok: false, request_id: string, error: {type:string,message:string,line:null}}}
 */
function fail(request_id, message) {
  return {
    ok: false,
    request_id,
    error: { type: "ProtocolError", message, line: null },
  };
}

/**
 * 校验/补全 limits。缺省 → 默认；存在但类型/取值非法 → ProtocolError（显式报错）。
 * @param {any} limits
 * @returns {{timeout_ms: number, max_output_bytes: number}}
 * @throws {ProtocolError}
 */
export function normalizeLimits(limits) {
  if (limits === undefined || limits === null) return { ...DEFAULT_LIMITS };
  if (typeof limits !== "object" || Array.isArray(limits)) {
    throw new ProtocolError("limits must be an object");
  }
  const out = { ...DEFAULT_LIMITS };
  for (const key of ["timeout_ms", "max_output_bytes"]) {
    if (limits[key] !== undefined) {
      const v = limits[key];
      if (typeof v !== "number" || !Number.isFinite(v) || v <= 0) {
        throw new ProtocolError(`limits.${key} must be a positive finite number, got ${JSON.stringify(v)}`);
      }
      out[key] = v;
    }
  }
  return out;
}

/**
 * 校验 execute_dataviewjs 载荷（结构层）。
 * @param {any} msg 已通过 parseRequest 的消息
 * @returns {{context: any, pages: any[], current: any, code: string, limits: {timeout_ms:number, max_output_bytes:number}}}
 * @throws {ProtocolError}
 */
export function validateExecute(msg) {
  if (!Array.isArray(msg.pages)) {
    throw new ProtocolError("pages must be an array");
  }
  for (let i = 0; i < msg.pages.length; i++) {
    const p = msg.pages[i];
    if (!p || typeof p !== "object" || Array.isArray(p)) {
      throw new ProtocolError(`pages[${i}] must be an object`);
    }
  }
  if (typeof msg.code !== "string") {
    throw new ProtocolError("code must be a string");
  }
  if (msg.current !== undefined && msg.current !== null) {
    const c = msg.current;
    if (typeof c !== "object" || Array.isArray(c)) {
      throw new ProtocolError("current must be a page object or null");
    }
  }
  if (msg.context !== undefined && msg.context !== null) {
    const c = msg.context;
    if (typeof c !== "object" || Array.isArray(c)) {
      throw new ProtocolError("context must be an object");
    }
    for (const key of ["vault_root", "current_file"]) {
      // contract amendment 2026-12-22: null is accepted (no current file);
      // Lua sends explicit nulls via vim.NIL.
      if (c[key] !== undefined && c[key] !== null && typeof c[key] !== "string") {
        throw new ProtocolError(`context.${key} must be a string or null`);
      }
    }
  }
  return {
    context: msg.context ?? null,
    pages: msg.pages,
    current: msg.current ?? null,
    code: msg.code,
    limits: normalizeLimits(msg.limits),
  };
}

/**
 * 构造响应信封。
 * @param {string} request_id
 * @param {boolean} success
 * @param {any} result 成功为 Result，失败为 null
 * @param {any[]} errors
 * @returns {any}
 */
export function makeResponse(request_id, success, result, errors) {
  return { protocol: PROTOCOL_VERSION, request_id, success, result, errors };
}

/**
 * 编码响应为单行 JSON（不含换行）；超 `max_output_bytes` 时替换为最小
 * OutputLimit 错误响应（永远输出完整 JSON）。
 * @param {any} resp 响应信封
 * @param {{timeout_ms: number, max_output_bytes: number}} limits
 * @returns {string}
 */
export function encodeResponse(resp, limits) {
  let line;
  try {
    line = JSON.stringify(resp);
  } catch (err) {
    // 结果不可 JSON 化（运行时 bug 兜底）：降级为 RuntimeError 响应。
    line = JSON.stringify(makeResponse(
      typeof resp?.request_id === "string" ? resp.request_id : "",
      false,
      null,
      [{ type: "RuntimeError", message: `response serialization failed: ${err && err.message ? err.message : String(err)}`, line: null }],
    ));
    return line;
  }
  const bytes = Buffer.byteLength(line, "utf8");
  if (bytes > limits.max_output_bytes) {
    const minimal = makeResponse(
      resp.request_id,
      false,
      null,
      [{ type: "OutputLimit", message: `response of ${bytes} bytes exceeds max_output_bytes ${limits.max_output_bytes}`, line: null }],
    );
    return JSON.stringify(minimal);
  }
  return line;
}
