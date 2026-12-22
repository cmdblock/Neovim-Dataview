/**
 * 统一异常类型与错误信息规约（协议 §2.2 `error.type` 取值域）。
 *
 * 回退策略（line 提取）：
 * 1. 优先在 `err.stack` 中找第一个 `evalmachine.<anonymous>:<line>` 片段——
 *    这是 `vm.runInNewContext` 用户代码帧（SyntaxError 的 stack 首行就是
 *    `evalmachine.<anonymous>:<line>` 源位置，运行时错误则在 `at ...` 帧里）。
 * 2. 找到后减去包裹器行偏移（`(async function(){\n` 占 1 行）得到用户代码
 *    1-based 行号；结果 < 1 时视为不可得。
 * 3. 其余情况（错误发生在 luxon/运行时内部、无 vm 帧）→ `line: null`，
 *    绝不猜测非用户代码的行号。
 *
 * @module utils/errors
 */

/** 协议允许的 error.type 全集。 */
export const ERROR_TYPES = Object.freeze(new Set([
  "SyntaxError", "TypeError", "RangeError", "ReferenceError", "TimeoutError",
  "OutputLimit", "ProtocolError", "UnsupportedError", "RuntimeError", "Crash",
]));

/** stack 字段截断长度（仅供展示，防止撑爆输出上限）。 */
const MAX_STACK_CHARS = 4000;

/** 协议/运行时自定义错误基类。 */
export class TypedError extends Error {
  /** @param {string} type 协议 error.type */
  constructor(type, message) {
    super(message);
    this.name = type;
    this.type = type;
  }
}

/** 请求结构、协议版本、消息类型不合法。 */
export class ProtocolError extends TypedError {
  /** @param {string} message */
  constructor(message) {
    super("ProtocolError", message);
  }
}

/** dv.* 或 src 形式超出 v1 支持子集。 */
export class UnsupportedError extends TypedError {
  /** @param {string} message */
  constructor(message) {
    super("UnsupportedError", message);
  }
}

/** 执行超时（worker 被 terminate）。 */
export class TimeoutError extends TypedError {
  /** @param {string} message */
  constructor(message) {
    super("TimeoutError", message);
  }
}

/** 响应超出 limits.max_output_bytes。 */
export class OutputLimitError extends TypedError {
  /** @param {string} message */
  constructor(message) {
    super("OutputLimit", message);
  }
}

/** worker 崩溃/未响应（thread error、异常退出）。 */
export class CrashError extends TypedError {
  /** @param {string} message */
  constructor(message) {
    super("Crash", message);
  }
}

/** 用户脚本运行期异常的兜底类型（非内置类型名的异常）。 */
export class RuntimeError extends TypedError {
  /** @param {string} message */
  constructor(message) {
    super("RuntimeError", message);
  }
}

/**
 * 从 vm 栈中提取用户代码行号。
 * @param {any} err 异常对象
 * @param {number} wrapperOffset 包裹器行偏移（本运行时为 1）
 * @returns {number|null} 1-based 用户行号；不可得为 null
 */
export function extractLine(err, wrapperOffset = 1) {
  const stack = err && typeof err.stack === "string" ? err.stack : "";
  if (!stack) return null;
  // 用户代码帧（含 SyntaxError 的源位置首行）。
  const vmMatch = /evalmachine\.<anonymous>:(\d+)/.exec(stack);
  if (vmMatch) {
    const line = Number(vmMatch[1]) - wrapperOffset;
    if (Number.isInteger(line) && line >= 1) return line;
    return null;
  }
  return null;
}

/**
 * 把任意异常转换为协议 error 对象 `{type,message,line,stack?}`。
 * @param {any} err
 * @param {number} [wrapperOffset]
 * @returns {{type: string, message: string, line: number|null, stack?: string}}
 */
export function toErrorInfo(err, wrapperOffset = 1) {
  const type = pickType(err);
  const message = err && typeof err.message === "string" && err.message
    ? err.message
    : String(err);
  const info = { type, message, line: extractLine(err, wrapperOffset) };
  if (err && typeof err.stack === "string" && err.stack) {
    info.stack = err.stack.length > MAX_STACK_CHARS
      ? err.stack.slice(0, MAX_STACK_CHARS) + "\n... (truncated)"
      : err.stack;
  }
  return info;
}

/**
 * 选择协议允许的 error.type：自定义 type > 构造器名（在允许集内）> RuntimeError。
 * @param {any} err
 * @returns {string}
 */
function pickType(err) {
  if (err && typeof err.type === "string" && ERROR_TYPES.has(err.type)) return err.type;
  const name = err && err.constructor && err.constructor.name;
  if (name && ERROR_TYPES.has(name)) return name;
  return "RuntimeError";
}
