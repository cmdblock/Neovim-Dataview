/**
 * dv API 测试（协议 §5）：pages 三种 src + 非法 src、page/current、
 * table/list/header/paragraph/span/el/taskList 输出结构、date/duration、
 * array/isArray、未支持 API → UnsupportedError、可枚举方法 = 支持集。
 */

import test, { before } from "node:test";
import assert from "node:assert/strict";
import { loadLuxon } from "../../runtime/src/adapters/luxon.js";
import { ingestPages, ingestPage } from "../../runtime/src/dataview/pages.js";
import { createExecutionContext } from "../../runtime/src/engine/context.js";
import { buildResult } from "../../runtime/src/dataview/render.js";
import { DataArray } from "../../runtime/src/dataview/data-array.js";
import { makePages, makeCurrent } from "./fixtures.js";

/** @type {any} */
let lux;
before(async () => {
  lux = await loadLuxon();
});

/**
 * @param {{current?: any}} [opts]
 */
function makeDv(opts = {}) {
  const pages = ingestPages(makePages(), lux);
  const rawCurrent = "current" in opts ? opts.current : makeCurrent();
  const current = rawCurrent ? ingestPage(rawCurrent, lux) : null;
  const { dv, collector } = createExecutionContext({ pages, current, lux });
  return { dv, collector, pages, result: () => buildResult(collector, lux) };
}

test("pages()：undefined/'' → 全部", () => {
  const { dv } = makeDv();
  const all = dv.pages();
  assert.ok(all instanceof DataArray);
  assert.equal(all.length, 4);
  assert.equal(dv.pages("").length, 4);
});

test("pages('\"folder\"')：文件夹前缀（等于或以 folder+/ 开头）", () => {
  const { dv } = makeDv();
  const inWork = dv.pages('"10-Work"');
  assert.equal(inWork.length, 2);
  assert.deepEqual(inWork.array().map((p) => p.id).sort(), ["10-Work/english.md", "10-Work/math.md"]);
  assert.equal(dv.pages('"20-Home"').length, 1);
  assert.equal(dv.pages('"不存在"').length, 0);
  // 捕获空串 → 全部（brief 约定，见 api.js JSDoc）。
  assert.equal(dv.pages('""').length, 4);
  // 前缀不含跨目录误匹配：'10' 不应命中 '10-Work/...'。
  assert.equal(dv.pages('"10"').length, 0);
});

test("pages('#tag')：标签命中", () => {
  const { dv } = makeDv();
  const tagged = dv.pages("#学习");
  assert.equal(tagged.length, 2);
  assert.deepEqual(tagged.array().map((p) => p.id).sort(), ["10-Work/english.md", "10-Work/math.md"]);
  assert.equal(dv.pages("#todo").length, 1);
  assert.equal(dv.pages("#无此标签").length, 0);
});

test("pages() 非法 src → UnsupportedError", () => {
  const { dv } = makeDv();
  for (const bad of ["foo", 42, null, { a: 1 }, "#"]) {
    if (bad === "#") continue; // "#" 是合法空标签查询（空结果）
    assert.throws(
      () => dv.pages(bad),
      (err) => err.type === "UnsupportedError"
        && err.message.includes("nvim-dataview v1")
        && err.message.includes("docs/api-compatibility.md"),
      `dv.pages(${JSON.stringify(bad)}) 应抛 UnsupportedError`,
    );
  }
  // 非字符串类型（number/object）同样 UnsupportedError。
  assert.throws(() => dv.pages(42), (err) => err.type === "UnsupportedError");
  assert.throws(() => dv.pages(null), (err) => err.type === "UnsupportedError");
});

test("page()：精确 id、自动补 .md、未命中 null、非字符串 TypeError", () => {
  const { dv } = makeDv();
  const p = dv.page("10-Work/math.md");
  assert.ok(p);
  assert.equal(p.file.name, "math");
  assert.equal(dv.page("10-Work/math").id, "10-Work/math.md");
  assert.equal(dv.page("不存在.md"), null);
  assert.equal(dv.page("不存在"), null);
  assert.throws(() => dv.page(42), TypeError);
});

test("current()：有 → 页面视图；无 → null", () => {
  const withCur = makeDv();
  assert.equal(withCur.dv.current().id, "10-Work/math.md");
  const noCur = makeDv({ current: null });
  assert.equal(noCur.dv.current(), null);
});

