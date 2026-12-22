# API 兼容性矩阵

本文件逐项说明 nvim-dataview v1 对 Obsidian Dataview 的兼容程度。
**判定一律以当前代码为准**（证据列给出文件与行号）；`开发文档.md` 是设计输入，
两者不一致处以代码为准并在 `docs/development.md` 记录。

分级定义：

- **Compatible** —— 在本文档写明的语义范围内与 Dataview 行为一致。
- **Partial** —— 可用，但有明确的行为差异或限制（见备注）。
- **Unsupported** —— 不支持，且**显式报错**（DQL → 结果窗口 `error` Result；
  DataviewJS → `UnsupportedError`），不会静默近似。

> nvim-dataview 是独立兼容层，不是 Obsidian Dataview 的官方移植。

## 1. DQL 语法

证据：`lua/dataview/dql/parser.lua`（P）、`dql/evaluator.lua`（E）、
`dql/query.lua`（Q）。子集外语法统一报错
`unsupported in nvim-dataview v1: <token>`（P:159-161、P:431），由
`query.run` 转成 `{type="error", text=...}`（Q:217-220）。

| 语法项 | 等级 | 备注 | 证据 |
| --- | --- | --- | --- |
| `TABLE [expr [, expr ...]]` | Compatible | 表头 = 表达式的源码文本（`e.src`）；单元格为协议 Cell（标量 / 数组 / `date`/`link`/`duration`/`task`/`json` 标记）。**列名可省略**（裸 `TABLE`）：默认单列 `file.link`（与 Dataview 官方示例 `TABLE FROM ... WHERE ...` 一致）。**Partial 差异**：本引擎从不添加隐式 File 列（Obsidian 的 `TABLE x` 会前置 File 列） | P:337-355, Q:169-196 |
| `TABLE WITHOUT HEADINGS` | Compatible | `headers = {}`，表格只渲染数据行与分隔线 | P:340-344, Q:171-175 |
| `TABLE WITHOUT ID` | Compatible | Dataview 语义是"去掉隐式 File 列"；本引擎本就不加隐式列，故标志被接受且输出 = 显式列（大小写不敏感：`without id` 亦可） | P:356-369 |
| `expr AS 别名` | Compatible | 列别名（中文等 CJK 标识符可用，如 `topic as 主题`）；表头显示别名；字符串别名 `AS "x"` 亦支持 | P:380-404, Q:190-196 |
| `GROUP BY expr [, expr ...]` | Compatible | 按求值键分组（null 键聚为一组）；组序默认按键（null 最后）；`SORT` 对组排序；`LIMIT` 截断组数。**组内访问 `rows.*`**：`rows.file.link` → 组内每行的 Link 单元数组、`rows.description` → 字段值数组（隐式映射，Dataview 语义）；普通字段列取组代表行（首行）的值。**聚合函数（`length()`/`sum()` 等）不支持**（报 unsupported）；`LIST` + `GROUP BY` 不支持（显式错误） | P:451-460, Q:165-235, E:resolve_rows |
| `LIST` | Compatible | 无表达式时默认 `file.link` | P:356-370, Q:194-204 |
| `LIST expr` | Compatible | 单个表达式 | P:358-369 |
| `FROM "folder"` | Compatible | 路径等于 `folder` 或以 `folder/` 为段边界前缀；前导 `./`、`/` 与尾部 `/` 会被归一；`FROM ""` = 全部页面 | Q:54-88 |
| `FROM this.file.folder` | Compatible | FROM 后接点分路径时对 `this` 求值，结果必须是字符串，否则报 `FROM expects a folder string or a path like this.file.folder` | P:386-392, Q:65-75, Q:226 |
| `FROM #tag` | Unsupported | `#` 记号在 FROM 位置直接报 `unsupported in nvim-dataview v1: #tag` | P:383-395 |
| `FROM "a" AND "b"` / `OR` / `-"folder"` / `[[link]]` 等组合源 | Unsupported | 只接受单个字符串或单个点分路径，其余报错 | P:377-395, P:430-431 |
| `WHERE <expr>` | Compatible | 仅一个 WHERE 子句（重复 → 报错） | P:396-401 |
| 比较运算 `=` `!=` `>` `<` `>=` `<=` | Compatible | `==` 是 `=` 的 Dataview 别名；数值按值、字符串按字典序、日期标记按 `value`（ISO 串）比较、布尔仅支持 `=`/`!=`、表按深比较；**类型不匹配一律 false（无隐式转换）**；`null = null` 为 true，其余涉及 `null` 的比较均为 false（含 `null != x`） | E:46-94, P:250-268 |
| 逻辑 `AND` `OR` `NOT` 与括号 | Compatible | Dataview 别名：`&&` = `AND`、`||` = `OR`、`!` = `NOT`（如 `!contains(...)`）；优先级 `NOT` > `AND` > `OR`；真值规则：`nil`/`false`/`null` 为假，其余为真 | P:214-279, E:99-104, E:200-211 |
| 关键字大小写 | Compatible | 与 Dataview 一致不敏感：`table`/`TABLE`/`From`/`and` 均可（规范化为大写匹配） | P:117-135 |
| `contains(haystack, needle)` | Compatible | 字符串子串（字面匹配）或数组包含（逐项按 `=` 比较）；其它组合为 false；必须恰好 2 个参数 | P:293-307, E:111-127 |
| 聚合/数组函数 `length(rows)`、`sum(rows.field)`、`min`/`max(rows.field)`、`average(rows.field)` | Compatible | GROUP BY 常用聚合（大小写不敏感）：`length` = 列表长度/字符串字符数/map 键数（nil→0）；`sum`/`average` 对数值列表求和/均值（null 跳过，含非数值 → null）；`min`/`max` 按 SORT 排序规则取极值（null 跳过，空列表 → null）；均可作用于任意数组（如 `length(file.links)`） | P:FUNCTIONS, E:length/sum/average/extreme |
| 其它函数（`date()`、`link()`、`startswith()`、`choice()` 等） | Unsupported | 非内置函数的调用报 `unsupported in nvim-dataview v1: <name>`；参数个数不符报 `<name> (expects N argument(s))` | P:296-298 |
| 字面量：字符串（单/双引号，`\n` `\t` `\\` 转义）、数字（整数/小数/负数）、`true`/`false`/`null`（大小写不敏感） | Compatible | 未闭合字符串 → `unterminated string` 错误 | P:27-34, P:68-100, P:101-116, P:266-291 |
| 点分路径 `a.b.c`（`file.*`、`this.*`、frontmatter 字段） | Compatible | `file.link` → Link 单元 `{type="link", path, display}`，**渲染为 `[[display]]` 双链格式**（display 为空回退 path）；`file.mtime`/`file.ctime` → Date 单元（本地时间 ISO）；`this.*` 指向查询源文件（当前缓冲区实时内容）；缺失字段 → null | P:310-314, E:141-182 |
| `file.*` 字段 | Compatible | `name` `path` `folder` `ext` `size` `ctime` `mtime` `tags` `links` `tasks`（另有 `link` 单元）；`links` 为字符串数组（Dataview 为 Link 对象 → 见备注） | `core/index.lua:230-241`, E:144-161 |
| `SORT key [ASC|DESC] [, key2 ...]` | Compatible | 稳定排序；每键独立方向；多键按声明顺序。**null 规则**：ASC 时 null 排最后，DESC 时按完全逆序排最前；跨类型次序 `number < string < date < bool < table < other`（同类型内：数字按值、字符串/日期按值字典序、布尔 false<true、表视为相等） | P:402-418, Q:95-163 |
| `LIMIT n` | Compatible | `n` 必须是非负整数字面量；仅一个 LIMIT 子句 | P:419-429, Q:247-253 |
| 算术/拼接运算（`+` `-` `*` `/` `%`）与其它符号 | Unsupported | 词法器直接报 `unsupported in nvim-dataview v1: <字符>`（如 `+`） | P:149-151 |
| `FLATTEN` | Unsupported | 报 `unsupported in nvim-dataview v1: FLATTEN` | P:430-431 |
| `TASK` 查询 | Unsupported | 首关键字只接受 `TABLE`/`LIST`，`TASK` 报 `unsupported in nvim-dataview v1: TASK` | P:337-373 |
| 行内字段 `key:: value` | Unsupported | 不解析正文行内字段（不报错，但该字段不存在 → 查询结果为 null）；请改用 frontmatter | `core/frontmatter.lua:158`（仅 frontmatter） |
| frontmatter YAML | Partial | 纯 Lua YAML 解析；简单 flow 列表 `[a, b]` 经预归一化支持；**嵌套 flow 集合**不支持 → 该文件字段为空并产生 warning；日期字符串归一化为 `{type="date"}`；顶层 `file` 键被丢弃（避免与内置冲突） | `core/frontmatter.lua:1-5, 44, 158` |
| 注释 `//` 或 `<!-- -->` | Unsupported | 词法器报 `unsupported in nvim-dataview v1: /` 或 `<`（按实际字符） | P:149-151 |

