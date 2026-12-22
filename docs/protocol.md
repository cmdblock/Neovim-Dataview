# nvim-dataview 通信协议与数据契约（Protocol v1）

> 本文件是 Lua 引擎与 Node.js 运行时之间的**绑定契约**。
> 两侧实现不得偏离；修改协议必须同步修改本文件、两侧实现与测试。
> 上位文档：`开发文档.md`（§4.2、§6.6、§7、§9.1）。

## 0. 全局约定

- 编码：UTF-8。所有 JSON 序列化禁止 BOM。
- 路径：一律使用 Vault 相对路径 + 正斜杠 `/`（例 `10-Work/math.md`）。`vault_root` 为绝对路径（Windows 盘符保留，如 `D:/yanjiu/Notes`）。
- 时间：`ctime`/`mtime` 为 Unix **秒**（整数）。
- 单一解析源：**Frontmatter 与页面索引只由 Lua 索引层解析构建**。Node 运行时**不读 Vault 文件**，页面数据全部来自请求中的 `pages`/`current`。因此 dv.io.* 在第一阶段不提供（返回明确 Unsupported 错误）。
- 兼容性原则：不支持的语法/API 必须**显式报错**，禁止静默转换或忽略。

## 1. 传输：NDJSON over stdio

- Lua 用 `jobstart({ node_path, <abs>/runtime/src/index.js }, { rpc=false, ... })` 以**参数数组**启动常驻运行时（不经过 shell）。
- 每行一条消息 = 一个 JSON 对象 + `\n`。stdin 为请求，stdout 为响应。
- **stdout 只允许出现协议行**；一切日志走 stderr。
- 分帧：按行缓冲，允许一条 stdout chunk 含 0..n 行、或一行被拆到多个 chunk。
- 每个响应必须回显 `request_id`。运行时对同一 request_id 恰好响应一次。
- 未知消息类型 / 非法 JSON / 协议版本不符 → 该请求返回 `errors:[{type:"ProtocolError", ...}]`，进程不退出。
- 请求行大小上限 `max_request_bytes`（默认 33554432）。超限 Lua 侧直接报错，不发送。
- 响应大小上限 `limits.max_output_bytes`（默认 1048576，可配）。运行时超限时输出
  `{success:false, errors:[{type:"OutputLimit",...}]}`，绝不输出被截断的半截 JSON。

### 取消与超时

- 运行时对每个请求在**独立 worker 线程**中执行用户脚本（`runtime/src/engine/worker.js`），硬性超时 `limits.timeout_ms`（默认 5000）。超时 → terminate worker → 响应 `TimeoutError`。
- Lua 侧看门狗：`timeout_ms + 3000` 内未收到响应 → 视为运行时挂死 → 杀掉并重启进程，对应请求返回 `TimeoutError`；其余 pending 请求一并失败。
- 取消 = 杀进程重启（协议无带内 cancel，记录为 Partial）。

## 2. 消息格式

### 2.1 请求（Lua → Node）

所有请求公共字段：`protocol: 1`、`request_id: string`、`type`。

```jsonc
// 握手（进程启动后立即发送，且只允许在 hello 成功前排队其他请求）
{ "protocol": 1, "request_id": "h1", "type": "hello" }

// 执行 DataviewJS
{
  "protocol": 1,
  "request_id": "q-17-1",
  "type": "execute_dataviewjs",
  "context": { "vault_root": "D:/notes", "current_file": "10-Work/index.md" | null },
  "pages":   [ /* Page[]，见 §3 */ ],
  "current":  /* Page | null（当前 buffer 的页面，未保存时由 buffer 现场构建） */,
  "code": "dv.list(dv.pages().map(p => p.file.name).array())",
  "limits": { "timeout_ms": 5000, "max_output_bytes": 1048576 }
}

// 关闭（尽力而为，不要求响应；Lua 等待 ≤500ms 后 jobstop）
{ "protocol": 1, "request_id": "s1", "type": "shutdown" }
```

### 2.2 响应（Node → Lua）

```jsonc
{ "protocol": 1, "request_id": "h1", "success": true,
  "result": { "type": "hello", "runtime": "nvim-dataview-runtime", "version": "0.1.0",
              "node": "v26.x", "luxon": "npm" | "fallback" },
  "errors": [] }

{ "protocol": 1, "request_id": "q-17-1", "success": true, "result": /* Result §4 */, "errors": [] }

{ "protocol": 1, "request_id": "q-17-1", "success": false, "result": null,
  "errors": [ { "type": "SyntaxError", "message": "...", "line": 3, "stack": "..." } ] }
```

`error.type` 取值：`SyntaxError | TypeError | RangeError | ReferenceError | TimeoutError |
OutputLimit | ProtocolError | UnsupportedError | RuntimeError | Crash`。
`line` 为用户代码中的 1-based 行号（可得则给，否则 null）。`stack` 可选、仅供展示/日志。

## 3. Page（统一页面数据，由 Lua 索引产出）

```jsonc
{
  "id": "10-Work/math.md",
  "file": {
    "name": "math",           // 不含扩展名
    "path": "10-Work/math.md",
    "folder": "10-Work",      // 根目录文件为 ""
    "ext": "md",
    "size": 1024,
    "ctime": 1790000000,      // Unix 秒
    "mtime": 1791000000,
    "tags": ["数学", "学习"],
    "links": ["other-note"],  // 出站链接目标名（见 §3.3）
    "tasks": [ { "text": "写总结", "completed": false, "line": 12, "section": "## 任务" } ]
  },
  "fields": { "status": "todo", "priority": 3, "due": { "type": "date", "value": "2026-11-13" } }
}
```

