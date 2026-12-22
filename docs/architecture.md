# 架构

本文描述 nvim-dataview 的实际代码结构（以仓库为准）。契约（Page / Result /
NDJSON 消息格式）以 [`docs/protocol.md`](protocol.md) 为唯一权威。

## 1. 设计原则

1. **正确性 > 架构稳定性 > 兼容性 > 性能 > 界面美观**：宁可不支持也不静默近似。
2. **单一 YAML 解析源**：只有 Lua 侧解析 frontmatter，Node 运行时**不读 vault**，
   只接收 Lua 发来的 Page JSON。
3. **DQL 不依赖 Node.js**：DQL 引擎是纯 Lua 同步求值；Node 缺失/崩溃只影响
   `dataviewjs` 块，且永远不会阻止插件加载。
4. **只读 vault**：插件不写任何用户文件；结果窗口是 `nofile` 暂存缓冲区。
5. **显式失败**：子集外的 DQL 语法 → `{type:"error"}` Result；子集外的
   `dv.*` → `UnsupportedError`。两者都渲染在结果窗口里。

## 2. 双引擎总览

```
             ┌──────────────────────── Neovim (Lua) ────────────────────────┐
  :Dataview  │ init.lua ─► core/blocks.lua（光标处 fenced block 的 lang+code）│
             │      │                                                        │
             │      ├─ lang=dataview ──► dql/parser → dql/query             │
             │      │                     (evaluator；纯 Lua 同步)            │
             │      │                        ▲                              │
             │      │                        │ pages[] / this               │
             │      │                        │                              │
             │      └─ lang=dataviewjs ─► node/executor.lua                 │
             │                               │  execute_dataviewjs (NDJSON) │
             │                               ▼                              │
             │  core/{vault,frontmatter,index,cache}.lua                    │
             │      │ 扫描 → frontmatter(纯 Lua YAML) → Page                 │
             │      ▼                                                       │
             │  Result (protocol.md §4) ─► renderer/* ─► ui/window.lua 浮窗  │
             └──────────────────────────────────────────────────────────────┘
                                              │ stdin/stdout（一行一条 JSON）
                                              ▼
             ┌──────────────── Node 运行时 (runtime/src) ────────────────────┐
             │ index.js → protocol.js → engine/executor.js                   │
             │   → worker_threads worker → engine/worker.js                 │
             │       → node:vm 上下文 { dv, console, timers, TextEncoder… } │
             │       → dataview/{api,data-array,pages,file,tasks,render}.js │
             │       → adapters/luxon.js（npm luxon 或内置 fallback 子集）   │
             └──────────────────────────────────────────────────────────────┘
```

## 3. 模块职责（实际文件树）

### Lua 侧（`lua/dataview/` + `plugin/dataview.lua`）