备注：DQL 的 `links` 是目标名字符串数组（wikilink 取 `[[target|alias]]` 的
target 并去掉 `#heading`；Markdown 链接取文件名去 `.md`，跳过 `http(s)://`、
`mailto:` 与 `#` 锚点），而 Dataview 的 `file.links` 是 Link 对象数组。
`contains(file.links, "index")` 之类的用法可用，但 `file.links[0].path` 不可用。

## 2. DataviewJS：`dv.*` API

证据：`runtime/src/dataview/api.js`。`dv` 是一个 Proxy：支持集之外的任何属性
读取都抛
`UnsupportedError: dv.<prop>() is not implemented in nvim-dataview v1 (see docs/api-compatibility.md)`
（api.js:370-375），属性赋值抛
`UnsupportedError: dv assignment is not supported in nvim-dataview v1 (see docs/api-compatibility.md)`
（api.js:376-378）。

| API | 等级 | 备注 | 证据 |
| --- | --- | --- | --- |
| `dv.pages()` / `dv.pages("")` | Compatible | 全部页面 → `DataArray` | api.js:123-124 |
| `dv.pages('"folder"')` | Compatible | `file.folder` 等于 `folder` 或以其 + `/` 开头；`dv.pages('""')` 也返回全部 | api.js:129-137 |
| `dv.pages("#tag")` | Compatible | `file.tags` 精确包含该标签（不含 `#`） | api.js:138-141 |
| `dv.pages("[[link]]")`、`dv.pages("-folder")`、`dv.pages('"a" and "b"')` 等其它源 | Unsupported | `UnsupportedError: dv.pages(): unsupported source ...` | api.js:125-128, 142 |
| `dv.page(path)` | Compatible | 按 `id` 精确匹配；未命中且不带 `.md` 时补 `.md` 重试；无 → `null` | api.js:151-162 |
| `dv.current()` | Compatible | 查询所在缓冲区的实时 Page；无 → `null` | api.js:168-170 |
| `dv.array(x)` | Compatible | `DataArray` 原样；数组转 `DataArray` 副本；其它包成单元素 | api.js:177-181 |
| `dv.isArray(x)` | Compatible | `Array.isArray`（`DataArray` 为 Array 子类 → true） | api.js:188-190 |
| `dv.table(headers, rows)` | Compatible | 行按 `headers` 长度补齐 `""` / 截断；表头经 `toText` 转字符串；非数组参数抛 `TypeError` | api.js:197-208 |
| `dv.list(...args)` | Compatible | 单数组参数展开为 items；否则 `rest` 即 items | api.js:214-217 |
| `dv.header(level, text)` | Compatible | `level` 必须是 1..6 的整数，否则 `RangeError` | api.js:225-230 |
| `dv.paragraph(content)` | Compatible | 多行文本按行渲染 | api.js:236-238 |
| `dv.span(content)` | Compatible | 行内文本（渲染为独立文本行） | api.js:244-246 |
| `dv.el(tag, content, opts)` | **Partial** | 仅文本化：块级标签（div/p/table/ul/…，见 `BLOCK_TAGS`）→ paragraph，其余/未知标签 → span；`opts` 忽略；`content` 为数组时拼接 | api.js:35-40, 255-266 |
| `dv.taskList(hide)` | **Partial** | 签名与 Obsidian 不同：Obsidian 为 `dv.taskList(tasks, groupByFile?)`，此处只收集**当前页** `current.file.tasks`，可选 `hide=true` 隐藏已完成；结果渲染为任务列表（`[ ]`/`[x]` + 跳转路径） | api.js:272-284, `renderer/task.lua` |
| `dv.fileLink(path, embed, display)` | **Partial** | 构造指向 vault 文件的链接：序列化为 Link Cell、渲染为 `[[display]]`；`display` 缺省 = 文件名去 `.md`；**`embed` 被接受但忽略**（一律渲染 `[[name]]`，不加 `!` 前缀）；参数类型不符抛 `TypeError` | api.js:fileLink, serialize.js:LINK_MARK |
| `dv.date(input, fmt)` | **Partial** | 接受 ISO 串、`"today"`/`"now"`、DateTime 透传、JS `Date`、`{year,month,day,…}`；无时区串按**系统本地时区**解析；非法 → `TypeError`。**差异**：给定 `fmt` 时返回 `toFormat(fmt)` 字符串（Obsidian 返回 DateTime） | api.js:295-324 |
| `dv.duration(input, unit)` | **Partial** | 接受 `"7 days"`、`"1d2h"` 简式、ISO `P` 串、`{days:2}`、数字+单位、Duration 透传；单位别名表见 `UNIT_ALIASES`（`"m"` = minutes）；非法 → `TypeError`；Duration 方法依赖 luxon 档位（见 §4） | api.js:43-53, 79-106, 334-367 |
| `dv.query` / `dv.execute` / `dv.executeJs` / `dv.tryEvaluate` / `dv.evaluate` | Unsupported | Proxy 抛 `UnsupportedError` | api.js:370-375 |
| `dv.view` / `dv.io` / `dv.ds` / `dv.render` / `dv.mdBlocks` | Unsupported | 同上 | api.js:370-375 |
| `dv.formatting` / `dv.icon` / `dv.metadata` / `dv.toMarkdown` / `dv.markdownGenerator` / `dv.fileLink` | Unsupported | 同上 | api.js:370-375 |
| `dv.<任意未列属性>` 读取 / 任意属性赋值 | Unsupported | 读取抛 `UnsupportedError: dv.<prop>() is not implemented...`；赋值抛 `UnsupportedError: dv assignment is not supported...` | api.js:370-378 |

