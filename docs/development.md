# 开发指南

## 1. 仓库结构

```
Neovim-Dataview/
├── 开发文档.md              产品规格（设计输入）
├── README.md                用户文档
├── LICENSE                  MIT + 第三方声明
├── package.json             根 package.json（{"type":"module"}，供 tests/node ESM 运行）
├── plugin/dataview.lua      Neovim 插件入口（守卫 + bootstrap）
├── lua/dataview/
│   ├── init.lua             setup()、6 个命令、引擎路由
│   ├── config.lua           配置默认值/校验/vault_root 解析
│   ├── autocmd.lua          保存/进入/缩放/退出自动命令
│   ├── core/                blocks, vault, frontmatter, index, cache, protocol
│   ├── dql/                 parser, evaluator, query
│   ├── node/                process, runtime, executor
│   ├── renderer/            init, table, list, task, text
│   ├── ui/                  window, keymaps, highlights
│   └── vendor/yaml.lua      vendored 纯 Lua YAML 解析器（MIT，勿改）
├── runtime/
│   ├── package.json         name=nvim-dataview-runtime, node>=22, luxon ^3.7.2
│   ├── package-lock.json
│   ├── selftest.js          hello → execute → shutdown 自测
│   └── src/
│       ├── index.js         进程入口（stdin/stdout NDJSON）
│       ├── protocol.js      请求校验 / 响应编码 / limits
│       ├── engine/          executor, worker, context, sandbox
│       ├── dataview/        api, data-array, pages, file, tasks, render
│       ├── adapters/        luxon.js（npm / fallback 双档）
│       └── utils/           serialize, errors
├── docs/
│   ├── protocol.md          双引擎契约（v1，修改需两侧同步）
│   ├── architecture.md      架构与数据流
│   ├── api-compatibility.md 兼容性三级矩阵（以代码为准）
│   └── development.md       本文件
└── tests/
    ├── harness.lua          自定义零依赖 Lua 测试框架
    ├── run.lua              Lua 单元测试入口
    ├── lua/                 8 个 spec（77 用例）
    ├── node/                node:test 测试（81 用例）+ runtime-client.js 辅助
    └── integration/         端到端测试（A–D + E 性能）：run.lua, vault_gen.lua, *.test.lua
```

## 2. 开发环境

| 工具 | 版本 | 用途 |
| --- | --- | --- |
| Neovim | ≥ 0.11（实测 0.12.6） | Lua 引擎、测试运行器 |
| Node.js | ≥ 22（实测 v26.13.0） | DataviewJS 运行时、`node --test` |
| npm | 随 Node | 安装 `runtime/` 依赖（`luxon`） |

首次准备：

```sh
npm install --prefix runtime
```

说明：

- `runtime/node_modules/` 不入库（见 `.gitignore`）。未安装依赖时 Node 侧会
  退化到内置 luxon fallback 子集（`hello` 上报 `luxon: "fallback"`），仍可运行，
  但日期/时长能力受限（见 `docs/api-compatibility.md` §4）。
- 仓库**不使用** stylua / luacheck（环境未提供）；代码风格靠约定（2 空格缩进、
  单引号、`---@param` 注解）。
- `tests/node/*.test.js` 是 ESM，依赖仓库根的 `package.json`（`"type":"module"`）；
  Node 测试会 spawn 子进程，请在**仓库根目录**运行。

## 3. 验证命令与预期输出

```sh
# 1) Lua 单元测试（77 用例）
nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/run.lua"
# 预期: lua tests: 77 passed, 0 failed, 77 total   （退出码 0）

# 2) Node 运行时单元测试（81 用例）
node --test tests/node
# 预期: ℹ tests 81 / ℹ pass 81 / ℹ fail 0          （退出码 0）

# 3) 运行时自测
node runtime/selftest.js
# 预期: [selftest] execute OK (table 2x3) … selftest OK（退出码 0）

# 4) 端到端集成测试（真实 Neovim + 真实 Node 子进程 + 浮窗）
nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/integration/run.lua"
# 预期: lua tests: 20 passed, 0 failed, 20 total     （退出码 0）

# 5) 集成测试 + 性能（测试 E：1000 个含中文路径的 .md 文件）
#    PowerShell:
$env:NVIM_DV_PERF="1"; nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/integration/run.lua"
#    bash:
NVIM_DV_PERF=1 nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/integration/run.lua"
# 预期: lua tests: 26 passed, 0 failed, 26 total     （退出码 0）
```

