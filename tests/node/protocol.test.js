/**
 * 协议层测试：坏 JSON → ProtocolError 响应不崩、request_id 回显、
 * limits 缺省、hello 形状（spawn 子进程 + normalizeLimits 单元）。
 */

import test, { before, after } from "node:test";
import assert from "node:assert/strict";
import { RuntimeClient } from "./runtime-client.js";
import {
  normalizeLimits, validateExecute, parseRequest, DEFAULT_LIMITS, PROTOCOL_VERSION, RUNTIME_VERSION,
} from "../../runtime/src/protocol.js";

/** @type {RuntimeClient[]} */
const clients = [];
async function startClient() {
  const c = await RuntimeClient.start();
  clients.push(c);
  return c;
}
after(() => {
  for (const c of clients) c.kill();
});

test("normalizeLimits：缺省补 timeout_ms:5000 / max_output_bytes:1048576", () => {
  assert.deepEqual(normalizeLimits(undefined), { timeout_ms: 5000, max_output_bytes: 1048576 });
  assert.deepEqual(normalizeLimits(null), { ...DEFAULT_LIMITS });
  assert.deepEqual(normalizeLimits({}), { ...DEFAULT_LIMITS });
  assert.deepEqual(normalizeLimits({ timeout_ms: 100 }), { timeout_ms: 100, max_output_bytes: 1048576 });
  assert.deepEqual(normalizeLimits({ max_output_bytes: 99 }), { timeout_ms: 5000, max_output_bytes: 99 });
});

test("normalizeLimits：非法 → ProtocolError（显式，不静默）", () => {
  for (const bad of ["x", 42, [], { timeout_ms: -1 }, { timeout_ms: "fast" }, { max_output_bytes: 0 }, { timeout_ms: NaN }]) {
    assert.throws(() => normalizeLimits(bad), (err) => err.type === "ProtocolError", JSON.stringify(bad));
  }
});

test("validateExecute：结构校验与 limits 补全", () => {
  const ok = validateExecute({
    protocol: 1, request_id: "q", type: "execute_dataviewjs",
    pages: [], code: "dv.list(1)",
  });
  assert.deepEqual(ok.limits, { ...DEFAULT_LIMITS });
  assert.equal(ok.code, "dv.list(1)");
  assert.deepEqual(ok.pages, []);
  assert.equal(ok.current, null);

  const base = { protocol: 1, request_id: "q", type: "execute_dataviewjs" };
  assert.throws(() => validateExecute({ ...base, code: "x" }), (e) => e.type === "ProtocolError"); // pages 缺失
  assert.throws(() => validateExecute({ ...base, pages: [], code: 42 }), (e) => e.type === "ProtocolError");
  assert.throws(() => validateExecute({ ...base, pages: [null], code: "" }), (e) => e.type === "ProtocolError");
  assert.throws(() => validateExecute({ ...base, pages: [], code: "x", current: 5 }), (e) => e.type === "ProtocolError");
  assert.throws(() => validateExecute({ ...base, pages: [], code: "x", context: "x" }), (e) => e.type === "ProtocolError");
  assert.throws(() => validateExecute({ ...base, pages: [], code: "x", context: { vault_root: 1 } }), (e) => e.type === "ProtocolError");
  // current: null 合法、context 合法。
  assert.ok(validateExecute({ ...base, pages: [], code: "", current: null, context: { vault_root: "D:/n", current_file: "a.md" } }));
  // 契约修订 2026-12-22：current_file 允许 null（Lua 在无当前文件时发 vim.NIL）。
  assert.ok(validateExecute({ ...base, pages: [], code: "", context: { vault_root: "D:/n", current_file: null } }));
  assert.throws(() => validateExecute({ ...base, pages: [], code: "x", context: { vault_root: "D:/n", current_file: 5 } }), (e) => e.type === "ProtocolError");
});

test("parseRequest：坏 JSON / 非对象 / 缺 request_id / 协议版本 / 未知类型", () => {
  const badJson = parseRequest("{oops");
  assert.equal(badJson.ok, false);
  assert.equal(badJson.error.type, "ProtocolError");
  assert.equal(badJson.request_id, "");

  const notObj = parseRequest("[1,2]");
  assert.equal(notObj.ok, false);
  assert.equal(notObj.error.type, "ProtocolError");

  const noRid = parseRequest('{"protocol":1,"type":"hello"}');
  assert.equal(noRid.ok, false);
  assert.match(noRid.error.message, /request_id/);

  const badProto = parseRequest('{"protocol":2,"request_id":"x1","type":"hello"}');
  assert.equal(badProto.ok, false);
  assert.equal(badProto.request_id, "x1", "request_id 可回显时应回显");
  assert.match(badProto.error.message, /protocol version/);

  const badType = parseRequest('{"protocol":1,"request_id":"x2","type":"nope"}');
  assert.equal(badType.ok, false);
  assert.equal(badType.request_id, "x2");
  assert.match(badType.error.message, /message type/);

  const good = parseRequest('{"protocol":1,"request_id":"x3","type":"hello"}');
  assert.equal(good.ok, true);
  assert.equal(good.msg.request_id, "x3");
});

test("spawn：坏 JSON 行 → ProtocolError 响应（request_id 无可回显则为空串），进程不退出且后续请求正常", async () => {
  const c = await startClient();
  c.sendRaw('{"protocol":1,"request_id":"bad-1",'); // 截断的 JSON
  // 无法解析的行没有 request_id 可回显 → 响应 id 为 ""。
  const resp = await c.waitFor("");
  assert.equal(resp.protocol, PROTOCOL_VERSION);
  assert.equal(resp.request_id, "");
  assert.equal(resp.success, false);
  assert.equal(resp.result, null);
  assert.equal(resp.errors[0].type, "ProtocolError");
  assert.match(resp.errors[0].message, /invalid JSON/);
  assert.equal(c.exited, false, "进程不应退出");

  // 服务继续处理下一个请求。
  c.send({ protocol: 1, request_id: "after-bad", type: "hello" });
  const hello = await c.waitFor("after-bad");
  assert.equal(hello.success, true);
});

test("spawn：未知消息类型 → ProtocolError；request_id 回显", async () => {
  const c = await startClient();
  c.send({ protocol: 1, request_id: "t-1", type: "drop_tables" });
  const resp = await c.waitFor("t-1");
  assert.equal(resp.request_id, "t-1");
  assert.equal(resp.success, false);
  assert.equal(resp.errors[0].type, "ProtocolError");

  c.send({ protocol: 99, request_id: "t-2", type: "hello" });
  const resp2 = await c.waitFor("t-2");
  assert.equal(resp2.request_id, "t-2");
  assert.equal(resp2.errors[0].type, "ProtocolError");
});

test("spawn：hello 形状（协议 §2.2）+ request_id 回显", async () => {
  const c = await startClient();
  c.send({ protocol: 1, request_id: "h-echo", type: "hello" });
  const resp = await c.waitFor("h-echo");
  assert.equal(resp.protocol, 1);
  assert.equal(resp.request_id, "h-echo");
  assert.equal(resp.success, true);
  assert.deepEqual(resp.errors, []);
  const r = resp.result;
  assert.equal(r.type, "hello");
  assert.equal(r.runtime, "nvim-dataview-runtime");
  assert.equal(r.version, RUNTIME_VERSION);
  assert.match(r.node, /^v\d+/);
  assert.ok(r.luxon === "npm" || r.luxon === "fallback", `luxon 应如实上报，得到 ${r.luxon}`);
});