## 3. DataviewJS：`DataArray` 方法

证据：`runtime/src/dataview/data-array.js`。`class DataArray extends Array`：
可迭代、可 spread、可下标访问、有 `length`；除 `array()` / `join()` 外，返回
数组的链式方法均返回 `DataArray`。`dv.pages()` 的结果就是 `DataArray`。

| 方法 | 等级 | 备注 | 证据 |
| --- | --- | --- | --- |
| **隐式字段映射** `arr.field` | Compatible | Obsidian 语义：`dv.pages().file.name` 等对每个元素取 `field` 并返回 DataArray（可继续链式，如 `.file.link.join(" | ")`）；仅当**至少一个元素真实拥有该属性**时才映射，否则返回 `undefined`（避免鸭子类型探测被误映射）；数组自身属性/方法优先 | data-array.js:dataArrayGet |
| `where(fn)` | Compatible | `fn(value, index)` 同 `Array.prototype.filter` | data-array.js:124-126 |
| `filter(fn)` / `map(fn)` / `flatMap(fn)` / `slice(a, b)` / `find(fn)` / `includes(x)` / `indexOf(x)` / `reduce(fn, init)` / `some` / `every` / `join(sep)` / `forEach` / `at` 等 | Compatible | 继承自 `Array.prototype`（`ArraySpeciesCreate` 使返回数组的方法得到 `DataArray`） | data-array.js:118 |
| `sort(fn?, order?)` | Compatible | **非破坏性**（返回新 `DataArray`）。`fn.length >= 2` → 比较器；否则视为键函数（键用内置 `compareValues`）；省略 `fn` → 元素直接比较。`order` 仅 `"asc"`（默认）/`"desc"`，其它 → `RangeError`。**稳定排序**；`null`/`undefined` 恒排最后（`desc` 亦然）。混排规则：双方 DateTime/Date 按时间戳，双方 number/string/boolean 按自然序，其余按类型秩 `DateTime/Date(0) < number(1) < string(2) < boolean(3) < 其它(4)`，同秩按字符串比较 | data-array.js:7-18, 30-60, 135-166 |
| `groupBy(keyfn)` | Compatible | `keyfn` 为函数或点分属性路径字符串（如 `"status"`）；返回 `DataArray<{key, rows: DataArray}>`；其它参数类型 → `TypeError` | data-array.js:174-191 |
| `distinct()` | Compatible | 按稳定 JSON 键（对象键排序、含循环检测）去重，保留首次出现 | data-array.js:68-98, 197-208 |
| `limit(n)` | Compatible | `n` 必须是非负整数，否则 `RangeError` | data-array.js:216-221 |
| `first()` / `last()` | Compatible | 空数组返回 `undefined` | data-array.js:227-237 |
| `array()` | Compatible | 返回普通数组副本（不再是 `DataArray`） | data-array.js:243-245 |
| `length` | Compatible | 继承属性 | — |

