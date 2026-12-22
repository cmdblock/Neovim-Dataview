# nvim-dataview

在 Neovim 中运行 Obsidian Dataview 风格的查询块（` ```dataview ` 与
` ```dataviewjs `），结果渲染在浮动窗口里。

> **定位声明**：这是一个**独立的兼容层，不是 Obsidian Dataview 的官方移植**。
> 它只实现 `开发文档.md` 定义的子集；子集之外的一切语法/API 都会**显式报错**，
> 不会静默近似或静默返回 `undefined`。逐项兼容性见
> [`docs/api-compatibility.md`](docs/api-compatibility.md)。

## English summary

`nvim-dataview` is an independent (unofficial) compatibility layer that runs
Dataview-style ` ```dataview ` (DQL, pure Lua) and ` ```dataviewjs ` (Node.js
runtime) code blocks inside Neovim and renders the result in a floating
window. DQL works without Node.js; DataviewJS requires Node.js ≥ 22 with the
`runtime/` dependencies installed. It never modifies your notes or vault.
See [`docs/api-compatibility.md`](docs/api-compatibility.md) for the exact
Compatible / Partial / Unsupported matrix.

## 特性

- **双引擎、单一索引**：Lua 侧负责扫描 vault、解析 frontmatter、构建统一的
  Page 索引；DQL 用纯 Lua 同步求值（不需要 Node.js）；DataviewJS 把同一份
  Page 数据通过 NDJSON 协议交给常驻 Node 运行时执行。
- **显式失败**：不支持的 DQL 子句 / `dv.*` API 产生 `error` Result 或
  `UnsupportedError`，在结果窗口里显示，不会假装成功。
- **不修改用户文件**：插件对 vault 只读；结果窗口是 `nofile` 暂存缓冲区。
- **容错**：Node.js 缺失、运行时崩溃、脚本死循环都不会拖垮 Neovim 或 DQL
  引擎（硬超时后杀掉 worker 并重启运行时）。
- **中文路径/CJK 宽度**：文件路径、frontmatter、表格对齐均按 UTF-8 处理，
  表格列宽用 `strdisplaywidth` 计算。

## 环境要求

| 组件            | 要求                  | 说明                                          |
| --------------- | --------------------- | --------------------------------------------- |
| Neovim          | ≥ 0.11（实测 0.12.6） | 需要 `vim.uv`、`vim.json`                     |
| Node.js         | ≥ 22（实测 v26.13.0） | **仅 DataviewJS 需要**；未安装时 DQL 照常工作 |
| `runtime/` 依赖 | `luxon ^3.7.2`        | 通过 `npm install --prefix runtime` 安装      |

## 安装

### lazy.nvim（从 GitHub，推荐）

```lua
{
  "cmdblock/Neovim-Dataview",
  build = "npm install --prefix runtime", -- 安装 DataviewJS 运行时依赖（只用 DQL 可省略此配置）
  config = function()
    require("dataview").setup({})
  end,
}
```

- `build` 钩子会在安装/更新时自动执行 `npm install`（安装 `runtime/` 里的
  `luxon` 依赖）；没有 Node.js / 不需要 DataviewJS 时可以去掉这一行，DQL
  照常工作。
- 未调用 `setup()` 时命令也能用（懒加载默认配置，首次 `:Dataview` 时同步构建索引）。

### 手动（git clone + runtimepath）

```sh
git clone https://github.com/cmdblock/Neovim-Dataview.git ~/path/to/Neovim-Dataview
npm install --prefix ~/path/to/Neovim-Dataview/runtime   # 只有 DataviewJS 需要
```

```lua
-- init.lua
vim.opt.runtimepath:append("~/path/to/Neovim-Dataview")
require("dataview").setup({})
```

### 本地开发（直接指到源码目录）

```lua
{
  dir = "E:/aisource/Neovim-Plugin-Develop/Neovim-Dataview", -- 你的源码路径
  name = "nvim-dataview",
  config = function()
    require("dataview").setup({})
  end,
}
```

## 配置

`require("dataview").setup(opts)` 接受下表（深合并到默认值；非法值会报错并
通知，其余配置仍生效）。以下即 `lua/dataview/config.lua` 中的**实际默认值**：

