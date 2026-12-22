/**
 * Worker 线程入口：在 `node:vm` 新 realm 中执行用户 DataviewJS。
 *
 * 流程：loadLuxon → ingest pages/current → 组装 dv/收集器 → 包裹代码
 * `(async function(){\n<code>\n})()`（顶层行偏移 = 1，见 utils/errors.js）→
 * `vm.runInNewContext` → await 完成 → buildResult → postMessage {result}。
 * 任何异常 → postMessage {error:{type,message,line,stack?}}。
 *
 * ⚠️ node:vm 不是安全沙箱（开发文档 §8.2）；恶意脚本防护依赖 worker
 * terminate 超时与能力裁剪，不是对抗性隔离。
 *
 * @module engine/worker
 */

import { parentPort, workerData } from "node:worker_threads";
import vm from "node:vm";
import { loadLuxon } from "../adapters/luxon.js";
import { ingestPage, ingestPages } from "../dataview/pages.js";
import { createExecutionContext } from "./context.js";
import { buildSandboxContext } from "./sandbox.js";
import { buildResult } from "../dataview/render.js";
import { toErrorInfo } from "../utils/errors.js";

/** 包裹前缀行数：`(async function(){` 占第 1 行，用户代码从第 2 行开始。 */
const WRAPPER_OFFSET = 1;
const WRAPPER_HEAD = "(async function(){\n";
const WRAPPER_TAIL = "\n})()";

/**
 * 执行入口。
 * @returns {Promise<void>}
 */
async function run() {
  const request = workerData && workerData.request;
  if (!request || typeof request !== "object") {
    throw new TypeError("worker: missing request");
  }
  const lux = await loadLuxon();

  const pages = ingestPages(Array.isArray(request.pages) ? request.pages : [], lux);
  const rawCurrent = request.current;
  const current = rawCurrent && typeof rawCurrent === "object" && !Array.isArray(rawCurrent)
    ? ingestPage(rawCurrent, lux)
    : null;
  const currentFile =
    request.context && typeof request.context === "object" && typeof request.context.current_file === "string"
      ? request.context.current_file
      : null;

  const { dv, collector, app } = createExecutionContext({ pages, current, lux, currentFile });
  const context = buildSandboxContext(dv, app);

  const code = typeof request.code === "string" ? request.code : "";
  const wrapped = WRAPPER_HEAD + code + WRAPPER_TAIL;

  // 同步编译错误（SyntaxError）与 async IIFE 的 rejection 都会被捕获。
  const promise = vm.runInNewContext(wrapped, context);
  await promise;

  const result = buildResult(collector, lux);
  parentPort.postMessage({ result });
}

run().catch((err) => {
  try {
    parentPort.postMessage({ error: toErrorInfo(err, WRAPPER_OFFSET) });
  } catch {
    // postMessage 失败（如不可克隆）：退化为最小错误对象
    try {
      parentPort.postMessage({
        error: { type: "RuntimeError", message: String(err && err.message ? err.message : err), line: null },
      });
    } catch {
      // 彻底失败：由 executor 的 exit 监听兜底为 Crash
    }
  }
});
