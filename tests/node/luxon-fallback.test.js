/**
 * luxon 适配层测试：
 * - loadLuxon() 在本仓库应为 npm 模式（luxon 已安装）且如实上报；
 * - createFallbackAdapter() 直接验证内置 fallback 子集可用
 *   （DateTime：fromISO/fromJSDate/fromObject/toISO/toISODate/toFormat/
 *    plus/minus/diff/startOf/valueOf/比较/isValid；Duration：
 *    fromISO/fromDurationLike/shiftTo/toHuman/values/toISO）。
 */

import test, { before } from "node:test";
import assert from "node:assert/strict";
import { loadLuxon, createFallbackAdapter } from "../../runtime/src/adapters/luxon.js";

/** @type {any} */
let fb;
before(() => {
  fb = createFallbackAdapter();
});

test("loadLuxon：npm 模式（luxon 已安装），mode 如实", async () => {
  const lux = await loadLuxon();
  assert.equal(lux.mode, "npm");
  assert.ok(lux.DateTime.isDateTime(lux.DateTime.now()));
  assert.ok(lux.Duration.isDuration(lux.Duration.fromObject({ days: 1 })));
});

test("fallback：mode 为 fallback，静态判别可用", () => {
  assert.equal(fb.mode, "fallback");
  const dt = fb.DateTime.fromISO("2026-11-13");
  assert.ok(fb.DateTime.isDateTime(dt));
  assert.ok(fb.isDateTime(dt));
  const dur = fb.Duration.fromObject({ days: 1 });
  assert.ok(fb.Duration.isDuration(dur));
  assert.ok(fb.isDuration(dur));
});

test("fallback DateTime.fromISO：纯日期 / 带时间 / 带偏移 / 非法", () => {
  const d = fb.DateTime.fromISO("2026-11-13");
  assert.equal(d.isValid, true);
  assert.equal(d.toISODate(), "2026-11-13");
  assert.equal(d.hour, 0);

  const t = fb.DateTime.fromISO("2026-11-13T09:30:05");
  assert.equal(t.isValid, true);
  assert.equal(t.toISO({ suppressMilliseconds: true, includeOffset: false }), "2026-11-13T09:30:05");

  // 带偏移：绝对时刻正确（09:30+02:00 == 07:30 UTC）。
  const off = fb.DateTime.fromISO("2026-11-13T09:30:00+02:00");
  assert.equal(off.isValid, true);
  assert.equal(off.valueOf(), Date.UTC(2026, 10, 13, 7, 30, 0));

  // 空格分隔 + 溢出日期。
  assert.equal(fb.DateTime.fromISO("2026-11-13 09:30").isValid, true);
  assert.equal(fb.DateTime.fromISO("2026-02-30").isValid, false);
  assert.equal(fb.DateTime.fromISO("nope").isValid, false);
  assert.equal(fb.DateTime.fromISO(42).isValid, false);
});

test("fallback DateTime.fromJSDate / fromObject / now", () => {
  const js = fb.DateTime.fromJSDate(new Date(2026, 10, 13));
  assert.equal(js.toISODate(), "2026-11-13");
  assert.equal(fb.DateTime.fromJSDate("nope").isValid, false);

  const obj = fb.DateTime.fromObject({ year: 2026, month: 11, day: 13, hour: 9, minute: 30 });
  assert.equal(obj.isValid, true);
  assert.equal(obj.year, 2026);
  assert.equal(obj.month, 11);
  assert.equal(obj.day, 13);
  assert.equal(obj.hour, 9);
  assert.equal(obj.minute, 30);
  assert.equal(fb.DateTime.fromObject({ year: 2026, month: 13, day: 1 }).isValid, false);
  assert.equal(fb.DateTime.fromObject({ month: 11 }).isValid, false);

  assert.ok(fb.DateTime.now().isValid);
  assert.ok(fb.DateTime.now().valueOf() > Date.UTC(2025, 0, 1));
});

