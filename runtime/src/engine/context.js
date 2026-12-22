/**
 * 执行上下文组装：页面数据 + 输出收集器 + dv 对象。
 *
 * 每个 execute_dataviewjs 请求各建一份，互不共享，保证并发响应不串扰。
 *
 * @module engine/context
 */

import { createDv } from "../dataview/api.js";
import { OutputCollector } from "../dataview/render.js";

/**
 * @param {{pages: any[], current: any|null, lux: any}} params
 * @returns {{dv: any, collector: OutputCollector}}
 */
export function createExecutionContext({ pages, current, lux }) {
  const collector = new OutputCollector();
  const dv = createDv({ pages, current, collector, lux });
  return { dv, collector };
}