test("ingest：date/duration 标记 → DateTime/Duration，可比较", () => {
  const { pages } = makeDv();
  const math = pages.find((p) => p.id === "10-Work/math.md");
  assert.ok(lux.isDateTime(math.due));
  assert.equal(math.due.toISODate(), "2026-11-13");
  assert.ok(lux.isDateTime(math.file.mtime));
  assert.equal(math.file.mtime.valueOf(), 1791000000 * 1000);
  // Obsidian 隐式字段 cday/mday（按天取整的创建/修改时间；与时区无关的断言）
  assert.ok(lux.isDateTime(math.file.cday));
  assert.ok(lux.isDateTime(math.file.mday));
  assert.equal(math.file.mday.toISO(), math.file.mtime.startOf("day").toISO());
  assert.equal(math.file.cday.toISO(), math.file.ctime.startOf("day").toISO());
  assert.equal(math.file.mday.hour, 0);

  const english = pages.find((p) => p.id === "10-Work/english.md");
  assert.ok(lux.isDuration(english.span));
  assert.equal(english.span.values.days, 3);

  // 嵌套字段递归转换。
  const index = pages.find((p) => p.id === "index.md");
  assert.ok(lux.isDateTime(index.nested.deep.when));
});

test("ingest：非法 date 标记原样保留 + 不抛错", () => {
  const bad = {
    id: "bad.md",
    file: { name: "bad", path: "bad.md", folder: "", ext: "md", size: 1, ctime: 0, mtime: 0, tags: [], links: [], tasks: [] },
    fields: { due: { type: "date", value: "not-a-date" }, dur: { type: "duration", value: "???" } },
  };
  const view = ingestPage(bad, lux);
  assert.deepEqual(view.due, { type: "date", value: "not-a-date" });
  assert.deepEqual(view.dur, { type: "duration", value: "???" });
});

test("dv.date：页面 date 字段与 dv.date 比较（往返）", () => {
  const { dv } = makeDv();
  const math = dv.page("10-Work/math.md");
  assert.ok(math.due > dv.date("2026-11-01"), "due(2026-11-13) > 2026-11-01");
  assert.ok(math.due < dv.date("2026-12-01"));
  assert.ok(math.due > dv.date("2026-11-01"), "同一比较可重复");
  // 往返：页面 due → toISODate === 输入。
  assert.equal(math.due.toISODate(), "2026-11-13");
  assert.equal(dv.date("2026-11-13").toISODate(), "2026-11-13");
  // 比较两个 DateTime。
  assert.ok(dv.date("2026-11-13") > dv.date("2026-11-01"));
});

test("dv.date：各输入形态、fmt、非法 → TypeError", () => {
  const { dv } = makeDv();
  assert.ok(lux.isDateTime(dv.date("2026-11-13T09:30:05")));
  assert.ok(lux.isDateTime(dv.date("today")));
  assert.ok(lux.isDateTime(dv.date("now")));
  assert.ok(lux.isDateTime(dv.date("NOW")), "大小写不敏感");
  const jsDate = new Date(2026, 10, 13);
  assert.ok(lux.isDateTime(dv.date(jsDate)));
  assert.equal(dv.date(jsDate).toISODate(), "2026-11-13");
  assert.equal(dv.date({ year: 2026, month: 11, day: 13 }).day, 13);
  const dt = dv.date("2026-11-13");
  assert.equal(dv.date(dt), dt, "DateTime 透传");
  assert.equal(dv.date("2026-11-13", "yyyy/MM/dd"), "2026/11/13");
  assert.throws(() => dv.date("not-a-date"), TypeError);
  assert.throws(() => dv.date(12345), TypeError);
  assert.throws(() => dv.date(null), TypeError);
  assert.throws(() => dv.date("2026-11-13", 42), TypeError);
});

test("dv.duration：简式/ISO/对象/数字+unit/透传，非法 → TypeError", () => {
  const { dv } = makeDv();
  assert.equal(dv.duration("7 days").values.days, 7);
  const simple = dv.duration("1d2h");
  assert.equal(simple.values.days, 1);
  assert.equal(simple.values.hours, 2);
  assert.equal(dv.duration({ days: 2 }).values.days, 2);
  assert.equal(dv.duration("P1D").values.days, 1);
  assert.equal(dv.duration("P1DT2H").values.hours, 2);
  assert.equal(dv.duration(7, "days").values.days, 7);
  const d = dv.duration("3 days");
  assert.equal(dv.duration(d), d, "Duration 透传");
  assert.throws(() => dv.duration("not-a-duration"), TypeError);
  assert.throws(() => dv.duration("abc", "days"), TypeError);
  assert.throws(() => dv.duration(null), TypeError);
});

