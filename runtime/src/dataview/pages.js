/**
 * Page ingest：协议 §3 Page JSON → 运行时页面视图。
 *
 * 视图形状：`{ file: {...}, ...fields, id }`——frontmatter 字段平铺在顶层
 * （`p.status` 可直接访问），`file` 与 `id` 由运行时权威生成（契约要求索引层
 * 已丢弃 frontmatter 的 `file` 键，此处仅防冲突）。
 *
 * 日期/时长归一化（递归遍历 fields）：
 * - `{type:"date", value:"<ISO>"}` → luxon DateTime（序列化回 DateVal）；
 * - `{type:"duration", value:"<P串>"}` → luxon Duration；
 * - 非法值**原样保留**并向 stderr 打 warn（不抛错，协议 §3 规则 5）。
 * `file.ctime/mtime`（Unix 秒）转 DateTime——遵循 Obsidian；其余 file 字段不动。
 *
 * 视图挂非枚举 `PAGE_MARK` 供序列化识别为 Page → Link。
 *
 * @module dataview/pages
 */

import { buildFileView } from "./file.js";

/** 页面视图内部标记（非枚举 Symbol）。 */
export const PAGE_MARK = Symbol.for("nvim-dataview.page");

/** dv.fileLink 返回值的内部标记（非枚举 Symbol，序列化为协议 Link Cell）。 */
export const LINK_MARK = Symbol.for("nvim-dataview.filelink");

/** 递归转换深度上限。 */
const MAX_CONVERT_DEPTH = 32;

/**
 * 向 stderr 打警告（带运行时前缀；worker 内禁止 console.log——stdout 只允许协议行）。
 * @param {string} msg
 */
function warn(msg) {
  try {
    process.stderr.write(`[nvim-dataview] ${msg}\n`);
  } catch {
    // stderr 不可用时忽略
  }
}

/**
 * ingest 单个页面。
 * @param {any} raw Page JSON
 * @param {any} lux luxon 适配层
 * @returns {any|null} 页面视图；入参非对象时 null
 */
export function ingestPage(raw, lux) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const id = typeof raw.id === "string" ? raw.id : "";
  const file = buildFileView(raw.file, id, lux);

  /** @type {any} */
  const view = {};
  const fields = raw.fields;
  if (fields && typeof fields === "object" && !Array.isArray(fields)) {
    for (const key of Object.keys(fields)) {
      view[key] = convertValue(fields[key], lux, `fields.${key}`, 0);
    }
  }
  // file / id 权威（平铺顺序：fields 在前，file/id 覆盖同名键）。
  view.file = file;
  view.id = id || file.path;
  // Obsidian 隐式字段 file.link：Link 对象（toString → [[name]]，序列化 → Link Cell）。
  const fileLink = { path: view.id, display: file.name, embed: false };
  Object.defineProperty(fileLink, LINK_MARK, { value: true, enumerable: false });
  Object.defineProperty(fileLink, "toString", {
    value: () => `[[${fileLink.display}]]`,
    enumerable: false,
  });
  file.link = fileLink;
  Object.defineProperty(view, PAGE_MARK, { value: true, enumerable: false, configurable: false });
  return view;
}

/**
 * ingest 页面数组（逐项校验，非对象项跳过）。
 * @param {any} rawPages
 * @param {any} lux
 * @returns {any[]}
 */
export function ingestPages(rawPages, lux) {
  if (!Array.isArray(rawPages)) return [];
  const out = [];
  for (const item of rawPages) {
    const view = ingestPage(item, lux);
    if (view) out.push(view);
  }
  return out;
}

/**
 * 递归转换 `{type:"date"}` / `{type:"duration"}` 标记；非法值原样保留 + warn。
 * @param {any} v
 * @param {any} lux
 * @param {string} path 诊断用路径
 * @param {number} depth
 * @returns {any}
 */
function convertValue(v, lux, path, depth) {
  if (depth > MAX_CONVERT_DEPTH) return v;
  if (Array.isArray(v)) {
    return v.map((x, i) => convertValue(x, lux, `${path}[${i}]`, depth + 1));
  }
  if (!v || typeof v !== "object") return v;

  if (v.type === "date") {
    if (typeof v.value !== "string") {
      warn(`invalid date marker at ${path}: missing string value`);
      return v;
    }
    const dt = lux.DateTime.fromISO(v.value);
    if (!dt.isValid) {
      warn(`invalid date value at ${path}: ${JSON.stringify(v.value)}`);
      return v;
    }
    return dt;
  }
  if (v.type === "duration") {
    if (typeof v.value !== "string") {
      warn(`invalid duration marker at ${path}: missing string value`);
      return v;
    }
    const dur = lux.Duration.fromISO(v.value);
    if (!dur.isValid) {
      warn(`invalid duration value at ${path}: ${JSON.stringify(v.value)}`);
      return v;
    }
    return dur;
  }
  // 普通嵌套对象：保留键序递归转换。
  const out = {};
  for (const key of Object.keys(v)) {
    out[key] = convertValue(v[key], lux, `${path}.${key}`, depth + 1);
  }
  return out;
}
