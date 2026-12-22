/**
 * Dataview DataArray 子集实现（协议 §5、开发文档 §6.5）。
 *
 * `class DataArray extends Array`：可迭代、spread、下标、`length` 与普通数组
 * 一致；除 `array()` / `join()` 外全部链式方法返回 DataArray。
 *
 * sort 约定（文档化规则）：
 * - `fn` 二元（`fn.length >= 2`）→ 比较器，返回负/零/正；
 * - `fn` 一元 → 键函数，键之间用内置 `compareValues` 比较；
 * - `fn` 省略 → 元素直接用 `compareValues`；
 * - `order` 仅 `"asc"`（缺省）/ `"desc"`，其它值 → RangeError；
 * - 稳定排序（同键保持原相对顺序）；
 * - `null` / `undefined` 恒排最后（desc 下同样最后）；
 * - 混排规则 `compareValues`：双方都是 luxon DateTime（或都是 JS Date）按
 *   时间戳；双方 number 数值比较；双方 string 按码点比较；双方 boolean 按
 *   false < true；其余按类型秩比较——DateTime/Date(0) < number(1) < string(2)
 *   < boolean(3) < 其它(4)，同秩再按字符串比较。
 *
 * @module dataview/data-array
 */

import { getLuxon } from "../adapters/luxon.js";

/**
 * 比较两个非空值（null/undefined 由 sort 外层处理，恒排最后）。
 * @param {any} a
 * @param {any} b
 * @returns {number}
 */
export function compareValues(a, b) {
  const lux = getLuxon();
  const aDT = !!(lux && lux.isDateTime(a));
  const bDT = !!(lux && lux.isDateTime(b));
  const aDate = aDT || isJSDate(a);
  const bDate = bDT || isJSDate(b);
  if (aDate && bDate) return Number(a.valueOf()) - Number(b.valueOf());
  if (typeof a === "number" && typeof b === "number") return a - b;
  if (typeof a === "string" && typeof b === "string") return a < b ? -1 : a > b ? 1 : 0;
  if (typeof a === "boolean" && typeof b === "boolean") return (a ? 1 : 0) - (b ? 1 : 0);
  const ra = rank(a, aDate);
  const rb = rank(b, bDate);
  if (ra !== rb) return ra - rb;
  const sa = String(a);
  const sb = String(b);
  return sa < sb ? -1 : sa > sb ? 1 : 0;
}

/** @param {unknown} v */
function isJSDate(v) {
  return Object.prototype.toString.call(v) === "[object Date]";
}

/** @param {any} v @param {boolean} isDate @returns {number} */
function rank(v, isDate) {
  if (isDate) return 0;
  if (typeof v === "number") return 1;
  if (typeof v === "string") return 2;
  if (typeof v === "boolean") return 3;
  return 4;
}

/**
 * 稳定 JSON 键（对象键排序、循环检测），供 distinct 使用。
 * @param {any} v
 * @param {Set<object>} [ancestors]
 * @returns {string}
 */
export function stableKey(v, ancestors = new Set()) {
  if (v === null) return "null";
  const t = typeof v;
  if (t === "string") return JSON.stringify(v);
  if (t === "number") return `n:${Number.isNaN(v) ? "NaN" : v}`;
  if (t === "boolean") return `b:${v}`;
  if (t === "undefined") return "u";
  if (t === "bigint") return `bi:${v}`;
  if (t === "symbol") return `sy:${String(v)}`;
  if (t === "function") return `fn:${v.name ?? ""}`;
  const lux = getLuxon();
  if (lux && lux.isDateTime(v)) return `dt:${v.isValid ? v.toISO() : "invalid"}`;
  if (lux && lux.isDuration(v)) return `du:${v.isValid ? v.toISO() : "invalid"}`;
  if (isJSDate(v)) return `jd:${v.getTime()}`;
  if (ancestors.has(v)) return "[Circular]";
  ancestors.add(v);
  try {
    if (Array.isArray(v)) return `[${v.map((x) => stableKey(x, ancestors)).join(",")}]`;
    if (v instanceof Map) {
      const entries = Array.from(v.entries())
        .map(([k, x]) => `${stableKey(k, ancestors)}:${stableKey(x, ancestors)}`)
        .sort();
      return `M{${entries.join(",")}}`;
    }
    if (v instanceof Set) return `S{${Array.from(v, (x) => stableKey(x, ancestors)).sort().join(",")}}`;
    const keys = Object.keys(v).sort();
    return `{${keys.map((k) => `${JSON.stringify(k)}:${stableKey(v[k], ancestors)}`).join(",")}}`;
  } finally {
    ancestors.delete(v);
  }
}

/**
 * 按点分路径取值（`"file.folder"`）。
 * @param {any} obj
 * @param {string} path
 * @returns {any}
 */
function getPath(obj, path) {
  let cur = obj;
  for (const part of path.split(".")) {
    if (cur === null || cur === undefined) return undefined;
    cur = cur[part];
  }
  return cur;
}

/**
 * 隐式字段映射的 get 陷阱（Obsidian 语义：`arr.field` 映射访问到每个元素，
 * 如 `dv.pages().file.link` → 每页链接的 DataArray）。
 * 跳过清单：已存在属性直接返回；`then`（Promise 探测）、`toJSON`、
 * `inspect` 等必须保持 undefined，避免破坏 await/JSON 语义。
 */
const IMPLICIT_MAP_SKIP = new Set(["then", "toJSON", "inspect", "constructor", "prototype"]);