| 文件 | 职责 |
| --- | --- |
| `plugin/dataview.lua` | 入口守卫（`vim.g.loaded_dataview`）→ `require("dataview").bootstrap()`；不启动 Node、不碰配置 |
| `init.lua` | `setup()`；6 个命令的实现与注册；引擎路由（`dataview`→DQL，`dataviewjs`→JS）；`current_page()`、`run_dql()`、`refresh()`、`info()`、`reindex()` |
| `config.lua` | 默认值、深合并、逐键校验、`vault_root` 解析（显式配置 → 向上找 `.obsidian` → `getcwd()`） |
| `autocmd.lua` | `BufWritePost`（`.md` → `index.update(rel)` + 500ms 防抖自动刷新）、`BufEnter` 轻量检查、`VimResized` 重新定位窗口、`VimLeavePre` 关闭运行时 |
| `core/blocks.lua` | 在缓冲区中定位光标所在的 ` ```dataview ` / ` ```dataviewjs ` 围栏块（返回 lang、代码行、起止行号） |
| `core/vault.lua` | 递归扫描 vault（libuv，按 `scan.exclude` 排除目录、按 `scan.extensions` 过滤），只读读取文件；不越出 vault 根 |
| `core/frontmatter.lua` | 定位开头 `---` 块；预归一化简单 flow 集合（`[a, b]`）；调用 vendored YAML 解析；把日期字符串归一化为 `{type:"date"}` 标记；丢弃与内置冲突的顶层 `file` 键；解析失败不抛错，返回空 fields + warnings |
| `core/index.lua` | Page 构建（`file.*` 字段、正文标签/链接/任务扫描）；全量构建 `build_once()`、异步分批重建 `rebuild()`、增量更新 `update(path)`/`remove_file()`、`page_from_lines()`（当前缓冲区优先）、`rel_of()`、`stats()` |
| `core/cache.lua` | 进程内解析缓存 `store[rel] = {mtime, size, page, warnings}`；`enabled=false` 时 `set` 为空操作 |
| `core/protocol.lua` | NDJSON 编解码（`vim.json`）、请求构造器（`hello`/`execute_dataviewjs`/`shutdown`）、单行 32MiB 上限 |
| `dql/parser.lua` | DQL 子集词法/语法分析（TABLE/LIST/FROM/WHERE/SORT/LIMIT、比较、AND/OR/NOT、括号、`contains()`、字面量、点分路径）；子集外一律返回 `unsupported in nvim-dataview v1: <token>` |
| `dql/evaluator.lua` | 表达式求值：路径解析（`file.*`/`this.*`/frontmatter）、类型化比较（无隐式转换）、`contains()`、`file.link`→Link 单元、`file.mtime/ctime`→Date 单元 |
| `dql/query.lua` | 执行管线：parse → FROM 过滤 → WHERE → 稳定多键 SORT → LIMIT → Result（`table`/`list`，附 `source_paths` 供跳转）；任何失败都转 `{type:"error"}` |
| `node/process.lua` | `jobstart` argv 数组（无 shell，Windows 安全）启动 Node 子进程；stdout 按行回调、stderr 记录、退出回调 |
| `node/runtime.lua` | 常驻运行时状态机：`stopped → starting → ready / unavailable`；hello 握手（5s 超时）；启动期请求排队 `queue`；每请求看门狗（`timeout_ms + 3000` → 失败所有 pending 并杀进程）；崩溃后最多重启一次；`setup()` 重配置；`shutdown()` |
| `node/executor.lua` | 组装 `execute_dataviewjs` 请求（当前 buffer 的 Page + 全量 pages + limits）并调用 `runtime.request`；把运行时错误映射为协议 §4 error Result（`Unavailable` → "Node.js runtime unavailable: … Dataview (DQL) still works."） |
| `renderer/init.lua` | Result → 行数组 + 高亮 + jumpmap（按 `type` 分派；`document` 递归拼接各块；`error` 渲染错误文本） |
| `renderer/table.lua` | 表格盒线渲染、`strdisplaywidth` 列宽（CJK 双宽）、表头高亮、每行 jumpmap（优先 `source_paths`，否则首个 link/task 单元） |
| `renderer/list.lua` / `renderer/task.lua` / `renderer/text.lua` | 列表、任务列表、header/paragraph/span/error 文本渲染；协议 Cell → 显示文本（date/duration/link/task/json/数组） |
| `ui/window.lua` | 浮窗：`nofile` 暂存缓冲区（`filetype=markdown` + `b:dataview_result` 标记——用户 markdown 键位/高亮在结果窗口内可用）、居中几何（宽度比例+上限，高度自适应）、复用已开窗口、`relocate()`、`toggle()`、jumpmap 存入 `b:dataview_jumpmap`、`last_result/last_meta` |
| `ui/keymaps.lua` | 结果缓冲区的 buffer-local 键位（`q`/`<Esc>`/`r`/`gg`/`G`/`<CR>`）；`<CR>` 跳转逻辑（复用窗口 → 已有缓冲区 → `:edit`，缺失文件警告） |
| `ui/highlights.lua` | 定义 `DataviewTableHeader`、`DataviewDelimiter` 等高亮组 |
| `vendor/yaml.lua` | vendored 的纯 Lua YAML 解析器（MIT，cvigilv/yaml.nvim），只读 |

### Node 侧（`runtime/src/`）