test("dv.array / dv.isArray", () => {
  const { dv } = makeDv();
  assert.equal(dv.isArray([1, 2]), true);
  assert.equal(dv.isArray(dv.pages()), true, "DataArray 是 Array 子类");
  assert.equal(dv.isArray("x"), false);
  assert.equal(dv.isArray(null), false);
  const arr = dv.array([1, 2]);
  assert.ok(arr instanceof DataArray);
  assert.deepEqual(arr.array(), [1, 2]);
  assert.deepEqual(dv.array(5).array(), [5]);
  assert.deepEqual(dv.array([1, 2]).map((x) => x * 2).array(), [2, 4]);
});

test("dv.table：输出结构、表头字符串化、行长不齐补 ''", () => {
  const { dv, result } = makeDv();
  dv.table(["名称", "状态"], [["数学笔记", "todo"], ["英语笔记", "done"]]);
  assert.deepEqual(result(), {
    type: "table",
    headers: ["名称", "状态"],
    rows: [["数学笔记", "todo"], ["英语笔记", "done"]],
  });

  const t2 = makeDv();
  t2.dv.table([1, true], [[1, true]]);
  assert.deepEqual(t2.result().headers, ["1", "true"], "表头序列化为字符串");

  const t3 = makeDv();
  t3.dv.table(["a", "b", "c"], [[1]]);
  assert.deepEqual(t3.result().rows, [[1, "", ""]], "短行补 ''");

  const t4 = makeDv();
  t4.dv.table(["a"], [[1, 2, 3]]);
  assert.deepEqual(t4.result().rows, [[1]], "超长行截断");

  assert.throws(() => dv.table("not-array", []), TypeError);
  assert.throws(() => dv.table(["a"], "not-array"), TypeError);
});

test("dv.list：rest 参数与单数组展开", () => {
  const { dv, result } = makeDv();
  dv.list(1, 2, 3);
  assert.deepEqual(result(), { type: "list", items: [1, 2, 3] });

  const l2 = makeDv();
  l2.dv.list(["a", "b"]);
  assert.deepEqual(l2.result(), { type: "list", items: ["a", "b"] });

  const l3 = makeDv();
  l3.dv.list();
  assert.deepEqual(l3.result(), { type: "list", items: [] });
});

test("dv.header：结构 + 非 1-6 整数 → RangeError", () => {
  const { dv, result } = makeDv();
  dv.header(2, "学习任务");
  assert.deepEqual(result(), { type: "header", level: 2, text: "学习任务" });
  for (const bad of [0, 7, 1.5, "2", null, undefined, NaN]) {
    assert.throws(() => dv.header(bad, "x"), RangeError, `level=${bad} 应 RangeError`);
  }
});

test("dv.paragraph / dv.span 输出结构", () => {
  const { dv, result } = makeDv();
  dv.paragraph("当前共有两个任务。");
  assert.deepEqual(result(), { type: "paragraph", text: "当前共有两个任务。" });
  const s = makeDv();
  s.dv.span("行内");
  assert.deepEqual(s.result(), { type: "span", text: "行内" });
  // 数字等非字符串内容文本化。
  const n = makeDv();
  n.dv.paragraph(42);
  assert.equal(n.result().text, "42");
});

test("dv.paragraph(Page)：link 文本化为 Obsidian 风格 [[name]]", () => {
  const { dv, result, pages } = makeDv();
  const math = pages.find((p) => p.id === "10-Work/math.md");
  dv.paragraph(math);
  assert.equal(result().text, "[[math]]", "页面链接显示为双链格式");
});

test("dv.fileLink：构造 Link（序列化为 link Cell，默认显示名去 .md）", () => {
  const { dv, result } = makeDv();
  // 默认显示名 = 文件名去扩展名
  const l1 = dv.fileLink("10-Work/math.md");
  assert.equal(l1.path, "10-Work/math.md");
  assert.equal(l1.display, "math");
  assert.equal(l1.embed, false);
  // 自定义显示名；embed 被接受但渲染忽略
  const l2 = dv.fileLink("sub/note", true, "我的笔记");
  assert.equal(l2.path, "sub/note");
  assert.equal(l2.display, "我的笔记");
  assert.equal(l2.embed, true);
  // 反斜杠归一化
  assert.equal(dv.fileLink("a\\b.md").path, "a/b.md");
  // 通过 dv.table 序列化为 link Cell
  dv.table(["名称"], [[dv.fileLink("10-Work/math.md", false, "数学")]]);
  assert.deepEqual(result().rows, [[{ type: "link", path: "10-Work/math.md", display: "数学" }]]);
  // 参数校验
  assert.throws(() => dv.fileLink(""), TypeError, "空 path 应 TypeError");
  assert.throws(() => dv.fileLink(42), TypeError, "非字符串 path 应 TypeError");
  assert.throws(() => dv.fileLink("a", "yes"), TypeError, "embed 非布尔应 TypeError");
  assert.throws(() => dv.fileLink("a", false, 42), TypeError, "display 非字符串应 TypeError");
});