集成测试的环境变量开关：

| 变量 | 作用 |
| --- | --- |
| `NVIM_DV_PERF=1` | 追加运行 `tests/integration/perf.test.lua`（测试 E） |
| `NVIM_DV_ONLY=dql\|js\|perf` | 只跑指定子集（调试用） |
| `NVIM_DV_FILES=N` | 性能测试生成的文件数（默认 1000） |

性能参考值（本机 Windows / Node v26.13.0 / Neovim 0.12.6，1000 文件；多次完整
运行的实测区间，随机器负载波动，预算断言为 30s 冷构建 / 15s 内其余）：

| 场景 | 耗时 |
| --- | --- |
| 冷构建（`reset()` + `build_once()`，全量解析） | 408–1176 ms |
| 热重建（`clear()` + `build_once()`，缓存复用 1000/1000） | 106–332 ms |
| `:DataviewReindex`（清缓存异步分批重建） | 374–1070 ms |
| DQL 查询（全量索引，20 行） | 3–8 ms |
| DataviewJS 全量索引请求（含子进程往返） | 195–364 ms |

> 计时必须用 `vim.uv.hrtime()`：本机 Windows 构建上 `vim.uv.now()` 在同步循环内
> 不前进（实测 96 ms 忙循环测得 0），`perf.test.lua` 因此全部用 `hrtime`。

## 4. 测试体系

### 4.1 Lua 单元测试（`tests/lua/`，8 个 spec，77 用例）

`blocks_spec`、`frontmatter_spec`、`index_spec`、`parser_spec`、`protocol_spec`、
`query_spec`、`renderer_spec`、`runtime_spec`。入口 `tests/run.lua` 按
`tests/lua/*_spec.lua` glob 依次 `dofile` 各 spec 后调用 `H.run()`。
`runtime_spec` 覆盖 Node 运行时客户端的失败路径（坏 `node_path`、entry 缺失、
unavailable 即时失败、`setup()` 重置、握手超时杀进程——最后一项按
`vim.fn.executable("node")` 门控，其余不依赖 Node）。

### 4.2 Node 单元测试（`tests/node/`，81 用例）

`api.test.js`、`data-array.test.js`、`executor.test.js`、`luxon-fallback.test.js`、
`protocol.test.js`、`serialize.test.js`（`runtime-client.js` 与 `fixtures.js` 为辅助）。
基于内置 `node:test`，零测试框架依赖。

### 4.3 集成测试（`tests/integration/`）

按 `开发文档.md` §12.3 实现，全部在 headless Neovim 中驱动真实插件路径：

| 文件 | 内容 |
| --- | --- |
| `vault_gen.lua` | 用 `vim.uv.fs_*` 写 UTF-8 fixture vault（中文路径安全）：小 vault（4 个 .md + `.obsidian/` + 非 md 文件）、大 vault（1000 文件，中英文目录/文件名混排） |
| `dql.test.lua` | 测试 A：中文路径索引（tags/links/tasks/日期）、`:Dataview` 浮窗表格 + jumpmap、`<CR>` 跳转、不支持 DQL 显式报错 |
| `dataviewjs.test.lua` | 测试 B（`dv.table`）、C（header+list → document）、D（throw 错误 + 运行时复用）、运行时状态（node/luxon=npm）、`dv.view` → UnsupportedError、空 vault（`pages=[]`）、`:DataviewRefresh`/`:DataviewToggle`、`:DataviewInfo`、硬超时（`while(true)` → TimeoutError → 恢复） |
| `perf.test.lua` | 测试 E：冷构建 / 热复用 / 清缓存 reindex / DQL 查询 / DataviewJS 全量请求的计时与预算断言 |
| `run.lua` | 运行器：加载子集、汇总、清理 `dv-it-*` 临时目录、`runtime.shutdown()`、按失败数 `os.exit(0/1)` |

