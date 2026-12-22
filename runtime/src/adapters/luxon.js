/**
 * luxon 适配层。
 *
 * 优先 `await import("luxon")`（npm 模式，`mode:"npm"`）；导入失败时回退到
 * 内置最小实现（`mode:"fallback"`），覆盖本运行时实际用到的子集：
 *
 * - DateTime：`fromISO` / `fromJSDate` / `fromObject` / `now` / `invalid` /
 *   `isDateTime`，实例方法 `toISO` / `toISODate` / `toFormat`（yyyy MM dd HH mm
 *   ss LLL LLLL EEEE 等常用 token，英文月份/星期）/ `plus` / `minus` /
 *   `diff` / `startOf` / `valueOf` / 比较运算符 / `isValid` 及常用取值 getter。
 * - Duration：`fromISO` / `fromDurationLike` / `fromObject` / `fromMillis` /
 *   `shiftTo` / `toHuman` / `toISO` / `toMillis` / `values`（getter，与 npm
 *   luxon 一致，仅包含已设置的单位）/ `isValid`。
 *
 * fallback 近似约定（与 npm luxon 的差异，已知缺口）：
 * - 仅支持系统本地时区或 ISO 串自带的数值偏移；不实现 IANA 时区名。
 * - 时长换算使用固定长度单位：year=365d、quarter=90d、month=30d、week=7d。
 * - `toHuman()` 固定英文输出（npm luxon 跟随系统 locale）。
 *
 * 加载结果同时供 `hello` 响应如实上报 `luxon: "npm" | "fallback"`。
 *
 * @module adapters/luxon
 */

/** @typedef {"npm"|"fallback"} LuxonMode */

/**
 * @typedef {object} LuxonAdapter
 * @property {LuxonMode} mode 实际生效的模式
 * @property {any} DateTime DateTime 构造器/命名空间
 * @property {any} Duration Duration 构造器/命名空间
 * @property {(v: unknown) => boolean} isDateTime 判断 luxon DateTime（含 fallback）
 * @property {(v: unknown) => boolean} isDuration 判断 luxon Duration（含 fallback）
 */

/** @type {LuxonAdapter|null} */
let adapter = null;
/** @type {Promise<LuxonAdapter>|null} */
let loading = null;

/**
 * 加载 luxon 适配层（幂等）。npm 导入失败时回退到内置实现。
 * @returns {Promise<LuxonAdapter>}
 */
export function loadLuxon() {
  if (adapter) return Promise.resolve(adapter);
  if (!loading) {
    loading = (async () => {
      try {
        const lux = await import("luxon");
        return /** @type {LuxonAdapter} */ ({
          mode: "npm",
          DateTime: lux.DateTime,
          Duration: lux.Duration,
          isDateTime: (v) => lux.DateTime.isDateTime(v),
          isDuration: (v) => lux.Duration.isDuration(v),
        });
      } catch {
        // 依赖缺失或加载失败：如实降级，hello 中上报 "fallback"。
        return createFallbackAdapter();
      }
    })().then((a) => {
      adapter = a;
      return a;
    });
  }
  return loading;
}

/**
 * 返回已加载的适配层；未加载时返回 null（调用方需先 `await loadLuxon()`）。
 * @returns {LuxonAdapter|null}
 */
export function getLuxon() {
  return adapter;
}

/**
 * 构造内置 fallback 适配层（供加载失败时使用，也供单元测试直接验证子集）。
 * @returns {LuxonAdapter}
 */
