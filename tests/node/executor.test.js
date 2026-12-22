/**
 * 执行器端到端测试（spawn 运行时子进程，覆盖完整 index 消息处理链路）：
 * 正常脚本、throw、语法错误、超时+服务续命、async/await、OutputLimit、
 * 沙箱 ReferenceError、并发请求 request_id 配对。
 */

import test, { before, after } from "node:test";
import assert from "node:assert/strict";
import { RuntimeClient, execRequest } from "./runtime-client.js";
import { makePages, makeCurrent } from "./fixtures.js";

/** @type {RuntimeClient} */
let client;

before(async () => {
  client = await RuntimeClient.start();
  // 握手（协议要求 hello 先行）。
  client.send({ protocol: 1, request_id: "boot", type: "hello" });
  const hello = await client.waitFor("boot");
  assert.equal(hello.success, true);
});

after(() => {
  client?.kill();
});

test("正常脚本：dv.table → Result table 且行值正确", async () => {
  client.send(execRequest("ok-1", `
dv.table(["名称", "状态"], [
  ["数学笔记", "todo"],
  ["英语笔记", "done"],
])
`, { pages: makePages() }));
  const resp = await client.waitFor("ok-1");
  assert.equal(resp.success, true, JSON.stringify(resp.errors));
  assert.equal(resp.result.type, "table");
  assert.deepEqual(resp.result.headers, ["名称", "状态"]);
  assert.deepEqual(resp.result.rows, [["数学笔记", "todo"], ["英语笔记", "done"]]);
});

test("正常脚本：dv.pages 链式 + 顶层 await", async () => {
  client.send(execRequest("ok-2", `
const names = dv.pages('"10-Work"').sort((p) => p.file.name).map((p) => p.file.name).array();
dv.list(names)
`, { pages: makePages() }));
  const resp = await client.waitFor("ok-2");
  assert.equal(resp.success, true, JSON.stringify(resp.errors));
  assert.deepEqual(resp.result, { type: "list", items: ["english", "math"] });
});

test("throw → error.type/message/line（用户行号）", async () => {
  // 第 1 行 dv.paragraph，第 2 行 throw。
  client.send(execRequest("err-throw", `dv.paragraph("x");
throw new Error("boom");`));
  const resp = await client.waitFor("err-throw");
  assert.equal(resp.success, false);
  const err = resp.errors[0];
  assert.equal(err.type, "RuntimeError");
  assert.match(err.message, /boom/);
  assert.equal(err.line, 2, `line 应为 2，得到 ${err.line}`);
});

test("语法错误 → SyntaxError + line", async () => {
  client.send(execRequest("err-syntax", `dv.list(1);
const x = ;`));
  const resp = await client.waitFor("err-syntax");
  assert.equal(resp.success, false);
  const err = resp.errors[0];
  assert.equal(err.type, "SyntaxError");
  assert.ok(Number.isInteger(err.line) && err.line >= 1, `line 应为 >=1 整数，得到 ${err.line}`);
});

test("TypeError/ReferenceError 类型正确", async () => {
  client.send(execRequest("err-type", `null.foo;`));
  const r1 = await client.waitFor("err-type");
  assert.equal(r1.errors[0].type, "TypeError");

  client.send(execRequest("err-ref", `someUndeclaredThing;`));
  const r2 = await client.waitFor("err-ref");
  assert.equal(r2.errors[0].type, "ReferenceError");
});

test("死循环 while(true){} → TimeoutError，且服务继续处理下一个请求", async () => {
  client.send(execRequest("loop-1", `while (true) {}`, { limits: { timeout_ms: 500 } }));
  const resp = await client.waitFor("loop-1", 10000);
  assert.equal(resp.success, false);
  assert.equal(resp.errors[0].type, "TimeoutError");
  assert.match(resp.errors[0].message, /500ms/);

  // 同一服务进程继续处理后续请求（不挂死、不退出）。
  client.send(execRequest("after-loop", `dv.list("still-alive")`));
  const after = await client.waitFor("after-loop");
  assert.equal(after.success, true, JSON.stringify(after.errors));
  assert.deepEqual(after.result, { type: "list", items: ["still-alive"] });
  assert.equal(client.exited, false, "服务进程不应退出");
});

test("async await sleep 脚本正常（setTimeout 注入生效）", async () => {
  client.send(execRequest("sleep-1", `
await new Promise((r) => setTimeout(r, 60));
dv.list("slept")
`));
  const resp = await client.waitFor("sleep-1");
  assert.equal(resp.success, true, JSON.stringify(resp.errors));
  assert.deepEqual(resp.result, { type: "list", items: ["slept"] });
});