### 4.4 测试框架偏差：自定义 harness（非 plenary）

`tests/harness.lua` 是自写的极简框架（`describe`/`it`/`ok`/`eq`/`run`），**没有**
使用 plenary.nvim。原因：

1. 要求 `nvim --headless -u NONE` 可直接运行——零外部依赖，`set rtp+=.` 即可；
2. 环境里虽然有 plenary，但 `-u NONE` 下不会加载它，引入它会让测试依赖用户配置；
3. harness 通过 `_G.__dv_test_harness` 做 `dofile` 单例，避免多个 spec 各自
   `dofile` 导致测试注册表分裂；输出用 `io.stdout:write`（headless 下与
   `nvim_echo` 的缓冲顺序不同，测试摘要固定走 stdout）。

约定：`tests/harness.lua` 与 `tests/run.lua` 是共享基础设施，spec 文件只注册用例、
不修改 harness。

## 5. 协议修改流程

`docs/protocol.md` 是 Lua 侧与 Node 侧的唯一契约（Page / Result / Cell /
NDJSON 消息）。修改必须按以下顺序，且两侧同步：

1. 先改 `docs/protocol.md`（含版本说明与修订记录）；
2. 改 Lua 侧构造/解析（`lua/dataview/core/protocol.lua`、`node/executor.lua`、
   `renderer/*`）并补 `tests/lua/protocol_spec.lua`；
3. 改 Node 侧校验/编码（`runtime/src/protocol.js`、`utils/serialize.js`、
   `dataview/render.js`）并补 `tests/node/protocol.test.js` / `serialize.test.js`；
4. 跑四条验证命令（§3），涉及双引擎链路的改动还要跑集成测试。

已记录的修订：**2026-12-22** —— `context.current_file` 允许 `null`（无当前文件
场景，Lua 用 `vim.NIL` 发送）。起因是集成测试暴露 Node 侧原先要求必须是
string；现 Node 接受 string 或 null，其它类型仍报 `ProtocolError`。

## 6. 代码与文档/规格的已知不一致（以代码为准）

| 项 | 实际行为 | 位置 |
| --- | --- | --- |
| `window.position` | 配置被校验/接受，但只实现居中布局（值不改变位置） | `config.lua:50`, `ui/window.lua:110-125` |
| `window.height` | 校验为比例，但高度按内容自适应，上限 `min(max_height, 80% lines)` | `ui/window.lua:119-120` |
| `cache.persistent` | 校验为布尔，但未实现磁盘持久化（仅进程内缓存） | `config.lua:62`, `core/cache.lua:1-13` |
| `dv.taskList(hide)` | 参数是 `hide` 布尔，只收集当前页任务（非 Obsidian 的 `(tasks, groupByFile)` 签名） | `runtime/src/dataview/api.js:272-284` |
| `dv.date(input, fmt)` | 给定 `fmt` 时返回格式化字符串而非 DateTime | `api.js:322` |
| `dv.el` | 仅文本化（块级→paragraph，其余→span），`opts` 忽略 | `api.js:255-266` |
| `file.link` | 现在 JS 页面视图也有（Link 对象，`toString()` → `[[name]]`）；`this.app` 仅提供 `workspace.getActiveFile()` shim | `runtime/src/dataview/pages.js`, `engine/context.js` |
| `file.links` | 字符串数组（DQL 与 JS 一致），不是 Link 对象 | `core/index.lua:137-173` |
| `index.rebuild()` | 先 `cache.clear()` 再全量解析（`:DataviewReindex` 语义）；缓存复用路径是 `clear()` + `build_once()` | `core/index.lua:313-316` |
| `vim.uv.now()` | 本机 Windows 构建同步循环内不前进；测试计时统一用 `vim.uv.hrtime()` | `tests/integration/perf.test.lua` |
| `:DataviewInfo` 的 `pending requests` | = 在途请求 + 启动队列；测试里偶尔看到 1 是上一条刷新请求尚未返回（非泄漏） | `init.lua:165-167`, `node/runtime.lua:342-347` |
| `scan.frontmatter_only` | 可选索引模式（默认关）：只读文件头解析 frontmatter，正文标签/双链/任务不索引（`this`/`current` 仍全文解析）；`:DataviewInfo` 会显示 `index mode` | `config.lua`, `core/index.lua`, `init.lua:info` |

