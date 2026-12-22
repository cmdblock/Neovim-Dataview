/**
 * Cell 序列化测试（协议 §4.1）：循环、嵌套、Date、函数、Page→Link、
 * luxon → DateVal/DurationVal、symbol/undefined/NaN 等边界。
 */

import test, { before } from "node:test";
import assert from "node:assert/strict";
import { serializeValue, canonicalText } from "../../runtime/src/utils/serialize.js";
import { DataArray } from "../../runtime/src/dataview/data-array.js";
import { ingestPage } from "../../runtime/src/dataview/pages.js";
import { loadLuxon } from "../../runtime/src/adapters/luxon.js";
import { makePages } from "./fixtures.js";

/** @type {any} */
let lux;
before(async () => {
  lux = await loadLuxon();
});

test("基本类型：string/number/boolean/null/undefined", () => {
  assert.equal(serializeValue("s", lux), "s");
  assert.equal(serializeValue(42, lux), 42);
  assert.equal(serializeValue(0, lux), 0);
  assert.equal(serializeValue(true, lux), true);
  assert.equal(serializeValue(null, lux), null);
  assert.equal(serializeValue(undefined, lux), null);
});

test("边界：NaN/Infinity → null；function → \"function\"；symbol → null", () => {
  assert.equal(serializeValue(Number.NaN, lux), null);
  assert.equal(serializeValue(Infinity, lux), null);
  assert.equal(serializeValue(() => 1, lux), "function");
  assert.equal(serializeValue(Symbol("x"), lux), null);
});

test("JS Date → DateVal（本地午夜 → 纯日期）", () => {
  const midnight = new Date(2026, 10, 13, 0, 0, 0, 0);
  assert.deepEqual(serializeValue(midnight, lux), { type: "date", value: "2026-11-13" });
  const timed = new Date(2026, 10, 13, 9, 30, 5, 0);
  assert.deepEqual(serializeValue(timed, lux), { type: "date", value: "2026-11-13T09:30:05" });
  assert.equal(serializeValue(new Date("invalid"), lux), null);
});

test("luxon DateTime → DateVal：纯日期 / 带时分秒 / invalid → null", () => {
  assert.deepEqual(serializeValue(lux.DateTime.fromISO("2026-11-13"), lux), { type: "date", value: "2026-11-13" });
  assert.deepEqual(
    serializeValue(lux.DateTime.fromISO("2026-11-13T09:30:05"), lux),
    { type: "date", value: "2026-11-13T09:30:05" },
  );
  assert.equal(serializeValue(lux.DateTime.fromISO("nope"), lux), null);
});

test("luxon Duration → DurationVal{value:ISO, display:string}", () => {
  const cell = serializeValue(lux.Duration.fromObject({ days: 7 }), lux);
  assert.equal(cell.type, "duration");
  assert.equal(cell.value, "P7D");
  assert.equal(typeof cell.display, "string");
  assert.ok(cell.display.length > 0);
});

test("Page 视图 → Link{path:id, display:file.name}", () => {
  const page = ingestPage(makePages()[0], lux);
  assert.deepEqual(serializeValue(page, lux), {
    type: "link",
    path: "10-Work/math.md",
    display: "math",
  });
});

test("Task（带标记）→ TaskVal", () => {
  const page = ingestPage(makePages()[0], lux);
  const task = page.file.tasks[0];
  assert.deepEqual(serializeValue(task, lux), {
    type: "task",
    text: "写总结",
    completed: false,
    path: "10-Work/math.md",
  });
});

test("数组 / DataArray → Cell[] 递归", () => {
  assert.deepEqual(serializeValue([1, "a", null, true], lux), [1, "a", null, true]);
  const da = DataArray.from([1, "b"]);
  const cell = serializeValue(da, lux);
  assert.ok(Array.isArray(cell));
  assert.deepEqual(cell, [1, "b"]);
  const page = ingestPage(makePages()[0], lux);
  assert.deepEqual(serializeValue([[page]], lux), [[{ type: "link", path: "10-Work/math.md", display: "math" }]]);
});

test("普通对象 → JsonText：键排序", () => {
  const cell = serializeValue({ b: 1, a: { d: 2, c: 3 } }, lux);
  assert.equal(cell.type, "json");
  assert.equal(cell.text, '{"a":{"c":3,"d":2},"b":1}');
  assert.deepEqual(JSON.parse(cell.text), { a: { c: 3, d: 2 }, b: 1 });
});

test("循环引用 → [Circular]", () => {
  const o = { name: "x" };
  o.self = o;
  const cell = serializeValue(o, lux);
  assert.equal(cell.type, "json");
  const parsed = JSON.parse(cell.text);
  assert.equal(parsed.name, "x");
  assert.equal(parsed.self, "[Circular]");
  // 数组循环。
  const arr = [];
  arr.push(arr);
  assert.deepEqual(serializeValue(arr, lux), [{ type: "json", text: "[Circular]" }]);
});

test("Map → JsonText（键排序）；Set → JsonText 数组", () => {
  const cell = serializeValue(new Map([["b", 1], ["a", 2]]), lux);
  assert.equal(cell.type, "json");
  assert.equal(cell.text, '{"a":2,"b":1}');
  const setCell = serializeValue(new Set([3, 1]), lux);
  assert.equal(setCell.type, "json");
  assert.deepEqual(JSON.parse(setCell.text), [3, 1]);
});

test("symbol 键跳过；嵌套 undefined 属性省略（对齐 JSON.stringify）", () => {
  const withSym = { a: 1, [Symbol.for("k")]: 2 };
  assert.equal(canonicalText(withSym, lux), '{"a":1}');
  assert.equal(canonicalText({ a: undefined, b: 1 }, lux), '{"b":1}');
  assert.equal(canonicalText([undefined, 1], lux), "[null,1]");
});

test("深度上限 → [MaxDepth]", () => {
  let deep = { leaf: true };
  for (let i = 0; i < 80; i++) deep = { nest: deep };
  const cell = serializeValue(deep, lux);
  assert.equal(cell.type, "json");
  assert.ok(cell.text.includes("[MaxDepth]"));
});

test("canonicalText：非法数字 → null，保证合法 JSON", () => {
  const text = canonicalText({ n: Number.NaN, i: Infinity }, lux);
  assert.equal(text, '{"i":null,"n":null}');
  JSON.parse(text);
});