| 文件 | 职责 |
| --- | --- |
| `index.js` | 进程入口：读 stdin 逐行解析 NDJSON，处理 `hello` / `execute_dataviewjs` / `shutdown`；维护活动 worker；stdout 只写协议行 |
| `protocol.js` | 请求校验（`validateExecute` 等）、响应编码、`limits` 归一化、响应超 `max_output_bytes` 时改写为最小 `OutputLimit` 错误响应 |
| `engine/executor.js` | 每个执行请求创建独立 `worker_threads` worker；硬超时到点 `terminate()` → `TimeoutError`；错误分类（语法/运行时/超时/输出限制） |
| `engine/worker.js` | worker 线程内：`ingestPages`、`createDv`、`buildSandboxContext`、`vm.runInNewContext`（支持顶层 `await`）、收集输出块 → `buildResult` |
| `engine/sandbox.js` | vm 上下文白名单：`dv`、`console`（→ stderr）、定时器、`TextEncoder/TextDecoder` |
| `engine/context.js` | 脚本上下文辅助（当前页/输出收集器等） |
| `dataview/api.js` | `dv` 对象（Proxy）：支持集见 `SUPPORTED_DV_KEYS`；其它属性读取/赋值抛 `UnsupportedError` |
| `dataview/data-array.js` | `DataArray extends Array`：`where/sort/groupBy/distinct/limit/first/last/array` + 继承的数组方法；文档化的稳定排序与 null 置后规则 |
| `dataview/pages.js` | Page JSON → 页面视图：frontmatter 字段平铺顶层；递归把 `{type:"date"}`→luxon `DateTime`、`{type:"duration"}`→luxon `Duration`；非法值保留并 stderr 警告 |
| `dataview/file.js` | `file` 视图（`name/path/folder/ext/size/ctime/mtime/tags/links/tasks`），`ctime/mtime` 转 `DateTime` |
| `dataview/tasks.js` | 任务项校验与内部标记（序列化回 `{type:"task"}`） |
| `dataview/render.js` | 输出块收集器 → Result：0 块→空 list，1 块→原样，≥2 块→`document` |
| `utils/serialize.js` | 任意值 → 协议 Cell（`date`/`duration`/`link`/`task`/`json` 标记或标量/数组），循环引用与深度保护 |
| `utils/errors.js` | 错误类型（`ProtocolError`、`UnsupportedError`、`TimeoutError`、`OutputLimit` 等）与响应组装 |
| `adapters/luxon.js` | 优先 `import("luxon")`（npm），失败则退化为内置 fallback 子集；`hello` 中上报 `luxon: "npm" | "fallback"` |
| `selftest.js` | 独立自测：hello → execute → shutdown |

## 4. 数据流

### 4.1 `:Dataview`（DQL 块，同步）

1. `init.run_cursor()` 读当前 buffer 与光标行 → `core/blocks.find(buf, row)` 找到围栏块；找不到 → 警告并返回。
2. `engines.dql.enabled == false` → 警告并返回。
3. `run_dql(code, buf)`：
   - `index.ensure()`：首次使用时 `build_once()` 扫描 + 解析全 vault（命中缓存的页不重新解析）。
   - `this` = 当前 buffer 实时内容构建的 Page（`page_from_lines`，未保存修改也生效）。
   - `dql.query.run(code, { pages, this })`：parse → FROM → WHERE → SORT → LIMIT → Result。
4. `ui/window.open(result, meta)` → `renderer.render(result)` → 写入暂存缓冲区、设置高亮与 jumpmap、打开/复用居中浮窗。

### 4.2 `:Dataview`（DataviewJS 块，异步）

1. 同 4.1 的块定位；`engines.dataviewjs.enabled == false` → 警告并返回。
2. `run_js(code, buf, meta)`：
   - `current` = 当前 buffer 的 Page；`current_file` = 源文件相对路径（无则 `null`）。
   - `node/executor.execute(code, { current, current_file, vault_root }, cb)`：
     - `index.ensure()` → `pages = index.get_pages()`（全部 Page）。
     - 请求 = `{ protocol:1, request_id, type:"execute_dataviewjs", code, pages, current, context:{vault_root, current_file}, limits:{timeout_ms, max_output_bytes} }`。
     - `runtime.request`：`stopped` 时先 `start_process()`（`jobstart(node, [entry], …)` → 发 `hello`）；`starting` 期间入队；`ready` 后 `send` 写一行 JSON 到 stdin，并登记 pending + 看门狗计时器。
3. 运行时（见 §6）执行脚本，stdout 返回一行 JSON 响应；`runtime.on_line` 按 `request_id` 找到 pending，停止看门狗，回调 `cb(result, err)`。
4. `cb`：成功 → `window.open(result, meta)`；失败 → `executor.error_result(err)` → `window.open(error_result, meta)`（错误同样显示在浮窗里，不影响 Neovim）。

