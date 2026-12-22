/**
 * DataviewJS dv 对象（协议 §5 严格子集）。
 *
 * 支持集（= dv 自身可枚举方法列表）：pages page current array isArray table
 * list header paragraph span el taskList date duration fileLink。
 *
 * 其余一切 `dv.*`（query execute tryEvaluate view io ds render mdBlocks
 * formatting icon metadata toMarkdown markdownGenerator …）经 Proxy 一律抛
 * `UnsupportedError: dv.xxx() is not implemented in nvim-dataview v1
 * (see docs/api-compatibility.md)`——不静默返回 undefined。
 *
 * 约定：
 * - `dv.date` 无时区 ISO 串按**系统本地时区**解析（luxon fromISO 默认行为，
 *   fallback 相同）；`fmt` 给定时返回 `toFormat(fmt)` 字符串。
 * - `dv.el` 为 Partial：块级标签 → paragraph、行内/未知标签 → span，仅文本化，
 *   opts 忽略。
 * - `dv.pages('"folder"'` 中捕获到空串 → 全部页面（按 brief 约定）。
 *
 * @module dataview/api
 */

import { DataArray } from "./data-array.js";
import { UnsupportedError } from "../utils/errors.js";
import { toText } from "./render.js";
import { LINK_MARK } from "./pages.js";

/** 支持的 dv 键（Proxy 支持集；枚举可见性即此列表）。 */
export const SUPPORTED_DV_KEYS = Object.freeze([
  "pages", "page", "current", "array", "isArray", "table", "list",
  "header", "paragraph", "span", "el", "taskList", "date", "duration",
  "fileLink",
]);

const UNSUPPORTED_SUFFIX = "() is not implemented in nvim-dataview v1 (see docs/api-compatibility.md)";

/** dv.el 块级标签（→ paragraph）。 */
const BLOCK_TAGS = new Set([
  "div", "p", "section", "article", "header", "footer", "main", "aside", "nav",
  "ul", "ol", "li", "dl", "dt", "dd", "table", "thead", "tbody", "tfoot", "tr",
  "td", "th", "caption", "blockquote", "pre", "figure", "figcaption", "form",
  "fieldset", "h1", "h2", "h3", "h4", "h5", "h6",
]);

/** 单位别名 → luxon 规范单位名（"m" 约定为 minutes，见 JSDoc）。 */
const UNIT_ALIASES = new Map(Object.entries({
  year: "years", years: "years", yr: "years", yrs: "years", y: "years",
  quarter: "quarters", quarters: "quarters", q: "quarters",
  month: "months", months: "months", mo: "months", mos: "months",
  week: "weeks", weeks: "weeks", w: "weeks",
  day: "days", days: "days", d: "days",
  hour: "hours", hours: "hours", hr: "hours", hrs: "hours", h: "hours",
  minute: "minutes", minutes: "minutes", min: "minutes", mins: "minutes", m: "minutes",
  second: "seconds", seconds: "seconds", sec: "seconds", secs: "seconds", s: "seconds",
  millisecond: "milliseconds", milliseconds: "milliseconds", ms: "milliseconds", msec: "milliseconds",
}));

/**
 * 跨 realm JS Date 判定。
 * @param {unknown} v
 */
function isJSDate(v) {
  return Object.prototype.toString.call(v) === "[object Date]";
}

/**
 * 单位名归一化；未知返回 null。
 * @param {unknown} unit
 * @returns {string|null}
 */
function normalizeUnit(unit) {
  if (typeof unit !== "string") return null;
  return UNIT_ALIASES.get(unit.trim().toLowerCase()) ?? null;
}

/**
 * 解析时长字符串："7 days" / "1d2h" 简式 / ISO P 串。
 * @param {string} input
 * @param {any} lux
 * @returns {any|null} Duration；无法解析 null
 */