规则：

1. `fields` = frontmatter 顶层键值（保留原始类型；嵌套对象原样保留）。
   frontmatter 中的 `file` 键被丢弃（命名空间冲突，记录为已知限制）。
2. **日期归一化（索引层执行）**：frontmatter 字符串值匹配
   `^\d{4}-\d{2}-\d{2}$` 或 `^\d{4}-\d{2}-\d{2}[T ]\d{2}:\d{2}(:\d{2})?` 时，
   转为 `{ "type": "date", "value": "<ISO，空格归一为T>" }`。两侧引擎据此统一处理日期，
   JS 侧用 luxon（或 fallback）包装为可比较对象。
3. `file.tags` = frontmatter `tags`（数组或字符串，字符串按逗号/空白切分、去 `#` 前缀）
   ∪ 正文 `#tag`（跳过围栏代码块内）。`file.links` = 正文 `[[wikilink|alias]]`（取 target，去 `#` 锚点）
   与 `[t](relative.md)`（取目标文件名，不含 `.md`/锚点；跳过 http(s)、`mailto:`、`#`）。
4. `file.tasks` = 正文 `- [ ]` / `- [x]` 行；`text` 为去掉复选框标记后的内容；`line` 为 1-based 行号。
5. 不存在的属性 → 空值（JS `undefined`/Lua `nil`），不得报错。
6. 未保存 buffer 的 current page：`file.ctime/mtime` = 0，`path` 为空串时 `file.name = ""`，其余按 buffer 内容解析。

## 4. Result（统一结果类型，两个引擎共同产出）

```jsonc
table     { "type":"table", "headers":string[], "rows":Cell[][],
            "source_paths"?: (string|null)[] }      // DQL 必给；JS 可省略
list      { "type":"list",  "items":Cell[],  "source_paths"?: (string|null)[] }
task      { "type":"task",  "items": [ {"text":string,"completed":bool,"path":string|null,"line":int|null} ] }
header    { "type":"header","level":1..6, "text":string }
paragraph { "type":"paragraph","text":string }
span      { "type":"span",  "text":string }
document  { "type":"document","blocks":Result[] }   // 混合输出（dv.header+dv.list…）
json      { "type":"json",  "text":string }         // 任意值兜底展示
error     { "type":"error", "text":string }         // 引擎侧软错误
```

- `dv.*` 输出恰 0 块 → `list`（items 空）；1 块 → 该块原样；≥2 块 → `document`。
- `source_paths[i]`：该行的可跳转文件（Vault 相对路径或绝对路径），无则 null。
  JS 结果省略此字段时，渲染器回退：行内第一个 `link`/`task` cell 的 `path`。

### 4.1 Cell 值域

```
Cell := string | number | boolean | null | Cell[] | Link | DateVal | DurationVal | TaskVal | JsonText
Link        { "type":"link", "path":string, "display":string }
DateVal     { "type":"date", "value":"2026-11-13T00:00:00" 或 "2026-11-13" }
DurationVal { "type":"duration", "value":"P1DT2H", "display":string }
TaskVal     { "type":"task", "text":string, "completed":bool, "path":string|null }
JsonText    { "type":"json", "text":string }
```

- `Cell[]` 渲染为 `a, b`（递归，跳过 null）。
- Node 序列化规则（`utils/serialize.js`）：luxon DateTime→DateVal；luxon Duration→DurationVal；
  Page→Link(path=id, display=file.name)；Task→TaskVal；DataArray→Cell[]；
  Map/普通对象→JsonText（键排序，循环引用→`"[Circular]"`）；函数→`"function"`；
  JS Date→DateVal；undefined/null→null。**除上述外禁止把未定义结构直接透传**。

## 5. DataviewJS 兼容子集（v1 承诺范围）

支持：`dv.pages(src)`（`undefined`/`""`→全部；`'"folder"'`→路径前缀；`'#tag'`→标签）；
`dv.page(path)`；`dv.current()`；`dv.array(x)`；`dv.isArray(x)`；`dv.table(headers, rows)`；
`dv.list(...items|array)`；`dv.header(level,text)`；`dv.paragraph(content)`；`dv.span(content)`；
`dv.el(tag, content, opts)`（有限：仅按文本渲染，见兼容性表）；`dv.taskList(hide?)`（当前页任务）；
`dv.date(input, fmt?)`；`dv.duration(input, unit?)`。

DataArray 方法：`where filter map flatMap sort groupBy distinct limit slice first last array join`
+ `length`，可迭代，`sort(fn,"asc"|"desc")`。`groupBy` 元素为 `{key, rows: DataArray}`。

其余一切 `dv.*`（`query execute ds view io metadata icon formatting toMarkdown markdownGenerator` …）
→ 抛 `UnsupportedError: dv.xxx() is not implemented in nvim-dataview (see docs/api-compatibility.md)`。

沙箱全局：只有 `dv` 及语言内在对象（Object/Array/JSON/Math/Date/Promise/文本编码等）。
**无** `require`、`process`、`fs`、`globalThis.fetch`、`Buffer`。`console.*` 转发到运行时 stderr。
代码在 `async` 函数中执行 → 支持顶层 `await`；但无限循环依赖 worker terminate 兜底。

## 6. 版本

- `protocol` 固定为整数 1；两侧启动时校验，不符 → ProtocolError。
- 运行时版本字符串仅用于 `:DataviewInfo` 展示。
- 修订 2026-12-22：`context.current_file` 允许 `null`（无当前文件场景；集成测试暴露的契约含糊处）。
