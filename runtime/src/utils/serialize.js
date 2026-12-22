/**
 * 协议 §4.1 Cell 序列化。
 *
 * 规则（与 docs/protocol.md §4.1 一致）：
 * - luxon DateTime → DateVal（纯日期 → "YYYY-MM-DD"；带时分秒 → "YYYY-MM-DDTHH:mm:ss"，
 *   抑制毫秒、不带时区偏移，与协议示例一致）
 * - luxon Duration → DurationVal `{value: toISO(), display: toHuman()}`
 * - Page 视图（Symbol 标记）→ Link `{path: id, display: file.name}`
 * - Task（Symbol 标记）→ TaskVal `{text, completed, path}`
 * - DataArray / 数组 → Cell[]（递归）
 * - Map / 普通对象 → JsonText（键排序、深度/循环检测 → "[Circular]" / "[MaxDepth]"）
 * - 函数 → "function"；JS Date → DateVal；undefined/null → null
 * - symbol 值 → null（对象中的 symbol 键天然被 JSON 跳过）
 * - 非有限数字（NaN/±Infinity）→ null（JSON 无对应表示）
 *
 * @module utils/serialize
 */

import { getLuxon } from "../adapters/luxon.js";
import { PAGE_MARK, LINK_MARK } from "../dataview/pages.js";
import { TASK_MARK } from "../dataview/tasks.js";

/** 单元格递归深度上限（超出 → JsonText "[MaxDepth]"）。 */
const MAX_CELL_DEPTH = 32;
/** JsonText 规范化深度上限。 */
const MAX_JSON_DEPTH = 64;

/**
 * 判断跨 realm 的 JS Date。
 * @param {unknown} v
 * @returns {boolean}
 */
function isJSDate(v) {
  return Object.prototype.toString.call(v) === "[object Date]";
}

/**
 * luxon DateTime → DateVal。
 * @param {any} dt
 * @returns {{type:"date", value:string}|null}
 */
function dateCell(dt) {
  if (!dt || !dt.isValid) return null;
  if (dt.hour === 0 && dt.minute === 0 && dt.second === 0 && dt.millisecond === 0) {
    const d = dt.toISODate();
    return d ? { type: "date", value: d } : null;
  }
  const iso = dt.toISO({ suppressMilliseconds: true, includeOffset: false });
  return iso ? { type: "date", value: iso } : null;
}

/**
 * luxon Duration → DurationVal。
 * @param {any} dur
 * @returns {{type:"duration", value:string, display:string}}
 */
function durationCell(dur) {
  return { type: "duration", value: dur.toISO(), display: dur.toHuman() };
}

/**
 * 递归序列化为协议 Cell。
 * @param {any} value
 * @param {any} [lux] luxon 适配层（缺省取已加载实例）
 * @param {number} [depth]
 * @param {WeakSet<object>} [seen]
 * @returns {any} Cell
 */