function parseDurationString(input, lux) {
  const t = input.trim();
  if (t === "") return null;
  if (/^P/i.test(t)) return lux.Duration.fromISO(t);
  const spaced = /^(\d+(?:\.\d+)?)\s+([A-Za-z]+)$/.exec(t);
  if (spaced) {
    const u = normalizeUnit(spaced[2]);
    if (u) return lux.Duration.fromObject({ [u]: Number(spaced[1]) });
    return null;
  }
  // 简式 token："1d2h"、"7days"、"1d 2h"（允许空白分隔）。
  const stripped = t.replace(/\s+/g, "");
  const re = /(\d+(?:\.\d+)?)([a-z]+)/gi;
  const obj = {};
  let any = false;
  let last = 0;
  let m;
  while ((m = re.exec(stripped)) !== null) {
    if (m.index !== last) return null;
    last = m.index + m[0].length;
    const u = normalizeUnit(m[2]);
    if (!u) return null;
    obj[u] = (obj[u] ?? 0) + Number(m[1]);
    any = true;
  }
  if (!any || last !== stripped.length) return null;
  return lux.Duration.fromObject(obj);
}

/**
 * 构造 dv 对象。
 * @param {{pages: any[], current: any|null, collector: {push: (b: any) => void}, lux: any}} ctx
 * @returns {any} Proxy 包装的 dv
 */