test("页面视图 file.link：Link 对象（path/display/toString → [[name]]）", () => {
  const { pages } = makeDv();
  const math = pages.find((p) => p.id === "10-Work/math.md");
  assert.equal(math.file.link.path, "10-Work/math.md");
  assert.equal(math.file.link.display, "math");
  assert.equal(String(math.file.link), "[[math]]");
  assert.equal(math.file.link.toString(), "[[math]]");
  const { dv, result } = makeDv();
  dv.list([math.file.link]);
  assert.deepEqual(result().items, [{ type: "link", path: "10-Work/math.md", display: "math" }]);
});

test("多输出块 → document；0 块 → 空 list", () => {
  const empty = makeDv();
  assert.deepEqual(empty.result(), { type: "list", items: [] });

  const { dv, result } = makeDv();
  dv.header(2, "学习任务");
  dv.list(["数学", "英语"]);
  dv.paragraph("当前共有两个任务。");
  const r = result();
  assert.equal(r.type, "document");
  assert.equal(r.blocks.length, 3);
  assert.deepEqual(r.blocks.map((b) => b.type), ["header", "list", "paragraph"]);
  assert.deepEqual(r.blocks[1], { type: "list", items: ["数学", "英语"] });
});

test("dv.el：块级 → paragraph、行内/未知 → span（Partial）", () => {
  const { dv, result } = makeDv();
  dv.el("div", "内容");
  assert.deepEqual(result(), { type: "paragraph", text: "内容" });
  const s = makeDv();
  s.dv.el("span", "内容");
  assert.deepEqual(s.result(), { type: "span", text: "内容" });
  const u = makeDv();
  u.dv.el("custom-tag", "x");
  assert.equal(u.result().type, "span", "未知标签按行内处理");
  const arr = makeDv();
  arr.dv.el("div", ["a", 1]);
  assert.equal(arr.result().text, "a1");
  assert.throws(() => dv.el(42, "x"), TypeError);
});

test("dv.taskList：当前页任务、hide=true 隐藏已完成、无 current → 空", () => {
  const { dv, result } = makeDv(); // current = math（1 个未完成）
  dv.taskList();
  assert.deepEqual(result(), {
    type: "task",
    items: [{ text: "写总结", completed: false, path: "10-Work/math.md", line: 12 }],
  });

  const hidden = makeDv(); // current = math：0 个已完成、1 个未完成
  hidden.dv.taskList(true);
  assert.equal(hidden.result().items.length, 1, "hide=true 只隐藏已完成，未完成仍显示");
  assert.equal(hidden.result().items[0].text, "写总结");
  assert.equal(hidden.result().items[0].completed, false);

  // current = index（1 个已完成任务）。
  const indexPage = makePages()[2];
  const withDone = makeDv({ current: indexPage });
  withDone.dv.taskList(true);
  assert.deepEqual(withDone.result().items, [], "hide=true 隐藏已完成");
  const showDone = makeDv({ current: indexPage });
  showDone.dv.taskList();
  assert.equal(showDone.result().items.length, 1);
  assert.equal(showDone.result().items[0].completed, true);

  const noCur = makeDv({ current: null });
  noCur.dv.taskList();
  assert.deepEqual(noCur.result(), { type: "task", items: [] });
});

test("未支持的 dv.* → UnsupportedError（消息含 v1 与 api-compatibility）", () => {
  const { dv } = makeDv();
  for (const key of ["query", "execute", "tryEvaluate", "view", "io", "ds", "render", "mdBlocks", "formatting", "icon", "metadata", "toMarkdown", "markdownGenerator", "xyz"]) {
    assert.throws(
      () => dv[key],
      (err) => err.type === "UnsupportedError"
        && err.message === `dv.${key}() is not implemented in nvim-dataview v1 (see docs/api-compatibility.md)`,
      `dv.${key} 应抛 UnsupportedError`,
    );
  }
  // 属性访问即抛（不静默 undefined）。
  assert.throws(() => dv.io, (err) => err.type === "UnsupportedError");
  // 赋值同样显式报错。
  assert.throws(() => { dv.foo = 1; }, (err) => err.type === "UnsupportedError");
});

test("dv 可枚举方法列表 = 支持集", () => {
  const { dv } = makeDv();
  assert.deepEqual(
    Object.keys(dv).sort(),
    ["array", "current", "date", "duration", "el", "fileLink", "header", "isArray", "list", "page", "pages", "paragraph", "span", "table", "taskList"],
  );
  assert.ok(!Object.keys(dv).includes("query"));
});