test("fallback toFormat：yyyy MM dd HH mm ss LLL LLLL EEEE（英文）", () => {
  const t = fb.DateTime.fromISO("2026-11-13T09:30:05");
  assert.equal(
    t.toFormat("yyyy-MM-dd HH:mm:ss LLL LLLL EEEE"),
    "2026-11-13 09:30:05 Nov November Friday",
  );
});

test("fallback plus/minus/startOf/diff/valueOf/比较", () => {
  const d = fb.DateTime.fromISO("2026-11-13");
  assert.equal(d.plus({ days: 3 }).toISODate(), "2026-11-16");
  assert.equal(d.minus({ days: 3 }).toISODate(), "2026-11-10");

  const t = fb.DateTime.fromISO("2026-11-13T09:30:05");
  assert.equal(t.startOf("day").hour, 0);
  assert.equal(t.startOf("day").toISODate(), "2026-11-13");
  assert.equal(t.startOf("month").day, 1);

  const next = fb.DateTime.fromISO("2026-11-14");
  const diff = next.diff(d, "days");
  assert.equal(diff.values.days, 1);

  assert.equal(typeof d.valueOf(), "number");
  assert.ok(Number.isFinite(d.valueOf()), "valueOf 应为有限毫秒数");
  assert.ok(d < next);
  assert.ok(next > d);
  assert.ok(d.equals(fb.DateTime.fromISO("2026-11-13")));
  assert.ok(!d.equals(next));
});

test("fallback Duration：fromISO / fromDurationLike / values / toISO", () => {
  const iso = fb.Duration.fromISO("P1DT2H");
  assert.equal(iso.isValid, true);
  assert.equal(iso.toISO(), "P1DT2H");
  assert.equal(iso.values.days, 1);
  assert.equal(iso.values.hours, 2);

  const obj = fb.Duration.fromDurationLike({ days: 2 });
  assert.equal(obj.values.days, 2);
  assert.equal(obj.toISO(), "P2D");

  const days7 = fb.Duration.fromObject({ days: 7 });
  assert.equal(days7.values.days, 7);
  assert.equal(days7.toISO(), "P7D");

  assert.equal(fb.Duration.fromISO("garbage").isValid, false);
  assert.equal(fb.Duration.fromISO("P").isValid, false);
});

test("fallback Duration.shiftTo / toHuman / toMillis", () => {
  const shifted = fb.Duration.fromObject({ hours: 26 }).shiftTo("days", "hours");
  assert.equal(shifted.values.days, 1);
  assert.equal(shifted.values.hours, 2);

  const human = fb.Duration.fromObject({ days: 7 }).toHuman();
  assert.equal(typeof human, "string");
  assert.match(human, /7\s?days?/);

  const ms = fb.Duration.fromObject({ days: 1, hours: 2 }).toMillis();
  assert.equal(ms, 86400000 + 2 * 3600000);
  assert.equal(fb.Duration.fromMillis(1500).values.milliseconds, 1500);
});

test("fallback 与 npm 关键行为对齐（同一断言双跑）", async () => {
  const lux = await loadLuxon();
  for (const adapter of [lux, fb]) {
    const d = adapter.DateTime.fromISO("2026-11-13T09:30:05");
    assert.equal(d.toISO({ suppressMilliseconds: true, includeOffset: false }), "2026-11-13T09:30:05");
    assert.equal(d.toISODate(), "2026-11-13");
    assert.equal(d.toFormat("yyyy-MM-dd"), "2026-11-13");
    assert.equal(d.plus({ days: 3 }).toISODate(), "2026-11-16");
    assert.equal(adapter.DateTime.fromISO("nope").isValid, false);
    const dur = adapter.Duration.fromObject({ days: 7 });
    assert.equal(dur.toISO(), "P7D");
    assert.equal(dur.values.days, 7);
    assert.equal(adapter.Duration.fromISO("P1DT2H").values.hours, 2);
    const shifted = adapter.Duration.fromObject({ hours: 26 }).shiftTo("days", "hours");
    assert.equal(shifted.values.days, 1);
    assert.equal(shifted.values.hours, 2);
    assert.ok(adapter.isDuration(dur));
    assert.ok(adapter.isDateTime(d));
  }
});