export function createFallbackAdapter() {
  const DAY = 86400000;
  const UNIT_MS = {
    years: 365 * DAY,
    quarters: 90 * DAY,
    months: 30 * DAY,
    weeks: 7 * DAY,
    days: DAY,
    hours: 3600000,
    minutes: 60000,
    seconds: 1000,
    milliseconds: 1,
  };
  const UNIT_NAMES = Object.keys(UNIT_MS);

  /** @param {number} y @param {number} mo @param {number} d @param {number} h @param {number} mi @param {number} s @param {number} ms */
  function localMs(y, mo, d, h, mi, s, ms) {
    const date = new Date(0);
    date.setFullYear(y, mo - 1, d);
    date.setHours(h, mi, s, ms);
    return date.getTime();
  }

  /** @param {number} y @param {number} mo @param {number} d @param {number} h @param {number} mi @param {number} s @param {number} ms @param {number} offMin */
  function utcMs(y, mo, d, h, mi, s, ms, offMin) {
    const date = new Date(0);
    date.setUTCFullYear(y, mo - 1, d);
    date.setUTCHours(h, mi, s, ms);
    return date.getTime() - offMin * 60000;
  }

  /** @param {number} n @param {number} width */
  function pad(n, width) {
    return String(Math.abs(n)).padStart(width, "0");
  }

  const MONTHS_SHORT = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const MONTHS_LONG = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"];
  const WEEKDAYS_SHORT = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
  const WEEKDAYS_LONG = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"];

  class FallbackDateTime {
    /**
     * @param {number} ms epoch 毫秒
     * @param {number|null} off 分钟偏移；null = 系统本地时区
     * @param {boolean} valid
     * @param {string|null} invalidReason
     */
    constructor(ms, off, valid, invalidReason) {
      this._ms = ms;
      this._off = off;
      this.isValid = valid;
      this.invalidReason = invalidReason;
    }

    /** @param {string} reason */
    static invalid(reason) {
      return new FallbackDateTime(NaN, null, false, reason);
    }

    /** @param {unknown} o */
    static isDateTime(o) {
      return o instanceof FallbackDateTime || (!!o && o.isLuxonDateTime === true);
    }

    /** @param {string} text */
    static fromISO(text) {
      if (typeof text !== "string") return FallbackDateTime.invalid("not a string");
      const m = /^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?)?(Z|([+-])(\d{2}):?(\d{2}))?$/.exec(text.trim());
      if (!m) return FallbackDateTime.invalid(`invalid ISO date: ${text}`);
      const y = Number(m[1]);
      const mo = Number(m[2]);
      const d = Number(m[3]);
      const h = m[4] !== undefined ? Number(m[4]) : 0;
      const mi = m[5] !== undefined ? Number(m[5]) : 0;
      const s = m[6] !== undefined ? Number(m[6]) : 0;
      const frac = m[7] !== undefined ? Number((m[7] + "000").slice(0, 3)) : 0;
      let ms;
      let off = null;
      if (m[8] !== undefined) {
        const sign = m[9] === "-" ? -1 : 1;
        off = sign * (Number(m[10]) * 60 + Number(m[11]));
        ms = utcMs(y, mo, d, h, mi, s, frac, off);
      } else {
        ms = localMs(y, mo, d, h, mi, s, frac);
      }
      if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59 || s > 60) {
        return FallbackDateTime.invalid(`invalid ISO date components: ${text}`);
      }
      // 溢出回卷检测（如 2026-02-30 → 3 月 2 日）。
      const chk = new Date(ms + (off === null ? 0 : off * 60000));
      const cy = off === null ? chk.getFullYear() : chk.getUTCFullYear();
      const cmo = (off === null ? chk.getMonth() : chk.getUTCMonth()) + 1;
      const cd = off === null ? chk.getDate() : chk.getUTCDate();
      if (cy !== y || cmo !== mo || cd !== d) return FallbackDateTime.invalid(`invalid ISO date: ${text}`);
      return new FallbackDateTime(ms, off, true, null);
    }

    /** @param {Date} date */
    static fromJSDate(date) {
      if (Object.prototype.toString.call(date) !== "[object Date]") return FallbackDateTime.invalid("not a Date");
      const t = date.getTime();
      if (Number.isNaN(t)) return FallbackDateTime.invalid("invalid Date");
      return new FallbackDateTime(t, null, true, null);
    }

    /**
     * @param {{year?: number, month?: number, day?: number, hour?: number, minute?: number, second?: number, millisecond?: number}} obj
     */
    static fromObject(obj) {
      if (!obj || typeof obj !== "object" || typeof obj.year !== "number") {
        return FallbackDateTime.invalid("fromObject requires a numeric year");
      }
      const y = obj.year;
      const mo = obj.month ?? 1;
      const d = obj.day ?? 1;
      const h = obj.hour ?? 0;
      const mi = obj.minute ?? 0;
      const s = obj.second ?? 0;
      const ms = obj.millisecond ?? 0;
      if (mo < 1 || mo > 12 || d < 1 || d > 31 || h < 0 || h > 23 || mi < 0 || mi > 59 || s < 0 || s > 59 || ms < 0 || ms > 999) {
        return FallbackDateTime.invalid("fromObject component out of range");
      }
      const t = localMs(y, mo, d, h, mi, s, ms);
      const chk = new Date(t);
      if (chk.getFullYear() !== y || chk.getMonth() + 1 !== mo || chk.getDate() !== d) {
        return FallbackDateTime.invalid("fromObject components overflow");
      }
      return new FallbackDateTime(t, null, true, null);
    }

    static now() {
      return FallbackDateTime.fromJSDate(new Date());
    }

    get isLuxonDateTime() {
      return true;
    }

    /** @returns {number} 年（本地或自带偏移下的表示） */
    get year() { return this._c().y; }
    get month() { return this._c().mo; }
    get day() { return this._c().d; }
    get hour() { return this._c().h; }
    get minute() { return this._c().mi; }
    get second() { return this._c().s; }
    get millisecond() { return this._c().ms; }

    /** @returns {{y:number,mo:number,d:number,h:number,mi:number,s:number,ms:number}} */
    _c() {
      const date = this._off === null ? new Date(this._ms) : new Date(this._ms + this._off * 60000);
      const y = this._off === null ? date.getFullYear() : date.getUTCFullYear();
      const mo = this._off === null ? date.getMonth() + 1 : date.getUTCMonth() + 1;
      const d = this._off === null ? date.getDate() : date.getUTCDate();
      const h = this._off === null ? date.getHours() : date.getUTCHours();
      const mi = this._off === null ? date.getMinutes() : date.getUTCMinutes();
      const s = this._off === null ? date.getSeconds() : date.getUTCSeconds();
      const ms = this._off === null ? date.getMilliseconds() : date.getUTCMilliseconds();
      return { y, mo, d, h, mi, s, ms };
    }

    valueOf() {
      return this._ms;
    }

    toMillis() {
      return this._ms;
    }

    /**
     * @param {{suppressMilliseconds?: boolean, suppressSeconds?: boolean, includeOffset?: boolean}} [opts]
     * @returns {string|null}
     */
    toISO(opts = {}) {
      if (!this.isValid) return null;
      const { suppressMilliseconds = false, suppressSeconds = false, includeOffset = true } = opts;
      const c = this._c();
      let out = `${String(c.y).padStart(4, "0")}-${pad(c.mo, 2)}-${pad(c.d, 2)}T${pad(c.h, 2)}:${pad(c.mi, 2)}`;
      const showSeconds = !(suppressSeconds && c.s === 0 && (suppressMilliseconds || c.ms === 0));
      if (showSeconds) {
        out += `:${pad(c.s, 2)}`;
        if (!suppressMilliseconds && c.ms !== 0) out += `.${pad(c.ms, 3)}`;
      }
      if (includeOffset) {
        const off = this._off !== null ? this._off : -new Date(this._ms).getTimezoneOffset();
        const sign = off < 0 ? "-" : "+";
        out += `${sign}${pad(Math.trunc(off / 60), 2)}:${pad(Math.trunc(off % 60), 2)}`;
      }
      return out;
    }

    /** @returns {string|null} */
    toISODate() {
      if (!this.isValid) return null;
      const c = this._c();
      return `${String(c.y).padStart(4, "0")}-${pad(c.mo, 2)}-${pad(c.d, 2)}`;
    }

    /** @param {string} fmt @returns {string} */
    toFormat(fmt) {
      if (!this.isValid) return "";
      const c = this._c();
      const table = {
        yyyy: String(c.y).padStart(4, "0"),
        MM: pad(c.mo, 2),
        dd: pad(c.d, 2),
        HH: pad(c.h, 2),
        mm: pad(c.mi, 2),
        ss: pad(c.s, 2),
        LLL: MONTHS_SHORT[c.mo - 1],
        LLLL: MONTHS_LONG[c.mo - 1],
        EEE: WEEKDAYS_SHORT[new Date(this._ms + (this._off ?? -new Date(this._ms).getTimezoneOffset()) * 60000).getUTCDay()],
        EEEE: WEEKDAYS_LONG[new Date(this._ms + (this._off ?? -new Date(this._ms).getTimezoneOffset()) * 60000).getUTCDay()],
      };
      return fmt.replace(/yyyy|LLLL|EEEE|LLL|EEE|MM|dd|HH|mm|ss/g, (tok) => table[tok] ?? tok);
    }

    /** @param {any} dur @returns {FallbackDateTime} */
    plus(dur) {
      if (!this.isValid) return this;
      return new FallbackDateTime(this._ms + durationToMillis(dur), this._off, true, null);
    }

    /** @param {any} dur @returns {FallbackDateTime} */
    minus(dur) {
      if (!this.isValid) return this;
      return new FallbackDateTime(this._ms - durationToMillis(dur), this._off, true, null);
    }

    /**
     * @param {FallbackDateTime} other
     * @param {string} [unit]
     * @returns {FallbackDuration}
     */
    diff(other, unit = "milliseconds") {
      const delta = this._ms - other._ms;
      if (!UNIT_MS[unit]) throw new RangeError(`unknown unit: ${unit}`);
      return FallbackDuration.fromObject({ [unit]: delta / UNIT_MS[unit] });
    }

    /** @param {string} unit @returns {FallbackDateTime} */
    startOf(unit) {
      if (!this.isValid) return this;
      const c = this._c();
      let { y, mo, d, h, mi, s, ms } = c;
      switch (unit) {
        case "year": mo = 1; d = 1; h = 0; mi = 0; s = 0; ms = 0; break;
        case "month": d = 1; h = 0; mi = 0; s = 0; ms = 0; break;
        case "day": h = 0; mi = 0; s = 0; ms = 0; break;
        case "hour": mi = 0; s = 0; ms = 0; break;
        case "minute": s = 0; ms = 0; break;
        case "second": ms = 0; break;
        default: throw new RangeError(`unsupported startOf unit: ${unit}`);
      }
      const t = this._off === null ? localMs(y, mo, d, h, mi, s, ms) : utcMs(y, mo, d, h, mi, s, ms, this._off);
      return new FallbackDateTime(t, this._off, true, null);
    }

    /** @param {FallbackDateTime} other */
    equals(other) {
      return FallbackDateTime.isDateTime(other) && other.isValid && other.valueOf() === this._ms;
    }

    toString() {
      return this.toISO() ?? "Invalid DateTime";
    }

    toJSON() {
      return this.toISO();
    }
  }

  /**
   * 把任意“时长样”值转为毫秒数（fallback Duration / 普通对象 / 数字）。
   * @param {any} dur
   * @returns {number}
   */
  function durationToMillis(dur) {
    if (dur == null) return 0;
    if (typeof dur === "number") return dur;
    if (typeof dur.toMillis === "function") return dur.toMillis();
    const obj = FallbackDuration.fromDurationLike(dur);
    if (!obj.isValid) throw new TypeError("invalid duration");
    return obj.toMillis();
  }

  class FallbackDuration {
    /** @param {Record<string, number>} values @param {boolean} [valid] */
    constructor(values, valid = true) {
      this._values = { ...values };
      this.isValid = valid;
    }

    /** @param {string} reason */
    static invalid(reason) {
      const d = new FallbackDuration({}, false);
      d.invalidReason = reason;
      return d;
    }

    /** @param {unknown} o */
    static isDuration(o) {
      return o instanceof FallbackDuration || (!!o && o.isLuxonDuration === true);
    }

    /**
     * @param {Record<string, number>} obj
     * @returns {FallbackDuration}
     */
    static fromObject(obj) {
      if (!obj || typeof obj !== "object") return FallbackDuration.invalid("not an object");
      const out = {};
      for (const [k, v] of Object.entries(obj)) {
        if (!UNIT_MS[k]) return FallbackDuration.invalid(`unknown unit: ${k}`);
        if (typeof v !== "number" || !Number.isFinite(v)) return FallbackDuration.invalid(`non-numeric value for ${k}`);
        out[k] = v;
      }
      if (Object.keys(out).length === 0) return FallbackDuration.invalid("empty duration");
      return new FallbackDuration(out);
    }

    /**
     * 解析 ISO-8601 duration（`P1DT2H`、`-P3D` 等）。
     * @param {string} text
     * @returns {FallbackDuration}
     */
    static fromISO(text) {
      if (typeof text !== "string") return FallbackDuration.invalid("not a string");
      const m = /^(-)?P(?:(\d+(?:\.\d+)?)Y)?(?:(\d+(?:\.\d+)?)Q)?(?:(\d+(?:\.\d+)?)M)?(?:(\d+(?:\.\d+)?)W)?(?:(\d+(?:\.\d+)?)D)?(?:T(?:(\d+(?:\.\d+)?)H)?(?:(\d+(?:\.\d+)?)M)?(?:(\d+(?:\.\d+)?)S)?)?$/.exec(text.trim());
      if (!m) return FallbackDuration.invalid(`invalid ISO duration: ${text}`);
      const sign = m[1] === "-" ? -1 : 1;
      const map = [
        ["years", m[2]], ["quarters", m[3]], ["months", m[4]], ["weeks", m[5]],
        ["days", m[6]], ["hours", m[7]], ["minutes", m[8]], ["seconds", m[9]],
      ];
      const out = {};
      let any = false;
      for (const [unit, raw] of map) {
        if (raw !== undefined) {
          out[unit] = sign * Number(raw);
          any = true;
        }
      }
      if (!any) return FallbackDuration.invalid(`invalid ISO duration: ${text}`);
      return new FallbackDuration(out);
    }

    /**
     * @param {any} v Duration 实例 / 单位对象 / 毫秒数
     * @returns {FallbackDuration}
     */
    static fromDurationLike(v) {
      if (FallbackDuration.isDuration(v)) return v;
      if (typeof v === "number") {
        if (!Number.isFinite(v)) return FallbackDuration.invalid("non-numeric millis");
        return new FallbackDuration({ milliseconds: v });
      }
      return FallbackDuration.fromObject(v);
    }

    /** @param {number} ms @returns {FallbackDuration} */
    static fromMillis(ms) {
      return FallbackDuration.fromDurationLike(ms);
    }

    get isLuxonDuration() {
      return true;
    }

    /** 与 npm luxon 一致：getter，仅包含已设置的单位。 */
    get values() {
      return { ...this._values };
    }

    toMillis() {
      let total = 0;
      for (const [k, v] of Object.entries(this._values)) total += v * UNIT_MS[k];
      return total;
    }

    /**
     * 转换单位；最后一个单位保留余数（可为小数）。
     * @param {...string} units
     * @returns {FallbackDuration}
     */
    shiftTo(...units) {
      if (units.length === 0) return new FallbackDuration(this._values);
      for (const u of units) {
        if (!UNIT_MS[u]) throw new RangeError(`unknown unit: ${u}`);
      }
      const total = this.toMillis();
      const sign = total < 0 ? -1 : 1;
      let rem = Math.abs(total);
      const out = {};
      for (let i = 0; i < units.length; i++) {
        const u = units[i];
        if (i === units.length - 1) {
          out[u] = (sign * rem) / UNIT_MS[u];
        } else {
          const n = Math.trunc(rem / UNIT_MS[u]);
          out[u] = n;
          rem -= n * UNIT_MS[u];
        }
      }
      return new FallbackDuration(out);
    }

    /** @returns {string} ISO-8601 duration 串 */
    toISO() {
      const total = this.toMillis();
      if (!Number.isFinite(total)) return "Invalid Duration";
      if (total === 0 && Object.keys(this._values).length === 0) return "P0D";
      const sign = total < 0 ? "-" : "";
      const v = {};
      for (const [k, n] of Object.entries(this._values)) v[k] = Math.abs(n);
      let out = "P";
      if (v.years) out += `${trimNum(v.years)}Y`;
      if (v.quarters) out += `${trimNum(v.quarters)}Q`;
      if (v.months) out += `${trimNum(v.months)}M`;
      if (v.weeks) out += `${trimNum(v.weeks)}W`;
      if (v.days) out += `${trimNum(v.days)}D`;
      const t = (v.hours ? `${trimNum(v.hours)}H` : "") + (v.minutes ? `${trimNum(v.minutes)}M` : "") + (v.seconds ? `${trimNum(v.seconds)}S` : "");
      if (t) out += `T${t}`;
      if (out === "P") out += "0D";
      return sign + out;
    }

    /** 英文输出（fallback 约定；npm luxon 跟随系统 locale）。 */
    toHuman() {
      const parts = [];
      for (const u of UNIT_NAMES) {
        const n = this._values[u];
        if (n === undefined || n === 0) continue;
        const name = u === "milliseconds" ? "millisecond" : u.slice(0, -1);
        parts.push(`${trimNum(n)} ${name}${Math.abs(n) === 1 ? "" : "s"}`);
      }
      if (parts.length === 0) return "0 milliseconds";
      return parts.join(" ");
    }

    toString() {
      return this.toISO();
    }

    toJSON() {
      return this.toISO();
    }
  }

  /** @param {number} n */
  function trimNum(n) {
    return Number.isInteger(n) ? String(n) : String(n);
  }

  return {
    mode: "fallback",
    DateTime: FallbackDateTime,
    Duration: FallbackDuration,
    isDateTime: (v) => FallbackDateTime.isDateTime(v),
    isDuration: (v) => FallbackDuration.isDuration(v),
  };
}
