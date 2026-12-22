/**
 * 端到端自测（不依赖 Lua 侧）：spawn `node runtime/src/index.js`。
 *
 * 1. hello 行 → 断言恰好一行合法 JSON 响应（stdout 无其它输出）；
 * 2. execute_dataviewjs 行（内联 3 个 pages + dv.table 脚本）→ 断言
 *    result.type === "table" 且行值正确；
 * 3. shutdown → 进程退出码 0。
 *
 * 通过时打印 `selftest OK` 并以 0 退出；任何断言失败打印原因并以 1 退出。
 *
 * 用法：`node runtime/selftest.js`
 */

import { spawn } from "node:child_process";
import assert from "node:assert/strict";
import { fileURLToPath } from "node:url";

const INDEX_JS = fileURLToPath(new URL("./src/index.js", import.meta.url));

/** 与 protocol §3 一致的内联 pages（3 个，含中文与 date 标记）。 */
const PAGES = [
  {
    id: "10-Work/math.md",
    file: {
      name: "math", path: "10-Work/math.md", folder: "10-Work", ext: "md",
      size: 1024, ctime: 1790000000, mtime: 1791000000,
      tags: ["数学"], links: [], tasks: [],
    },
    fields: { status: "todo", due: { type: "date", value: "2026-11-13" }, title: "数学笔记" },
  },
  {
    id: "10-Work/english.md",
    file: {
      name: "english", path: "10-Work/english.md", folder: "10-Work", ext: "md",
      size: 2048, ctime: 1790000200, mtime: 1791000200,
      tags: ["英语"], links: [], tasks: [],
    },
    fields: { status: "done", title: "英语笔记" },
  },
  {
    id: "index.md",
    file: {
      name: "index", path: "index.md", folder: "", ext: "md",
      size: 512, ctime: 1790000100, mtime: 1791000100,
      tags: [], links: [], tasks: [],
    },
    fields: { status: "todo" },
  },
];

const EXEC_CODE = `dv.table(
  ["文件名", "状态", "标题"],
  dv.pages('"10-Work"')
    .sort((p) => p.file.name, "desc")
    .map((p) => [p.file.name, p.status, p.title])
    .array()
)`;

/** @param {number} ms */
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

async function main() {
  const child = spawn(process.execPath, [INDEX_JS], {
    stdio: ["pipe", "pipe", "pipe"],
    windowsHide: true,
  });

  /** @type {any[]} */
  const stdoutLines = [];
  let stdoutRest = "";
  let stderrText = "";
  /** @type {{id: string, resolve: (v: any) => void, reject: (e: Error) => void, timer: NodeJS.Timeout}[]} */
  const waiters = [];
  let exited = false;
  let exitCode = null;

  child.stdout.setEncoding("utf8");
  child.stdout.on("data", (chunk) => {
    stdoutRest += chunk;
    let idx;
    while ((idx = stdoutRest.indexOf("\n")) >= 0) {
      const raw = stdoutRest.slice(0, idx).replace(/\r$/, "");
      stdoutRest = stdoutRest.slice(idx + 1);
      if (raw === "") continue;
      let msg;
      try {
        msg = JSON.parse(raw);
      } catch (err) {
        msg = { __unparsed: raw, __error: String(err) };
      }
      stdoutLines.push(msg);
      for (const w of waiters.filter((w) => w.id === msg.request_id)) {
        waiters.splice(waiters.indexOf(w), 1);
        clearTimeout(w.timer);
        w.resolve(msg);
      }
    }
  });
  child.stderr.setEncoding("utf8");
  child.stderr.on("data", (c) => { stderrText += c; });

  const exitedPromise = new Promise((resolve) => {
    child.on("exit", (code) => {
      exited = true;
      exitCode = code;
      for (const w of waiters.splice(0)) {
        clearTimeout(w.timer);
        w.reject(new Error(`runtime exited (${code}) while waiting for ${w.id}`));
      }
      resolve(code);
    });
  });

  /**
   * @param {string} id
   * @param {number} [timeoutMs]
   */
  function waitFor(id, timeoutMs = 10000) {
    const existing = stdoutLines.find((l) => l.request_id === id);
    if (existing) return Promise.resolve(existing);
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        const i = waiters.findIndex((w) => w.timer === timer);
        if (i >= 0) waiters.splice(i, 1);
        reject(new Error(`timeout waiting for ${id}; got ${JSON.stringify(stdoutLines)}\nstderr:\n${stderrText}`));
      }, timeoutMs);
      waiters.push({ id, resolve, reject, timer });
    });
  }

  /** @param {any} obj */
  const send = (obj) => child.stdin.write(JSON.stringify(obj) + "\n");

  try {
    // ---- 1. hello：恰好一行合法 JSON 响应 ----
    send({ protocol: 1, request_id: "st-hello", type: "hello" });
    const hello = await waitFor("st-hello");
    await sleep(120); // 给任何多余的 stdout 输出以暴露机会
    assert.equal(stdoutLines.length, 1, `hello 后应恰好 1 行响应，实际 ${stdoutLines.length}: ${JSON.stringify(stdoutLines)}`);
    assert.equal(stdoutRest, "", `stdout 残留未换行内容: ${JSON.stringify(stdoutRest)}`);
    assert.equal(hello.protocol, 1);
    assert.equal(hello.request_id, "st-hello");
    assert.equal(hello.success, true);
    assert.deepEqual(hello.errors, []);
    assert.equal(hello.result.type, "hello");
    assert.equal(hello.result.runtime, "nvim-dataview-runtime");
    assert.ok(hello.result.luxon === "npm" || hello.result.luxon === "fallback");
    console.log(`[selftest] hello OK (node=${hello.result.node}, luxon=${hello.result.luxon})`);

    // ---- 2. execute_dataviewjs：dv.table 行值正确 ----
    send({
      protocol: 1,
      request_id: "st-exec",
      type: "execute_dataviewjs",
      context: { vault_root: "D:/notes", current_file: "10-Work/index.md" },
      pages: PAGES,
      current: null,
      code: EXEC_CODE,
    });
    const exec = await waitFor("st-exec");
    assert.equal(exec.success, true, `execute 应成功: ${JSON.stringify(exec.errors)}`);
    assert.equal(exec.result.type, "table");
    assert.deepEqual(exec.result.headers, ["文件名", "状态", "标题"]);
    // sort desc by file.name: math > english（m > e）→ math 先。
    assert.deepEqual(exec.result.rows, [
      ["math", "todo", "数学笔记"],
      ["english", "done", "英语笔记"],
    ]);
    console.log(`[selftest] execute OK (table ${exec.result.rows.length}x${exec.result.headers.length})`);

    // ---- 3. shutdown → 退出码 0 ----
    send({ protocol: 1, request_id: "st-shutdown", type: "shutdown" });
    const code = await Promise.race([
      exitedPromise,
      sleep(5000).then(() => "timeout"),
    ]);
    assert.equal(code, 0, `shutdown 后退出码应为 0，实际 ${code}`);
    console.log("[selftest] shutdown OK (exit code 0)");
    console.log("selftest OK");
    process.exit(0);
  } catch (err) {
    console.error("selftest FAILED:", err && err.stack ? err.stack : err);
    if (stderrText) console.error("--- runtime stderr ---\n" + stderrText);
    try { child.kill(); } catch { /* ignore */ }
    process.exit(1);
  } finally {
    if (!exited) {
      try { child.kill(); } catch { /* ignore */ }
    }
  }
}

await main();