## 4. Page 对象、文件视图与 luxon

证据：`runtime/src/dataview/pages.js`、`file.js`、`tasks.js`、
`utils/serialize.js`、`adapters/luxon.js`。

| 项 | 等级 | 备注 | 证据 |
| --- | --- | --- | --- |
| `scan.frontmatter_only = true`（可选索引模式，默认 false） | **Partial** | 每个文件只读头部 4 KB（frontmatter 未闭合时自动升级读 64 KB，仍超出则字段为空并警告）；只解析 YAML frontmatter，**不扫描**正文 `#tag`/`[[链接]]`/`- [ ]` 任务：`file.tags` 仅 frontmatter、`file.links`/`file.tasks` 为空；当前缓冲区（`this`/`current`）仍全文解析；切换开关会清空解析缓存并重建索引 | `core/index.lua`（`parse_entry`/`build_page`）、`config.lua` |
| frontmatter 字段平铺在页面顶层（`p.status`） | Compatible | `file` 与 `id` 由运行时权威生成并覆盖同名键 | pages.js:50-62 |
| `p.id` / `p.file.path` | Compatible | vault 相对路径（正斜杠）；`p.id` 缺省回退 `file.path` | pages.js:47, 60 |
| `file.name` `file.path` `file.folder` `file.ext` `file.size` | Compatible | 缺失补默认值（`""`/`0`） | file.js:28-34 |
| `file.ctime` / `file.mtime` | Compatible | 运行时转为 luxon `DateTime`（Unix 秒 → JS Date） | file.js:35-36, 50-52 |
| `file.cday` / `file.mday` | Compatible | Obsidian 隐式字段：创建/修改日期（`ctime`/`mtime` 按天取整） | file.js:40-44 |
| `file.tags` | Compatible | 字符串数组：frontmatter `tags` + 正文 `#tag` 合并去重 | `core/index.lua:214-227`, file.js:37 |
| `file.links` | **Partial** | 字符串数组（目标名），不是 Link 对象；`file.links[0].path` 不可用 | `core/index.lua:137-173`, file.js:38 |
| `file.tasks` | Compatible | 元素 `{text, completed, path, line}`；`dv.taskList` 使用同一结构 | `core/index.lua:174-184`, tasks.js:21-23 |
| `file.link` | Compatible | 页面视图上的 Link 对象：`path`/`display` 属性，`toString()` → `[[name]]`（`join()` 输出双链文本），序列化为 Link Cell；DQL 中同样可用 | pages.js:ingestPage, E:144-154 |
| `file.etags` / `file.inlinks` / `file.outlinks` / `file.starred` / `file.frontmatter` | Unsupported | 不提供（`undefined`） | file.js:29-40 |
| 日期字段 → luxon `DateTime` | Compatible | `{type:"date"}` 标记递归转换（含数组/嵌套对象）；非法值原样保留并 stderr 警告 | pages.js:89-125 |
| 时长字段 → luxon `Duration` | Compatible | `{type:"duration"}` 标记递归转换 | pages.js:108-119 |
| luxon（npm 模式） | Compatible | `runtime/package.json` 依赖 `luxon ^3.7.2`；`hello` 上报 `luxon: "npm"` | `runtime/package.json`, adapters/luxon.js:49-57 |
| luxon（fallback 模式） | **Partial** | npm 不可用时退化为内置子集：仅本地时区/数值偏移（无 IANA 时区名）；时长换算固定长度（year=365d、quarter=90d、month=30d、week=7d）；`toHuman()` 仅英文；`toFormat` 仅常用 token；`hello` 上报 `luxon: "fallback"` | adapters/luxon.js:1-23 |
| 单元格序列化 | Compatible | 任意返回值 → 协议 Cell：`DateTime`→`{type:"date"}`、`Duration`→`{type:"duration"}`、Page→`{type:"link"}`、任务→`{type:"task"}`、其它对象/循环→`{type:"json",text}` | utils/serialize.js:109-121, 167-169 |

