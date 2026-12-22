/**
 * DataArray 单元测试（node:test + assert/strict）。
 * 覆盖：链式、可迭代、spread、array() 普通数组、sort 各形态、groupBy、
 * distinct、limit/slice/first/last、join。
 */

import test, { before } from "node:test";
import assert from "node:assert/strict";
import { DataArray, compareValues } from "../../runtime/src/dataview/data-array.js";
import { loadLuxon } from "../../runtime/src/adapters/luxon.js";

/** @type {any} */
let lux;
before(async () => {
  lux = await loadLuxon();
});

test("构造与基础数组行为：instanceof、length、迭代、spread、下标", () => {
  const a = DataArray.from([1, 2, 3]);
  assert.ok(a instanceof DataArray);
  assert.ok(Array.isArray(a));
  assert.equal(a.length, 3);
  assert.deepEqual([...a], [1, 2, 3]);
  assert.equal(a[1], 2);
  let sum = 0;
  for (const v of a) sum += v;
  assert.equal(sum, 6);
});

test("map/where/filter/flatMap 链式返回 DataArray", () => {
  const a = DataArray.from([1, 2, 3, 4]);
  const mapped = a.map((x) => x * 2);
  assert.ok(mapped instanceof DataArray);
  assert.deepEqual(mapped.array(), [2, 4, 6, 8]);

  const where = a.where((x) => x % 2 === 0);
  assert.ok(where instanceof DataArray);
  assert.deepEqual(where.array(), [2, 4]);

  const filtered = a.filter((x) => x > 2);
  assert.deepEqual(filtered.array(), [3, 4]);
  assert.deepEqual(where.array(), a.where((x) => x % 2 === 0).array());

  const flat = DataArray.from([[1], [2, 3]]).flatMap((x) => x);
  assert.ok(flat instanceof DataArray);
  assert.deepEqual(flat.array(), [1, 2, 3]);
});

test("sort：二元比较器 asc/desc、非破坏性", () => {
  const src = DataArray.from([3, 1, 2]);
  const asc = src.sort((a, b) => a - b);
  assert.ok(asc instanceof DataArray);
  assert.deepEqual(asc.array(), [1, 2, 3]);
  assert.deepEqual(src.array(), [3, 1, 2], "sort 不应修改原数组");
  assert.deepEqual(src.sort((a, b) => a - b, "desc").array(), [3, 2, 1]);
});

test("sort：一元键函数 asc/desc", () => {
  const rows = [{ n: 2 }, { n: 3 }, { n: 1 }];
  assert.deepEqual(rows.slice().sort((a, b) => a.n - b.n).map((r) => r.n), [1, 2, 3]);
  const arr = DataArray.from(rows);
  assert.deepEqual(arr.sort((r) => r.n).array().map((r) => r.n), [1, 2, 3]);
  assert.deepEqual(arr.sort((r) => r.n, "desc").array().map((r) => r.n), [3, 2, 1]);
});

test("sort：null/undefined 恒排最后（desc 亦然）", () => {
  const a = DataArray.from([3, null, 1, undefined, 2]);
  assert.deepEqual(a.sort((x, y) => x - y).array(), [1, 2, 3, null, undefined]);
  assert.deepEqual(a.sort((x, y) => x - y, "desc").array(), [3, 2, 1, null, undefined]);
});

test("sort：无 fn 自然序、稳定性、非法 order → RangeError", () => {
  assert.deepEqual(DataArray.from(["b", "a", "c"]).sort().array(), ["a", "b", "c"]);
  assert.deepEqual(DataArray.from([2, 1]).sort().array(), [1, 2]);
  // 稳定性：同键保持原相对顺序。
  const stable = DataArray.from([
    { k: 1, id: "a" }, { k: 0, id: "c" }, { k: 1, id: "b" },
  ]).sort((r) => r.k);
  assert.deepEqual(stable.array().map((r) => r.id), ["c", "a", "b"]);
  assert.throws(() => DataArray.from([1]).sort((a, b) => a - b, "up"), RangeError);
});

test("sort：date/number/string 混排规则（DateTime < number < string）", () => {
  const dt = lux.DateTime.fromISO("2026-01-01");
  const mixed = DataArray.from(["b", 2, dt]).sort();
  assert.equal(mixed[0], dt, "DateTime 排最前");
  assert.equal(mixed[1], 2, "number 次之");
  assert.equal(mixed[2], "b", "string 最后");
  // DateTime 键排序。
  const d1 = lux.DateTime.fromISO("2026-01-01");
  const d2 = lux.DateTime.fromISO("2026-02-01");
  const sorted = DataArray.from([d2, d1]).sort((x) => x);
  assert.equal(sorted[0].valueOf(), d1.valueOf());
  assert.equal(sorted[1].valueOf(), d2.valueOf());
});