```lua
require("dataview").setup({
  -- 省略 = 自动探测：从当前文件向上找最近的 .obsidian 目录，找不到则用 cwd
  vault_root = nil,

  engines = {
    dql = { enabled = true },
    dataviewjs = {
      enabled = true,
      node_path = "node",          -- Node 可执行文件
      timeout = 5000,              -- 单次脚本执行硬超时（毫秒）
      max_output_size = 1024 * 1024, -- 响应字节上限（超出 → OutputLimit 错误）
    },
  },

  window = {
    border = "rounded",
    position = "center", -- 当前仅实现居中（其它值被接受但不改变布局）
    width = 0.9,         -- 占编辑器列数的比例，再受 max_width 约束
    height = 0.8,        -- 未直接使用：高度按内容自适应，上限 = min(max_height, 80% 行数)
    max_width = 120,
    max_height = 35,
  },

  scan = {
    exclude = { ".obsidian", ".git", ".trash" },
    extensions = { ".md" },
    frontmatter_only = false, -- true = 只读文件头解析 YAML（网盘/慢盘提速，正文标签/双链/任务不索引）
  },

  cache = {
    enabled = true,     -- 内存解析缓存（mtime + size 校验）
    persistent = false, -- 预留键，当前未实现磁盘持久化
  },

  auto_refresh = false, -- true 时：保存/进入源文件后 500ms 防抖重跑上次查询

  keymaps = { -- 结果窗口的 buffer-local 键位
    close = "q",
    refresh = "r",
    open_file = "<CR>",
  },
})
```

## 命令

| 命令               | 作用                                                                            |
| ------------------ | ------------------------------------------------------------------------------- |
| `:Dataview`        | 运行光标所在的 `dataview` / `dataviewjs` 代码块                                 |
| `:DataviewRefresh` | 重新运行最近一次查询（保留窗口焦点）                                            |
| `:DataviewClose`   | 关闭结果窗口                                                                    |
| `:DataviewToggle`  | 关闭窗口；已关闭时用上次结果重新打开                                            |
| `:DataviewInfo`    | 显示 vault 根、页数、缓存统计、引擎开关、索引模式、运行时状态/版本/待处理请求/最近 stderr |
| `:DataviewReindex` | 清空解析缓存并异步重建索引（每批 50 个文件）                                    |

## 结果窗口快捷键

| 键                              | 动作                                                                   |
| ------------------------------- | ---------------------------------------------------------------------- |
| `q`（`keymaps.close`）/ `<Esc>` | 关闭窗口                                                               |
| `r`（`keymaps.refresh`）        | 重新运行最近一次查询                                                   |
| `<CR>`（`keymaps.open_file`）   | 跳到当前行对应的源文件（优先复用已显示该文件的窗口；缺失文件给出警告） |
| `gg` / `G`                      | 跳到首行 / 末行                                                        |

结果窗口本身是 **markdown 缓冲区**（`filetype=markdown`，附 `b:dataview_result`
标记）：你为 markdown 定义的快捷键（例如在 `[[双链]]` 上按 `gd` 打开文件）和
语法高亮在窗口内同样生效；上表插件自带键位仍优先绑定。

## 使用

把代码块写进任意 Markdown 笔记，光标放到块内，执行 `:Dataview`。

### DQL 示例

````markdown
```dataview
TABLE file.name, status, priority
FROM "10-Work"
WHERE status = "todo" AND priority >= 3
SORT priority DESC
LIMIT 10
```
````

GROUP BY + 聚合函数（`rows.*` 组内隐式映射、`AS` 中文别名、`WITHOUT ID`、
小写关键字、`!` 取反）：

````markdown
```dataview
table without id
topic as 主题,
length(rows) as 数量,
sum(rows.priority) as 总优先级,
min(rows.priority) as 最小,
max(rows.priority) as 最大,
average(rows.priority) as 平均,
rows.file.link as 文件
from "10-Work"
WHERE !contains(file.name, "00")
group by topic
sort topic
```
````

### DataviewJS 示例

````markdown
```dataviewjs
dv.table(
  ["文件", "状态", "优先级"],
  dv.pages('"10-Work"')
    .where((p) => p.status === "todo")
    .sort((p) => p.priority, "desc")
    .map((p) => [p.file.name, p.status, p.priority])
)
```
````

### 与 Obsidian 共用 Vault

- 插件**只读** vault：扫描 `.md` 文件、解析 frontmatter 与正文里的标签/链接/
  任务，不写任何用户文件（`scan.exclude` 默认排除 `.obsidian`、`.git`、`.trash`）。