export function serializeValue(value, lux = getLuxon(), depth = 0, seen = new WeakSet()) {
  if (value === null || value === undefined) return null;
  const t = typeof value;
  if (t === "string") return value;
  if (t === "boolean") return value;
  if (t === "number") return Number.isFinite(value) ? value : null;
  if (t === "bigint") return String(value);
  if (t === "symbol") return null;
  if (t === "function") return "function";

  if (lux) {
    if (lux.isDateTime(value)) return dateCell(value);
    if (lux.isDuration(value)) return durationCell(value);
  }
  if (isJSDate(value)) {
    if (lux) {
      const dt = lux.DateTime.fromJSDate(value);
      if (dt.isValid) return dateCell(dt);
    }
    return null;
  }
  // Page 视图 / Task：内部 Symbol 标记（见 dataview/pages.js、dataview/tasks.js）。
  if (value[PAGE_MARK] === true) {
    return {
      type: "link",
      path: typeof value.id === "string" ? value.id : "",
      display: value.file && typeof value.file.name === "string" ? value.file.name : "",
    };
  }
  if (value[TASK_MARK] === true) {
    return {
      type: "task",
      text: typeof value.text === "string" ? value.text : String(value.text ?? ""),
      completed: !!value.completed,
      path: typeof value.path === "string" ? value.path : null,
    };
  }
  // dv.fileLink 返回值（Symbol 标记）→ Link Cell。
  if (value[LINK_MARK] === true) {
    return {
      type: "link",
      path: typeof value.path === "string" ? value.path : "",
      display: typeof value.display === "string" ? value.display : "",
    };
  }
  if (depth > MAX_CELL_DEPTH) return { type: "json", text: "[MaxDepth]" };
  if (seen.has(value)) return { type: "json", text: "[Circular]" };

  if (Array.isArray(value)) {
    seen.add(value);
    const out = Array.from(value, (v) => serializeValue(v, lux, depth + 1, seen));
    seen.delete(value);
    return out;
  }
  if (value instanceof Map) {
    const obj = {};
    for (const [k, v] of value) obj[typeof k === "string" ? k : String(k)] = v;
    return { type: "json", text: canonicalText(obj, lux) };
  }
  if (value instanceof Set) {
    return { type: "json", text: canonicalText(Array.from(value), lux) };
  }
  // 普通对象（含类实例）→ JsonText。
  return { type: "json", text: canonicalText(value, lux) };
}

/**
 * 规范化 JSON 文本：键排序、循环检测、深度上限。
 * 行为对齐 `JSON.stringify`（函数/symbol 属性省略、数组内 undefined → null、
 * BigInt → 字符串），保证输出始终是合法 JSON。
 * @param {any} value
 * @param {any} [lux]
 * @returns {string}
 */
export function canonicalText(value, lux = getLuxon()) {
  const seen = new Set();
  const out = canonicalize(value, lux, seen, 0);
  const text = JSON.stringify(out === undefined ? null : out);
  return text === undefined ? "null" : text;
}

/**
 * @param {any} v
 * @param {any} lux
 * @param {Set<object>} seen 祖先链（非全量引用，兄弟重复引用不误判）
 * @param {number} depth
 * @returns {any} JSON 兼容值；undefined 表示“省略”
 */
function canonicalize(v, lux, seen, depth) {
  if (v === null) return null;
  const t = typeof v;
  if (t === "string") return v;
  if (t === "boolean") return v;
  if (t === "number") return Number.isFinite(v) ? v : null;
  if (t === "bigint") return String(v);
  if (t === "undefined" || t === "function" || t === "symbol") return undefined;
  if (depth > MAX_JSON_DEPTH) return "[MaxDepth]";

  if (isJSDate(v)) return Number.isNaN(v.getTime()) ? null : v.toISOString();
  if (lux && lux.isDateTime(v)) return v.isValid ? v.toISO() : null;
  if (lux && lux.isDuration(v)) return v.isValid ? v.toISO() : null;
  if (v instanceof Map) {
    const obj = {};
    for (const [k, val] of v) obj[typeof k === "string" ? k : String(k)] = val;
    return canonicalize(obj, lux, seen, depth);
  }
  if (v instanceof Set) return canonicalize(Array.from(v), lux, seen, depth);

  if (Array.isArray(v)) {
    if (seen.has(v)) return "[Circular]";
    seen.add(v);
    const out = v.map((x) => {
      const c = canonicalize(x, lux, seen, depth + 1);
      return c === undefined ? null : c;
    });
    seen.delete(v);
    return out;
  }

  // 对象：先走 toJSON（Date/luxon/自定义对象与 JSON.stringify 语义一致）。
  if (typeof v.toJSON === "function") {
    try {
      return canonicalize(v.toJSON(), lux, seen, depth);
    } catch {
      return String(v);
    }
  }
  if (seen.has(v)) return "[Circular]";
  seen.add(v);
  const out = {};
  for (const key of Object.keys(v).sort()) {
    const c = canonicalize(v[key], lux, seen, depth + 1);
    if (c !== undefined) out[key] = c;
  }
  seen.delete(v);
  return out;
}