## 7. 已知限制与技术债

### DQL（Lua）

- 不支持 `FLATTEN`、`TASK` 查询、`FROM #tag`、多源 FROM
  （`AND`/`OR`/`-folder`）、`contains()`/聚合函数之外的函数、算术/拼接运算、
  行内字段 `key:: value`（这些都会显式报错，行内字段除外——它只是不产生字段）。
  `GROUP BY` 已支持（`rows.*` 隐式映射、聚合函数 `length`/`sum`/`min`/`max`/
  `average`、`SORT`/`LIMIT` 作用于组），但 `LIST` + `GROUP BY` 显式报错。
- 正文标签/链接/任务扫描**不跳过行内代码**（`` `#not-a-tag` `` 会被当作标签）；
  也不解析 fenced code block 之外的语言语义。
- 标签仅做 `#tag` 词法扫描（支持中文、`/`、`-`、`_`），不处理 `#tag/sub` 的
  层级继承匹配。
- frontmatter 仅支持简单 flow 集合（预归一化）；嵌套 flow 集合（如
  `a: {b: [1, 2]}` 或 `a: [{x: 1}]`）解析失败 → 该文件字段为空 + warning。
- 新建/删除文件：Neovim 内保存新文件经 `BufWritePost → index.update()` 立即
  入索引；**外部工具**新增/删除的文件没有目录监听，需要 `:DataviewReindex`。
- 空表结果（`ncols == 0`，如 `TABLE WITHOUT HEADINGS` 且 0 行）渲染为 0 行
  （`renderer/table.lua:110-112` → `text.empty()`）。
- 缓存持久化（`cache.persistent`）未实现；缓存命中条件为 `mtime`（秒）+ `size`。
- 结果渲染最多 2000 行（超出截断并提示）。

### DataviewJS（Node）

- 未实现的 `dv.*`：`query`、`execute`、`executeJs`、`tryEvaluate`、`evaluate`、
  `view`、`io`、`ds`、`render`、`mdBlocks`、`formatting`、`icon`、`metadata`、
  `toMarkdown`、`markdownGenerator`、`fileLink` 等（全部 `UnsupportedError`）。
- 页面视图缺 `file.link`、`file.etags`、`file.inlinks`、`file.outlinks` 等字段。
- 每请求一个 `worker_threads` worker（无 worker 池化/复用）；`node:vm` 只做
  能力裁剪，**不是安全沙箱**，不可信脚本需 OS 级隔离（非目标）。
- 取消语义 = 看门狗超时杀进程/worker 并重启（`restarts` 上限 1 次），无单请求
  取消消息（Partial）。
- luxon fallback 子集：无 IANA 时区名、固定长度月/年、`toHuman` 仅英文、
  `toFormat` token 受限（有 npm `luxon` 时不受此限）。
- 运行时 Lua 客户端（`node/runtime.lua`）：单元测试（`tests/lua/runtime_spec.lua`）
  覆盖失败路径——坏 `node_path`、entry 缺失、unavailable 即时失败与原因保留、
  `setup()` 重置、握手超时杀进程、`executor.error_result` 文案去重；崩溃后自动
  重启路径由集成测试的硬超时用例（`while(true)` → TimeoutError → 复用）覆盖；
  正常路径由集成测试与 `runtime/selftest.js` 覆盖。

### Phase 6/7 未做项（`开发文档.md` 后续阶段）

- DQL 高级子句（FLATTEN / TASK）、`dv.io` / `dv.view`；
- 常驻 worker 池化、增量目录扫描自动化（文件监听）、缓存持久化；
- OS 级隔离（容器/受限进程）。
