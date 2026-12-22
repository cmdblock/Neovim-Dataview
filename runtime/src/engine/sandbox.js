/**
 * vm 沙箱上下文组装。
 *
 * ⚠️ node:vm **不是安全沙箱**（开发文档 §8.2）：本模块只做“能力裁剪”，
 * 防止**无意**触碰宿主能力，不防御恶意逃逸。不可信脚本需 OS 级隔离。
 *
 * 注入白名单：
 * - `dv`：DataviewJS API（见 dataview/api.js）；
 * - `app`：Obsidian 兼容 shim（仅 `workspace.getActiveFile()`，见 engine/context.js）；
 * - `console.*`：转发到运行时 stderr（前缀 [nvim-dataview]；stdout 只允许协议行）；
 * - 定时器：setTimeout/clearTimeout/setInterval/clearInterval/queueMicrotask
 *   （`await new Promise(r=>setTimeout(r,n))` 需要）；
 * - 文本编码：TextEncoder/TextDecoder（协议 §5 语言内在）。
 *
 * 新建的 vm realm 天然**没有** Node 宿主全局：`require`、`process`、`fs`、
 * `Buffer`、`fetch`、`globalThis.fetch`、`module`、`exports` 均为
 * ReferenceError / undefined（tests/node/executor.test.js 断言）。
 * 语言内在（Object/Array/JSON/Math/Date/Promise/Map/Set/Symbol/RegExp/错误类等）
 * 由 realm 自带，不在本清单中重复注入。
 *
 * @module engine/sandbox
 */

import { format } from "node:util";

/**
 * 构造传给 `vm.runInNewContext` 的 context 对象。
 * @param {any} dv DataviewJS dv 对象
 * @param {any} [app] Obsidian 兼容 shim（`workspace.getActiveFile()`）
 * @returns {Record<string, any>}
 */
export function buildSandboxContext(dv, app) {
  const write = (level) => (...args) => {
    try {
      process.stderr.write(`[nvim-dataview] ${level ? level + ": " : ""}${format(...args)}\n`);
    } catch {
      // stderr 不可用时忽略
    }
  };

  const sandboxConsole = {
    log: write(""),
    info: write("info"),
    debug: write("debug"),
    warn: write("warn"),
    error: write("error"),
    dir: write("dir"),
    table: write("table"),
    trace: write("trace"),
  };

  return {
    dv,
    app,
    console: sandboxConsole,
    setTimeout,
    clearTimeout,
    setInterval,
    clearInterval,
    queueMicrotask,
    TextEncoder,
    TextDecoder,
  };
}