### 4.3 其他命令

- `:DataviewRefresh`：取 `window.get_last()`（上次的 `code/bufnr/engine/path/…`）→ DQL 走 `run_dql`，JS 走 `run_js`（不抢焦点 `enter=false`）。
- `:DataviewToggle`：窗口开着就关；关着且存在 `last_result` 就用它重新打开（不重新执行）。
- `:DataviewReindex`：`index.rebuild(cb)` —— 清空索引与缓存，异步分批（每批 50 个文件，`vim.defer_fn(step, 0)`）重建；完成时回显 `reindexed N files (parsed …, reused …, errors …, warnings …)`。
- `:DataviewInfo`：不回显 `vim.notify`，直接 `nvim_echo` 多行文本（vault_root、pages、cache、warnings、引擎开关、runtime 状态/版本/restarts、pending 请求数、last stderr、最多 10 条 warning）。

## 5. 索引与缓存生命周期

| 操作 | 行为 |
| --- | --- |
| 首次查询 / `index.ensure()` | `state.built == false` → `build_once()`：`vault.scan()` → 对每个文件查 `cache.get(rel)`，`mtime` 与 `size` 都相同则复用 `entry.page`，否则读取+解析并 `cache.set(rel, mtime, size, page, warnings)` |
| **切换 vault（多库）** | `ensure()` 发现 `cfg.vault_root()` ≠ `state.vault_root` → `build_once()` 为新库重建；重建前 `cache.clear()`（缓存键仅为相对路径，不能跨库复用）并清零计数。`update()` 对"非当前索引所属库"的路径直接忽略，等待下次按库重建 |
| 保存文件（`BufWritePost`） | `index.update(rel)`：重新 stat + 解析该文件，替换 `state.pages[rel]`、更新 `state.order`（必要时排序）、刷新该路径的 warnings、写入缓存；文件消失 → `remove_file(rel)`（同时清缓存项） |
| `index.clear()` | 清空页面/顺序/warnings 并 `built=false`，**保留缓存** → 下次 `build_once()` 全量命中缓存（测试 E 验证 1000/1000 复用） |
| `index.reset()` | `clear()` + `cache.clear()` + 计数归零（测试用，真正冷路径） |
| `index.rebuild(cb)`（`:DataviewReindex`） | 先 `clear()` + `cache.clear()`（按命令语义显式丢弃缓存），再异步分批全量重建 → 全部重新解析 |
| 当前 buffer | 每次查询用 `page_from_lines(buf_lines, rel)` 从缓冲区实时内容构建 `this`/`current`，不依赖磁盘版本 |
| 缓存开关 | `cache.enabled = false` 时 `cache.set` 为空操作（仍统计 hits/misses） |
| **索引模式** | `scan.frontmatter_only = true`（默认 false）：每个文件只读头部 4 KB 解析 frontmatter、跳过正文扫描（frontmatter 未闭合自动升级读 64 KB）；模式切换与库切换一样会清缓存重建。该模式的 `vault.split_lines` 曾暴露过性能问题——gmatch 分行比 `vim.split`（C 实现）慢约 11 倍，已改为 `vim.split` |

说明：

- 缓存键是 vault 相对路径；`persistent` 配置键当前被接受但**未实现磁盘持久化**
  （进程内缓存）。
- 缓存命中要求 `mtime`（Unix 秒）与 `size` 同时相等；修改但秒级 mtime 未变且
  size 相同的极端情况可能命中旧页，用 `:DataviewReindex` 可强制刷新。
- 新建的磁盘文件不会自动进入索引（`update()` 只处理已有路径的保存事件），
  需要 `:DataviewReindex`（已知限制，见 `docs/development.md`）。

## 6. 运行时进程生命周期

```
stopped ──request──► starting ──hello ok──► ready
                        │                    │
                        │ hello 失败/超时     ├─ 看门狗超时 → 杀进程 → (on_exit) 重启(≤1 次) 或 unavailable
                        ▼                    ├─ 进程崩溃 → fail_pending/fail_queue(Crash) → 重启(≤1 次) 或 unavailable
                   unavailable               └─ shutdown 请求 → 500ms 后 stop → stopped
```