export function createDv(ctx) {
  const { pages, current, collector, lux } = ctx;
  const allPages = Array.isArray(pages) ? pages : [];

  const target = {
    /**
     * 页面集合。undefined/"" → 全部；`"folder"` → 文件夹前缀；`#tag` → 标签。
     * @param {string} [src]
     * @returns {DataArray}
     */
    pages(src) {
      if (src === undefined || src === "") return DataArray.from(allPages);
      const unsupported = (what) => {
        throw new UnsupportedError(`dv.pages(): unsupported source ${what} in nvim-dataview v1 (see docs/api-compatibility.md)`);
      };
      if (typeof src !== "string") unsupported(typeof src);
      const m = /^"(.*)"$/.exec(src);
      if (m) {
        const folder = m[1];
        if (folder === "") return DataArray.from(allPages);
        return DataArray.from(allPages.filter((p) => {
          const f = p?.file?.folder;
          return typeof f === "string" && (f === folder || f.startsWith(folder + "/"));
        }));
      }
      if (src.startsWith("#")) {
        const tag = src.slice(1);
        return DataArray.from(allPages.filter((p) => Array.isArray(p?.file?.tags) && p.file.tags.includes(tag)));
      }
      unsupported(JSON.stringify(src));
      return DataArray.from([]); // unreachable（unsupported 必抛）
    },

    /**
     * 按精确 id 取页；未命中且不带 .md 时自动补 .md 再试；无 → null。
     * @param {string} path
     * @returns {any|null}
     */
    page(path) {
      if (typeof path !== "string") {
        throw new TypeError(`dv.page(): path must be a string, got ${typeof path}`);
      }
      const hit = allPages.find((p) => p.id === path);
      if (hit) return hit;
      if (!path.endsWith(".md")) {
        const hit2 = allPages.find((p) => p.id === path + ".md");
        if (hit2) return hit2;
      }
      return null;
    },

    /**
     * 当前 buffer 页面；无 → null。
     * @returns {any|null}
     */
    current() {
      return current ?? null;
    },

    /**
     * 转为 DataArray：DataArray 原样、数组转副本、其它包成单元素。
     * @param {any} x
     * @returns {DataArray}
     */
    array(x) {
      if (x instanceof DataArray) return x;
      if (Array.isArray(x)) return DataArray.from(x);
      return DataArray.from([x]);
    },

    /**
     * 是否数组（DataArray 为 Array 子类 → true）。
     * @param {any} x
     * @returns {boolean}
     */
    isArray(x) {
      return Array.isArray(x);
    },

    /**
     * 输出表格；行按 headers长度补齐 ""、超长截断。
     * @param {any[]} headers
     * @param {any[]} rows
     */
    table(headers, rows) {
      if (!Array.isArray(headers)) throw new TypeError("dv.table(): headers must be an array");
      if (!Array.isArray(rows)) throw new TypeError("dv.table(): rows must be an array");
      const hdrs = Array.from(headers);
      const rawRows = Array.from(rows).map((r) => {
        const cells = Array.isArray(r) ? Array.from(r) : [r];
        while (cells.length < hdrs.length) cells.push("");
        if (hdrs.length > 0) cells.length = hdrs.length;
        return cells;
      });
      collector.push({ type: "table", headers: hdrs, rows: rawRows });
    },

    /**
     * 输出列表：单数组参数展开为 items；否则 rest 即 items。
     * @param {...any} args
     */
    list(...args) {
      const items = args.length === 1 && Array.isArray(args[0]) ? Array.from(args[0]) : args;
      collector.push({ type: "list", items });
    },

    /**
     * 输出标题。
     * @param {number} level 1..6 整数
     * @param {any} text
     * @throws {RangeError}
     */
    header(level, text) {
      if (typeof level !== "number" || !Number.isInteger(level) || level < 1 || level > 6) {
        throw new RangeError(`dv.header(): level must be an integer in 1..6, got ${JSON.stringify(level)}`);
      }
      collector.push({ type: "header", level, text: toText(text, lux) });
    },

    /**
     * 输出段落。
     * @param {any} content
     */
    paragraph(content) {
      collector.push({ type: "paragraph", text: toText(content, lux) });
    },

    /**
     * 输出行内文本。
     * @param {any} content
     */
    span(content) {
      collector.push({ type: "span", text: toText(content, lux) });
    },

    /**
     * 元素输出的有限兼容（Partial：仅按文本渲染，opts 忽略）。
     * 块级标签 → paragraph；行内/未知标签 → span。
     * @param {string} tag
     * @param {any} content
     * @param {any} [opts] 忽略
     */
    el(tag, content, opts) {
      void opts;
      if (typeof tag !== "string") throw new TypeError("dv.el(): tag must be a string");
      const text = Array.isArray(content)
        ? content.map((c) => toText(c, lux)).join("")
        : toText(content, lux);
      if (BLOCK_TAGS.has(tag.toLowerCase())) {
        collector.push({ type: "paragraph", text });
      } else {
        collector.push({ type: "span", text });
      }
    },

    /**
     * 当前页任务列表（Result items：{text,completed,path,line}）。
     * @param {boolean} [hide] true → 隐藏已完成
     */
    taskList(hide) {
      const tasks = current?.file && Array.isArray(current.file.tasks) ? current.file.tasks : [];
      const pagePath = typeof current?.file?.path === "string" && current.file.path ? current.file.path : null;
      const items = tasks
        .filter((t) => !(hide === true && t.completed))
        .map((t) => ({
          text: typeof t.text === "string" ? t.text : String(t.text ?? ""),
          completed: !!t.completed,
          path: (typeof t.path === "string" && t.path) || pagePath,
          line: Number.isInteger(t.line) ? t.line : null,
        }));
      collector.push({ type: "task", items });
    },

    /**
     * 构造指向 vault 文件的链接（序列化为协议 Link Cell，渲染 [[display]]）。
     * @param {string} path vault 相对路径（可带 .md）
     * @param {boolean} [embed] 忽略（Partial：本引擎一律渲染 [[name]]）
     * @param {string} [display] 显示名（缺省 = 文件名去扩展名）
     * @returns {{path: string, display: string, embed: boolean}}
     * @throws {TypeError}
     */
    fileLink(path, embed, display) {
      if (typeof path !== "string" || path.length === 0) {
        throw new TypeError("dv.fileLink(): path must be a non-empty string");
      }
      if (embed !== undefined && typeof embed !== "boolean") {
        throw new TypeError("dv.fileLink(): embed must be a boolean");
      }
      if (display !== undefined && typeof display !== "string") {
        throw new TypeError("dv.fileLink(): display must be a string");
      }
      const norm = path.replaceAll("\\", "/");
      const base = norm.split("/").pop() ?? "";
      const obj = {
        path: norm,
        display: display ?? base.replace(/\.md$/i, ""),
        embed: !!embed,
      };
      Object.defineProperty(obj, LINK_MARK, { value: true, enumerable: false });
      // Obsidian Link 语义：toString 返回 [[name]]（join/模板串输出双链文本）。
      Object.defineProperty(obj, "toString", {
        value: () => `[[${obj.display}]]`,
        enumerable: false,
      });
      return obj;
    },

    /**
     * 解析日期。支持：ISO 串、"today"/"now"、DateTime 透传、JS Date、
     * {year,month,day[,hour,minute,second,millisecond]}；fmt → toFormat 字符串。
     * 无时区串按系统本地时区。非法 → TypeError。
     * @param {any} input
     * @param {string} [fmt]
     * @returns {any|string}
     * @throws {TypeError}
     */
    date(input, fmt) {
      if (fmt !== undefined && typeof fmt !== "string") {
        throw new TypeError("dv.date(): fmt must be a string");
      }
      const { DateTime } = lux;
      let dt = null;
      if (lux.isDateTime(input)) {
        dt = input;
      } else if (typeof input === "string") {
        const low = input.trim().toLowerCase();
        if (low === "now") dt = DateTime.now();
        else if (low === "today") dt = DateTime.now().startOf("day");
        else {
          dt = DateTime.fromISO(input.trim());
          if (!dt.isValid) dt = null;
        }
      } else if (isJSDate(input)) {
        dt = DateTime.fromJSDate(input);
        if (!dt.isValid) dt = null;
      } else if (input && typeof input === "object" && typeof input.year === "number") {
        dt = DateTime.fromObject(input);
        if (!dt.isValid) dt = null;
      }
      if (!dt) {
        const desc = input === null ? "null" : typeof input === "object" ? JSON.stringify(input) ?? typeof input : String(input);
        throw new TypeError(`dv.date(): cannot convert ${desc} to a date`);
      }
      if (fmt !== undefined) return dt.toFormat(fmt);
      return dt;
    },

    /**
     * 解析时长。支持："7 days"、"1d2h" 简式、{days:2}、ISO P 串、
     * 数字 + unit、Duration 透传；非法 → TypeError。
     * @param {any} input
     * @param {string} [unit]
     * @returns {any}
     * @throws {TypeError}
     */
    duration(input, unit) {
      const { Duration } = lux;
      let d = null;
      if (lux.isDuration(input)) {
        d = input;
      } else if (typeof input === "number") {
        const u = normalizeUnit(unit);
        if (!Number.isFinite(input)) throw new TypeError("dv.duration(): input number must be finite");
        if (!u) throw new TypeError(`dv.duration(): unit required (or unknown) for numeric input, got ${JSON.stringify(unit)}`);
        d = Duration.fromObject({ [u]: input });
      } else if (typeof input === "string") {
        if (unit !== undefined) {
          const n = Number(input.trim());
          const u = normalizeUnit(unit);
          if (!Number.isFinite(n) || !u) {
            throw new TypeError(`dv.duration(): cannot convert ${JSON.stringify(input)} with unit ${JSON.stringify(unit)}`);
          }
          d = Duration.fromObject({ [u]: n });
        } else {
          d = parseDurationString(input, lux);
        }
      } else if (input && typeof input === "object") {
        try {
          d = Duration.fromDurationLike(input);
        } catch {
          d = null;
        }
      }
      if (!d || !d.isValid) {
        const desc = input === null ? "null" : typeof input === "object" ? JSON.stringify(input) ?? typeof input : String(input);
        throw new TypeError(`dv.duration(): cannot convert ${desc} to a duration`);
      }
      return d;
    },
  };

  return new Proxy(target, {
    get(t, prop, receiver) {
      if (typeof prop === "symbol") return Reflect.get(t, prop, receiver);
      if (prop in t) return Reflect.get(t, prop, receiver);
      throw new UnsupportedError(`dv.${prop}${UNSUPPORTED_SUFFIX}`);
    },
    set() {
      throw new UnsupportedError(`dv assignment is not supported in nvim-dataview v1 (see docs/api-compatibility.md)`);
    },
    has(t, prop) {
      return Reflect.has(t, prop);
    },
    ownKeys(t) {
      return Reflect.ownKeys(t);
    },
    getOwnPropertyDescriptor(t, prop) {
      return Reflect.getOwnPropertyDescriptor(t, prop);
    },
  });
}