test("海量输出 → OutputLimit（完整 JSON，非截断）", async () => {
  client.send(execRequest("big-out", `
dv.list(Array.from({ length: 50000 }, () => "x".repeat(40)))
`, { limits: { timeout_ms: 20000 } }));
  const resp = await client.waitFor("big-out", 30000);
  // waitFor 内已 JSON.parse 成功 → 单行完整 JSON。
  assert.equal(resp.success, false);
  assert.equal(resp.errors[0].type, "OutputLimit");
  assert.equal(resp.result, null);
});

test("沙箱：require/process/fs/fetch/Buffer → ReferenceError", async () => {
  for (const [id, code] of [
    ["sb-require", `require("fs")`],
    ["sb-process", `process.exit(0)`],
    ["sb-fs", `fs.readFileSync("x")`],
    ["sb-fetch", `fetch("http://example.com")`],
    ["sb-buffer", `Buffer.from("x")`],
  ]) {
    client.send(execRequest(id, code));
    const resp = await client.waitFor(id);
    assert.equal(resp.success, false, `${code} 不应执行成功`);
    assert.equal(resp.errors[0].type, "ReferenceError", `${code} 应 ReferenceError，得到 ${resp.errors[0].type}: ${resp.errors[0].message}`);
  }
  // 服务仍存活（process.exit(0) 未逃逸）。
  assert.equal(client.exited, false);
});

test("沙箱：console.log 不污染 stdout（仅协议行）", async () => {
  client.send(execRequest("sb-console", `console.log("noisy"); dv.list("ok")`));
  const resp = await client.waitFor("sb-console");
  assert.equal(resp.success, true, JSON.stringify(resp.errors));
  assert.deepEqual(resp.result, { type: "list", items: ["ok"] });
  // stdout 收到的每一行都必须是合法 JSON 协议行。
  for (const line of client.lines) {
    assert.equal(line.__unparsed, undefined, `stdout 出现非协议行: ${line.__unparsed}`);
    assert.equal(line.protocol, 1);
  }
  // stderr 应捕获到 console.log 转发（前缀 [nvim-dataview]）。
  assert.match(client.stderr, /\[nvim-dataview\][\s\S]*noisy/);
});

test("两个并发请求：响应 id 正确配对、互不串扰", async () => {
  // 同时写入两条（不等响应），随后分别等待。
  client.send(execRequest("conc-a", `await new Promise((r) => setTimeout(r, 40)); dv.list("A")`));
  client.send(execRequest("conc-b", `dv.list("B")`));
  const [ra, rb] = await Promise.all([client.waitFor("conc-a"), client.waitFor("conc-b")]);
  assert.equal(ra.request_id, "conc-a");
  assert.deepEqual(ra.result, { type: "list", items: ["A"] });
  assert.equal(rb.request_id, "conc-b");
  assert.deepEqual(rb.result, { type: "list", items: ["B"] });
});

test("current 页面注入：dv.current() 与 taskList 走完整链路", async () => {
  client.send(execRequest("cur-1", `
dv.table(["当前", "任务数"], [[dv.current().file.name, dv.current().file.tasks.length]])
`, { pages: makePages(), current: makeCurrent() }));
  const resp = await client.waitFor("cur-1");
  assert.equal(resp.success, true, JSON.stringify(resp.errors));
  assert.deepEqual(resp.result.rows, [["math", 1]]);
});

test("this.app.workspace.getActiveFile()：返回当前查询源文件（Partial shim）", async () => {
  client.send(execRequest("app-1", `
const f = this.app.workspace.getActiveFile();
dv.paragraph(f ? f.path : "null")
`, {}));
  const resp = await client.waitFor("app-1");
  assert.equal(resp.success, true, JSON.stringify(resp.errors));
  assert.deepEqual(resp.result, { type: "paragraph", text: "10-Work/index.md" });
  // current_file 为 null 时返回 null（无当前文件）
  client.send(execRequest("app-2", `
const f = this.app.workspace.getActiveFile();
dv.paragraph(f === null ? "null" : "has")
`, { context: { vault_root: "D:/notes", current_file: null } }));
  const resp2 = await client.waitFor("app-2");
  assert.equal(resp2.success, true, JSON.stringify(resp2.errors));
  assert.deepEqual(resp2.result, { type: "paragraph", text: "null" });
});