test("compareValues：同类型直接比较", () => {
  assert.ok(compareValues(1, 2) < 0);
  assert.ok(compareValues("a", "b") < 0);
  assert.ok(compareValues(false, true) < 0);
  assert.equal(compareValues(5, 5), 0);
});

test("groupBy：keyfn 与字符串路径，{key, rows} 结构", () => {
  const rows = [
    { g: "x", v: 1 }, { g: "y", v: 2 }, { g: "x", v: 3 },
  ];
  const groups = DataArray.from(rows).groupBy("g");
  assert.ok(groups instanceof DataArray);
  assert.equal(groups.length, 2);
  assert.equal(groups[0].key, "x");
  assert.ok(groups[0].rows instanceof DataArray);
  assert.deepEqual(groups[0].rows.array().map((r) => r.v), [1, 3]);
  assert.equal(groups[1].key, "y");

  const byFn = DataArray.from(rows).groupBy((r) => r.g);
  assert.equal(byFn.length, 2);

  // 点分路径（file.folder 形状）。
  const pages = DataArray.from([
    { file: { folder: "a" } }, { file: { folder: "b" } }, { file: { folder: "a" } },
  ]);
  const byPath = pages.groupBy("file.folder");
  assert.equal(byPath.length, 2);
  assert.equal(byPath[0].key, "a");
  assert.equal(byPath[0].rows.length, 2);

  assert.throws(() => DataArray.from([]).groupBy(42), TypeError);
});

test("distinct：稳定 JSON 键（键序无关、保留首次出现）", () => {
  const a = DataArray.from([1, "1", { a: 1 }, { a: 1 }, { b: 2, a: 1 }, 2]);
  const d = a.distinct();
  // {a:1} 重复被去除；{b:2,a:1} 键集不同 → 保留。
  assert.deepEqual(d.array(), [1, "1", { a: 1 }, { b: 2, a: 1 }, 2]);
  // {b:2,a:1} 与 {a:1,b:2} 同键 → 保留先出现者。
  const first = { a: 1, b: 2 };
  const arr = DataArray.from([first, { b: 2, a: 1 }]);
  assert.equal(arr.distinct().length, 1);
  assert.equal(arr.distinct()[0], first);
});

test("limit/slice/first/last", () => {
  const a = DataArray.from([1, 2, 3, 4]);
  assert.deepEqual(a.limit(2).array(), [1, 2]);
  assert.deepEqual(a.limit(0).array(), []);
  assert.deepEqual(a.limit(10).array(), [1, 2, 3, 4]);
  assert.throws(() => a.limit(-1), RangeError);
  assert.deepEqual(a.slice(1, 3).array(), [2, 3]);
  assert.ok(a.slice(1, 3) instanceof DataArray);
  assert.deepEqual(a.slice(1).array(), [2, 3, 4]);
  assert.equal(a.first(), 1);
  assert.equal(a.last(), 4);
  assert.equal(DataArray.from([]).first(), undefined);
  assert.equal(DataArray.from([]).last(), undefined);
});

test("array() 返回普通数组副本；join 返回字符串", () => {
  const a = DataArray.from([1, 2, 3]);
  const plain = a.array();
  assert.ok(Array.isArray(plain));
  assert.ok(!(plain instanceof DataArray), "array() 必须是普通数组");
  assert.deepEqual(plain, [1, 2, 3]);
  assert.equal(DataArray.from(["a", "b"]).join("-"), "a-b");
  assert.equal(DataArray.from(["a", "b"]).join(), "a,b");
});

test("综合链式：where → sort → map → array", () => {
  const pages = [
    { status: "todo", n: 2, file: { name: "b" } },
    { status: "done", n: 9, file: { name: "x" } },
    { status: "todo", n: 1, file: { name: "a" } },
  ];
  const out = DataArray.from(pages)
    .where((p) => p.status === "todo")
    .sort((p) => p.n, "desc")
    .map((p) => p.file.name)
    .array();
  assert.deepEqual(out, ["b", "a"]);
});

test("隐式字段映射：arr.field 逐元素映射（Obsidian 语义），可链式", () => {
  const pages = DataArray.from([
    { file: { name: "a", link: { toString: () => "[[a]]" } } },
    { file: { name: "b", link: { toString: () => "[[b]]" } } },
  ]);
  const names = pages.file.name;
  assert.ok(names instanceof DataArray);
  assert.deepEqual(Array.from(names), ["a", "b"]);
  // DataArray.file.link.join() → Obsidian MOC 脚本的常见写法
  const joined = pages.file.link.join(", ");
  assert.equal(joined, "[[a]], [[b]]");
  // 已有属性/方法不受影响；then/toJSON 保持 undefined（await/JSON 语义）
  assert.equal(pages.length, 2);
  assert.equal(typeof pages.map, "function");
  assert.equal(pages.then, undefined);
  assert.equal(pages.toJSON, undefined);
  // 映射结果仍是 DataArray，可继续链式
  assert.ok(pages.file instanceof DataArray);
});