## 5. 脚本运行环境与输出

证据：`runtime/src/engine/{sandbox,worker,executor}.js`、`protocol.js`、
`dataview/render.js`。

| 项 | 等级 | 备注 |
| --- | --- | --- |
| 顶层 `await` | Compatible | 脚本按异步函数体执行（`vm.runInNewContext` 支持顶层 await） |
| `this.app.workspace.getActiveFile()` | **Partial** | Obsidian 兼容 shim：返回当前查询源文件的最小描述 `{ path: <vault 相对路径> }`（无当前文件 → null）；**仅此一个方法**，其余 Obsidian API（vault/metadataCache/…）一律不存在 |
| `console.log/info/debug/warn/error/dir/table/trace` | Partial | 全部转发到运行时 stderr（前缀 `[nvim-dataview]`），不进入结果窗口；`:DataviewInfo` 的 `last stderr` 可见最近一行 |
| `setTimeout`/`clearTimeout`/`setInterval`/`clearInterval`/`queueMicrotask` | Compatible | 注入到 vm 上下文 |
| `TextEncoder` / `TextDecoder` | Compatible | 注入 |
| `require` / `process` / `fs` / `Buffer` / `fetch` / `module` / `exports` | Unsupported | 不存在（`ReferenceError` / `undefined`）；**能力裁剪而非安全沙箱**（`node:vm` 非安全边界） |
| 多输出块（`dv.header` + `dv.list` + …） | Compatible | 0 块 → 空 list；1 块 → 该块；≥2 块 → `document`，块间空行 |
| 硬超时 | Compatible | 超过 `engines.dataviewjs.timeout`（默认 5000ms）→ 杀 worker → `TimeoutError` 结果，运行时自动恢复 |
| 输出上限 | Compatible | 响应字节数超过 `max_output_bytes`（默认 1 MiB）→ `OutputLimit` 错误响应 |
| 取消正在运行的脚本 | Partial | 无单请求取消协议；语义为超时杀进程/worker 并重启（`restarts` 计数 +1，上限 1 次） |