/**
 * @param {any} target
 * @param {any} prop
 * @param {any} receiver
 */
function dataArrayGet(target, prop, receiver) {
  if (typeof prop === "symbol" || IMPLICIT_MAP_SKIP.has(prop)) {
    return Reflect.get(target, prop, receiver);
  }
  const existing = Reflect.get(target, prop, receiver);
  if (existing !== undefined || prop in target) {
    // 已存在属性直接返回——包括值为 undefined 的索引（join/迭代会访问它们，
    // 若按“不存在”处理会映射出 DataArray，再经 toString→join 无限递归）。
    return existing;
  }
  // 隐式字段映射：仅当至少一个元素真实拥有该属性时才映射；否则返回 undefined
  // （避免库的鸭子类型探测如 isLuxonDateTime 被误映射成非空 DataArray）。
  let found = false;
  for (const item of target) {
    if (item != null && (typeof item === "object" || typeof item === "function") && prop in item) {
      found = true;
      break;
    }
  }
  if (!found) {
    return undefined;
  }
  return DataArray.from(target, (item) =>
    item != null && (typeof item === "object" || typeof item === "function") ? item[prop] : undefined,
  );
}

/** @type {ProxyHandler<any>} */
const DATA_ARRAY_HANDLER = { get: dataArrayGet };

/**
 * Dataview DataArray。
 */
export class DataArray extends Array {
  constructor(...args) {
    super(...args);
    // Proxy 只拦截 get；内部槽位、instanceof、Array.isArray、species 均不受影响。
    return new Proxy(this, DATA_ARRAY_HANDLER);
  }

  /**
   * 过滤（where 为同义词）。
   * @param {(value: any, index: number) => any} fn
   * @returns {DataArray}
   */
  where(fn) {
    return this.filter(fn);
  }

  /**
   * 排序（非破坏性，返回新 DataArray）。规则见模块 JSDoc。
   * @param {((a: any, b: any) => number)|((v: any) => any)} [fn]
   * @param {"asc"|"desc"} [order]
   * @returns {DataArray}
   * @throws {RangeError} order 非 "asc"/"desc"
   */
  sort(fn, order = "asc") {
    if (order !== "asc" && order !== "desc") {
      throw new RangeError(`DataArray.sort(): order must be "asc" or "desc", got ${JSON.stringify(order)}`);
    }
    const indexed = Array.from(this, (v, i) => ({ v, i }));
    /** @type {(a: any, b: any) => number} */
    let cmp;
    if (fn == null) {
      cmp = (a, b) => compareValues(a, b);
    } else if (typeof fn !== "function") {
      throw new TypeError("DataArray.sort(): fn must be a function");
    } else if (fn.length >= 2) {
      cmp = fn;
    } else {
      cmp = (a, b) => compareValues(fn(a), fn(b));
    }
    indexed.sort((x, y) => {
      const a = x.v;
      const b = y.v;
      const aNull = a === null || a === undefined;
      const bNull = b === null || b === undefined;
      if (aNull || bNull) {
        if (aNull && bNull) return x.i - y.i;
        return aNull ? 1 : -1; // null/undefined 恒排最后（desc 亦然）
      }
      let r = cmp(a, b);
      if (!Number.isFinite(r)) r = 0;
      if (order === "desc") r = -r;
      return r === 0 ? x.i - y.i : r; // 稳定
    });
    return DataArray.from(indexed.map((x) => x.v));
  }

  /**
   * 分组。`keyfn` 为函数或点分属性路径字符串。
   * @param {((v: any) => any)|string} keyfn
   * @returns {DataArray<{key: any, rows: DataArray}>}
   * @throws {TypeError} 参数既非函数也非字符串
   */
  groupBy(keyfn) {
    /** @type {(v: any) => any} */
    let keyOf;
    if (typeof keyfn === "string") {
      keyOf = (v) => getPath(v, keyfn);
    } else if (typeof keyfn === "function") {
      keyOf = keyfn;
    } else {
      throw new TypeError("DataArray.groupBy(): expected a function or property path string");
    }
    const groups = new Map();
    for (const row of this) {
      const k = keyOf(row);
      if (!groups.has(k)) groups.set(k, { key: k, rows: new DataArray() });
      groups.get(k).rows.push(row);
    }
    return DataArray.from(groups.values());
  }

  /**
   * 按稳定 JSON 键去重（保留首次出现）。
   * @returns {DataArray}
   */
  distinct() {
    const seen = new Set();
    const out = new DataArray();
    for (const row of this) {
      const k = stableKey(row);
      if (!seen.has(k)) {
        seen.add(k);
        out.push(row);
      }
    }
    return out;
  }

  /**
   * 取前 n 项。
   * @param {number} n
   * @returns {DataArray}
   * @throws {RangeError} n 非非负整数
   */
  limit(n) {
    if (!Number.isInteger(n) || n < 0) {
      throw new RangeError(`DataArray.limit(): n must be a non-negative integer, got ${n}`);
    }
    return this.slice(0, n);
  }

  /**
   * 第一项（空数组为 undefined）。
   * @returns {any}
   */
  first() {
    return this.length > 0 ? this[0] : undefined;
  }

  /**
   * 最后一项（空数组为 undefined）。
   * @returns {any}
   */
  last() {
    return this.length > 0 ? this[this.length - 1] : undefined;
  }

  /**
   * 转为普通数组副本（不参与链式；返回值不是 DataArray）。
   * @returns {any[]}
   */
  array() {
    return Array.from(this);
  }
}