- **多个 Obsidian 库不需要任何配置**：`vault_root` 留空（默认）时，插件按
  **当前笔记所在的库**自动切换——从文件路径向上找最近的 `.obsidian`；在同一
  个 Neovim 会话里换库打开笔记，下次 `:Dataview` 会自动为新库重建索引。
- `vault_root` 的作用是把插件**固定**在某个库（此时其它库的文件不参与查询）；
  只有你的笔记目录没有 `.obsidian` 时才必须设置它。
- **慢存储提速（网盘同步目录等）**：`scan.frontmatter_only = true` 时只读每个
  文件头部 4 KB 解析 YAML frontmatter（超大 frontmatter 自动升级读 64 KB），
  不再扫描正文 `#标签`/`[[双链]]`/`- [ ]` 任务——`file.tags` 仅剩 frontmatter、
  `file.links`/`file.tasks` 为空，当前缓冲区（`this`/`current`）仍全文解析。
  慢盘实测建索引可从 30 秒级降到约 2 秒。
- 新建/删除文件：在 Neovim 内保存的新 `.md` 文件经 `BufWritePost → update()`
  立即进入索引；**外部工具**创建或删除的文件不会被自动感知，请执行
  `:DataviewReindex` 重建索引。未保存的缓冲区不参与索引（但当前缓冲区自身
  的内容会作为 `this` / `current` 实时生效）。

## 兼容性一览

详细分级（Compatible / Partial / Unsupported）与逐项代码依据见
[`docs/api-compatibility.md`](docs/api-compatibility.md)。

- **DQL 支持**：`TABLE [WITHOUT HEADINGS|WITHOUT ID]`（列名可省略，裸 `TABLE`
  默认单列文件链接）、`expr AS 别名`（中文别名可用）、`LIST`、`FROM "folder"` /
  `FROM this.file.folder` / `FROM ""`、`WHERE`（`=` `!=` `>` `<` `>=` `<=`
  `AND` `OR` `NOT` 括号、`contains()`，含 Dataview 别名 `==`/`&&`/`||`/`!`，
  关键字大小写不敏感）、`GROUP BY`（组内 `rows.*` 隐式映射 + 聚合函数
  `length(rows)`/`sum(rows.field)`/`min`/`max`/`average`）、
  多键 `SORT ... ASC|DESC`、`LIMIT n`。
  `file.link` 以 Obsidian 双链格式 `[[文件名]]` 显示（`<CR>` 仍可跳转到源文件）。
  `FLATTEN` / `TASK` / `FROM #tag` / 其它函数 → 解析错误
  `unsupported in nvim-dataview v1: <token>`。
- **DataviewJS 支持**：`dv.pages/page/current/array/isArray/table/list/header/
paragraph/span/taskList/date/duration/fileLink`，`dv.el` 为 Partial；DataArray 的
  `where/filter/map/flatMap/sort/groupBy/distinct/limit/slice/first/last/
array/join` 等。其余 `dv.*`（`view`、`query`、`execute`、`io`、`ds` …）
  一律抛 `UnsupportedError`。
- **Page 数据**：frontmatter 字段平铺在页面顶层；`file.{name,path,folder,ext,
size,ctime,mtime,cday,mday,tags,links,tasks,link}`（`file.link` 为 Link 对象，
`toString()` 输出 `[[name]]`）；日期标记转 luxon `DateTime`、时长标记转 luxon
`Duration`。DataArray 支持隐式字段映射（`dv.pages().file.link` → 链接数组）。
脚本内 `this.app.workspace.getActiveFile()` 返回当前查询源文件（Partial shim）。
- **luxon**：优先用 npm 安装的 `luxon`（`:DataviewInfo` 显示 `luxon: npm`）；
  缺失时退化为内置子集（无 IANA 时区、固定长度月/年、`toHuman` 仅英文等）。
- **脚本环境**：每请求一个 `worker_threads` worker + `node:vm` 上下文；无
  `require`/`process`/`fs`/`Buffer`/`fetch`；`console.*` 转到运行时 stderr；
  支持 `setTimeout`/`setInterval`/`queueMicrotask`/`TextEncoder`/`TextDecoder`
  与顶层 `await`。**`node:vm` 不是安全沙箱**（见 `docs/architecture.md`）。