- **启动**：`vim.api.nvim_get_runtime_file("runtime/src/index.js", false)` 定位入口；
  `jobstart(node_path, { entry })`（argv 数组，不经过 shell）。
- **握手**：发 `hello`，5s 内必须收到响应（`node`/`luxon`/`version`）；成功后
  `ready` 并 flush 排队请求。
- **看门狗**：每次 `send` 设置 `timeout_ms + 3000` 的计时器；触发时所有 pending
  失败为 `TimeoutError`，杀进程；`on_exit` 看到 `ready` 态崩溃/被杀 → 计数
  `restarts`（上限 1）后 `vim.schedule` 重启。
- **`unavailable`**：不可恢复（Node 找不到、握手失败、重复崩溃）→ 后续请求立即
  以 `Unavailable` 失败，直到 `runtime.setup()` 被显式调用或 Neovim 重启。
  插件加载与 DQL 完全不受影响。
- **关闭**：`VimLeavePre` → `runtime.shutdown()`：发 `shutdown`，立即让 pending
  以 `Unavailable` 失败，500ms 后 `stop` 进程（不阻塞退出）。
- **取消**：协议没有单请求取消消息；取消语义 = 看门狗/超时杀进程并重启
  （Partial）。

## 7. 隔离与安全模型

- **每请求一个 `worker_threads` worker**：脚本在 `node:vm` 的新 realm 中运行，
  `vm.runInNewContext(code, context)`（支持顶层 `await`）。
- **能力白名单**（`engine/sandbox.js`）：`dv`、`console.*`（转发到运行时 stderr，
  前缀 `[nvim-dataview]`）、`setTimeout/clearTimeout/setInterval/clearInterval/
  queueMicrotask`、`TextEncoder/TextDecoder`。新 realm 没有 `require`、`process`、
  `fs`、`Buffer`、`fetch`、`module`、`exports`（测试断言为 `ReferenceError`/`undefined`）。
- **硬超时**：到 `timeout_ms` 后主进程对 worker 调 `terminate()`（死循环也能停）。
- **输出上限**：序列化后响应字节数超过 `limits.max_output_bytes` 时改写为最小
  `OutputLimit` 错误响应（不把超大负载发给 Lua）。
- **不读 vault**：Node 侧没有任何文件系统访问；所有页面数据来自 Lua 的
  `pages` 数组（单一行 NDJSON）。
- **⚠️ `node:vm` 不是安全沙箱**（开发文档 §8.2）：它只做"能力裁剪"，防止
  **无意**触碰宿主能力，**不防御恶意逃逸**。运行不可信脚本需要 OS 级隔离
  （容器/受限用户/独立进程边界）。这是明确的非目标。

## 8. 渲染管线

```
Result (protocol.md §4)                     renderer/init.lua
  table    ──► renderer/table.lua   ──► 盒线表格 + 表头高亮 + 行 jumpmap
  list     ──► renderer/list.lua    ──► "• item" 行 + jumpmap（link/task 单元）
  task     ──► renderer/task.lua    ──► "[ ] / [x] text" 行 + jumpmap
  header   ──► renderer/text.lua    ──► "## text" 行（按 level 加 #）
  paragraph/span ──► renderer/text.lua
  document ──► renderer/init.lua    ──► 依次渲染各 block，空行分隔
  error    ──► renderer/text.lua    ──► 错误文本（高亮 DataviewError）
```

- Cell → 文本：`renderer/text.lua`（`date` 取 `value`，`duration` 取 `display`，
  `link` 渲染为 Obsidian 双链格式 `[[display]]`（`display` 为空回退 `path`），
  `task` 取 `text`，`json` 取 `text`，数组以 `, ` 连接，
  `null` 显示为空）。
- 截断：`renderer/init.lua` 最多渲染 `MAX_LINES = 2000` 行，超出时末行替换为
  `… truncated (N more rows)`。
- 浮窗：`ui/window.lua` 打开 `relative="editor"`、`style="minimal"` 的浮窗；
  `width = min(max_width, floor(cols * window.width))`，`height = min(max_height,
  floor(80% lines), 内容行数)`，居中；`VimResized` 时 `relocate()`。
- 结果缓冲区的 `b:dataview_jumpmap` 是 `行号(字符串) → vault 相对路径` 的表，
  `<CR>` 通过它跳转到源文件。
