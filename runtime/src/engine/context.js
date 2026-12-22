/**
 * 执行上下文组装：页面数据 + 输出收集器 + dv 对象 + `app` 兼容 shim。
 *
 * 每个 execute_dataviewjs 请求各建一份，互不共享，保证并发响应不串扰。
 *
 * `app`（Partial shim，Obsidian 兼容）：仅提供 `workspace.getActiveFile()`，
 * 返回当前查询源文件的最小描述 `{ path: <vault 相对路径> }`（无 → null）。
 * 其余 Obsidian API 一律不存在。
 *
 * @module engine/context
 */

import { createDv } from "../dataview/api.js";
import { OutputCollector } from "../dataview/render.js";

/**
 * @param {{pages: any[], current: any|null, lux: any, currentFile: string|null}} params
 * @returns {{dv: any, collector: OutputCollector, app: any}}
 */
export function createExecutionContext({ pages, current, lux, currentFile }) {
  const collector = new OutputCollector();
  const dv = createDv({ pages, current, collector, lux });
  const activeFile = typeof currentFile === "string" && currentFile !== "" ? { path: currentFile } : null;
  const app = {
    workspace: {
      getActiveFile: () => activeFile,
    },
  };
  return { dv, collector, app };
}