## 测试

在仓库根目录执行：

```sh
# Lua 单元测试（79 个）
nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/run.lua"

# Node 运行时单元测试（81 个）——需先安装依赖
npm install --prefix runtime
node --test tests/node

# 运行时自测（握手 / 执行 / 关闭）
node runtime/selftest.js

# 端到端集成测试（测试 A–D + 用户场景回归，真实子进程 + 浮窗，21 个）
nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/integration/run.lua"

# 集成测试 + 性能（测试 E：1000 个含中文路径的 .md 文件，共 27 个）
# PowerShell:  $env:NVIM_DV_PERF="1"; nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/integration/run.lua"
# bash:        NVIM_DV_PERF=1 nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/integration/run.lua"
```

预期输出：`lua tests: 79 passed, 0 failed`、`ℹ pass 81` / `ℹ fail 0`、
`selftest OK`、`lua tests: 21 passed`（含性能为 27 passed）。

## 架构

```
             ┌──────────────────────── Neovim (Lua) ────────────────────────┐
  :Dataview  │ blocks.lua → 找到光标下的 fenced code block                    │
             │      │                                                        │
             │      ├─ lang=dataview ──► dql/{parser,evaluator,query}.lua   │
             │      │                        ▲   （纯 Lua，无 Node 依赖）     │
             │      │                        │                              │
             │      └─ lang=dataviewjs ─► node/executor.lua ─► node/runtime.lua
             │                               │  (jobstart argv, NDJSON)     │
             │  core/{vault,frontmatter,     │                              │
             │        index,cache}.lua ──────┘ pages[]                      │
             │      │                                                       │
             │      ▼                                                       │
             │  Result (protocol.md §4) ─► renderer/* ─► ui/window.lua 浮窗  │
             └──────────────────────────────────────────────────────────────┘
                                              │ stdin/stdout (NDJSON, 一行一消息)
                                              ▼
             ┌──────────────── Node 运行时 (runtime/src) ────────────────────┐
             │ index.js → protocol.js → engine/executor.js                   │
             │   → worker_threads worker → engine/worker.js                 │
             │       → node:vm 上下文 { dv, console, timers, TextEncoder… } │
             │       → dataview/{api,data-array,pages,file,tasks,render}.js │
             │       → adapters/luxon.js（npm luxon 或内置 fallback 子集）   │
             └──────────────────────────────────────────────────────────────┘
```

模块职责、数据流、索引/缓存生命周期与隔离模型见
[`docs/architecture.md`](docs/architecture.md)；双引擎契约见
[`docs/protocol.md`](docs/protocol.md)；开发与测试见
[`docs/development.md`](docs/development.md)。

## 故障排查

- **`Node.js runtime unavailable: <原因>. Dataview (DQL) still works.`**
  —— 结果窗口里的这条错误表示 DataviewJS 无法运行：Node 未安装/不在 PATH、
  `runtime/src/index.js` 不在 `runtimepath`、或 `runtime/` 依赖未安装
  （先执行 `npm install --prefix runtime`）。用 `:DataviewInfo` 查看
  `runtime:` 状态与 `last stderr`。DQL 块不受影响。
- **`nvim-dataview: DataviewJS engine is disabled (engines.dataviewjs.enabled = false)`**
  —— 配置里关闭了 DataviewJS 引擎。
- **`nvim-dataview: DQL engine is disabled (engines.dql.enabled = false)`** —— 同理。
- **`nvim-dataview: no dataview/dataviewjs code block under cursor...`** —— 光标
  不在块内（报错信息会列出本缓冲区所有块的起止行号）。光标在块**紧邻的上一行/
  下一行**也可命中；若光标在**结果窗口**里执行 `:Dataview`，会自动重跑最近一次
  查询而不是报此错。
- **`TimeoutError` / `OutputLimit`** —— 脚本超过 `engines.dataviewjs.timeout`
  被强杀（运行时自动重启），或输出超过 `max_output_size`；按需调大配置。
- **`unsupported in nvim-dataview v1: <token>`** —— DQL 用了子集外语法，按
  报错里的 token 改写查询，或改用 DataviewJS。

## License

MIT —— 见 [`LICENSE`](LICENSE)。第三方声明（vendored `yaml.lua` 的 MIT 版权、
npm 依赖 `luxon`）同文件内列出。
