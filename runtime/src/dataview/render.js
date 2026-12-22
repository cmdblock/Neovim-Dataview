/**
 * 输出块收集与 Result 组装（协议 §4）。
 *
 * - 0 块 → `{type:"list", items:[]}`；
 * - 1 块 → 该块原样；
 * - ≥2 块 → `{type:"document", blocks:[...]}`。
 *
 * 单元格在组装时经 utils/serialize.js 序列化为协议 Cell。
 *
 * @module dataview/render
 */

import { serializeValue } from "../utils/serialize.js";

/**
 * dv.* 输出收集器（每个执行请求一个实例）。
 */
export class OutputCollector {
  constructor() {
    /** @type {any[]} 原始块（单元格未序列化） */
    this.blocks = [];
  }

  /**
   * 追加一个输出块。
   * @param {{type: string}&Record<string, any>} block
   */
  push(block) {
    if (!block || typeof block !== "object" || typeof block.type !== "string") {
      throw new TypeError("invalid output block");
    }
    this.blocks.push(block);
  }
}

/**
 * 任意值 → 展示文本（dv.header/paragraph/span/el 的 content、table 表头）。
 * @param {any} value
 * @param {any} lux luxon 适配层
 * @returns {string}
 */
export function toText(value, lux) {
  if (value === null || value === undefined) return "";
  const t = typeof value;
  if (t === "string") return value;
  if (t === "number" || t === "boolean" || t === "bigint") return String(value);
  if (t === "symbol") return "";
  if (t === "function") return "function";
  const cell = serializeValue(value, lux);
  if (cell === null || cell === undefined) return "";
  if (typeof cell === "string") return cell;
  if (typeof cell === "object") {
    switch (cell.type) {
      case "date": return cell.value;
      case "duration": return cell.display;
      case "link": return `[[${cell.display || cell.path || ""}]]`;
      case "task": return cell.text;
      case "json": return cell.text;
      default: return String(cell);
    }
  }
  return String(cell);
}

/**
 * 序列化单个输出块为协议 Result。
 * @param {any} block
 * @param {any} lux
 * @returns {any}
 */
function serializeBlock(block, lux) {
  switch (block.type) {
    case "table": {
      const headers = Array.isArray(block.headers) ? block.headers : [];
      const rows = Array.isArray(block.rows) ? block.rows : [];
      return {
        type: "table",
        headers: headers.map((h) => toText(h, lux)),
        rows: rows.map((row) => {
          const cells = Array.isArray(row) ? Array.from(row) : [row];
          return cells.map((c) => serializeValue(c, lux));
        }),
      };
    }
    case "list": {
      const items = Array.isArray(block.items) ? Array.from(block.items) : [];
      return { type: "list", items: items.map((c) => serializeValue(c, lux)) };
    }
    case "task": {
      const items = Array.isArray(block.items) ? block.items : [];
      return {
        type: "task",
        items: items.map((t) => ({
          text: t && typeof t.text === "string" ? t.text : String(t?.text ?? ""),
          completed: !!(t && t.completed),
          path: t && typeof t.path === "string" ? t.path : null,
          line: t && Number.isInteger(t.line) ? t.line : null,
        })),
      };
    }
    case "header":
      return {
        type: "header",
        level: Number.isInteger(block.level) ? block.level : 1,
        text: typeof block.text === "string" ? block.text : toText(block.text, lux),
      };
    case "paragraph":
    case "span":
      return { type: block.type, text: typeof block.text === "string" ? block.text : toText(block.text, lux) };
    case "json":
    case "error":
      return { type: block.type, text: typeof block.text === "string" ? block.text : String(block.text ?? "") };
    default:
      return { type: "error", text: `unknown block type: ${String(block.type)}` };
  }
}

/**
 * 收集器 → 协议 Result（0/1/多块规则见模块 JSDoc）。
 * @param {OutputCollector} collector
 * @param {any} lux luxon 适配层
 * @returns {any} Result
 */
export function buildResult(collector, lux) {
  const blocks = (collector?.blocks ?? []).map((b) => serializeBlock(b, lux));
  if (blocks.length === 0) return { type: "list", items: [] };
  if (blocks.length === 1) return blocks[0];
  return { type: "document", blocks };
}
