-- Integration: DQL engine end-to-end in real Neovim (dev-doc §12.3 Test A).
-- Loaded by tests/integration/run.lua; uses tests/harness.lua singleton.
local H = dofile("tests/harness.lua")
local G = dofile("tests/integration/vault_gen.lua")

local dir, orig

H.describe("integration DQL (test A)", function()
  H.it("setup + index the Chinese-path fixture vault", function()
    dir = G.small_vault()
    local res = require("dataview").setup({ vault_root = dir, auto_refresh = false })
    H.ok(res.ok, "setup failed: " .. tostring(res.err))
    local index = require("dataview.core.index")
    index.reset()
    index.build_once()
    local st = index.stats()
    H.eq(st.files, 4, "fixture should index exactly the 4 .md files (txt + .obsidian excluded)")
    local math_page = index.get_page("10-Work/数学.md")
    H.ok(math_page, "page for 10-Work/数学.md")
    H.eq(math_page.fields.status, "todo")
    H.eq(math_page.fields.priority, 5)
    H.eq(type(math_page.fields.due), "table")
    H.eq(math_page.fields.due.type, "date")
    -- tags: frontmatter flow list + inline #tag merged
    local tagset = {}
    for _, t in ipairs(math_page.file.tags) do
      tagset[t] = true
    end
    H.ok(tagset["数学"] and tagset["学习"] and tagset["几何"], "tags merged: " .. vim.inspect(math_page.file.tags))
    H.ok(#math_page.file.links >= 1, "wikilink extracted")
    H.eq(#math_page.file.tasks, 2)
    H.eq(math_page.file.tasks[1].completed, false)
  end)

  H.it(":Dataview runs cursor block, renders table, keeps jumpmap", function()
    orig = G.run_block(dir .. "/10-Work/index.md", "dataview", 1)
    local win, buf = G.result_win()
    H.ok(buf, "float window opened")
    H.ok(G.has(buf, "file%.name"), "header row present")
    H.ok(G.has(buf, "数学"), "math row (status=todo) rendered")
    H.ok(not G.has(buf, "english"), "done file filtered out by WHERE")
    -- jumpmap maps a row to the vault-relative path
    local mapped = false
    for _, path in pairs(vim.b[buf].dataview_jumpmap or {}) do
      if path == "10-Work/数学.md" then
        mapped = true
      end
    end
    H.ok(mapped, "jumpmap contains 10-Work/数学.md")
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_set_current_win(orig)
  end)

  H.it(":Dataview inside the result window re-runs the last query", function()
    orig = G.run_block(dir .. "/10-Work/index.md", "dataview", 1)
    local win, buf = G.result_win()
    H.ok(buf, "float opened")
    vim.api.nvim_set_current_win(win) -- focus the result window
    vim.cmd("Dataview") -- must refresh, not warn "no block under cursor"
    local w2, b2 = G.result_win()
    H.ok(w2 and G.has(b2, "数学"), "result still rendered after :Dataview inside the float")
    vim.api.nvim_win_close(w2, true)
    vim.api.nvim_set_current_win(orig)
  end)

  H.it("Enter-jump opens the mapped source file", function()
    orig = G.run_block(dir .. "/10-Work/index.md", "dataview", 1)
    local win, buf = G.result_win()
    -- find the mapped row, put cursor there, invoke the <CR> action
    local target_row
    for row, path in pairs(vim.b[buf].dataview_jumpmap or {}) do
      if path == "10-Work/数学.md" then
        target_row = tonumber(row)
      end
    end
    H.ok(target_row, "row for math in jumpmap")
    vim.api.nvim_win_set_cursor(win, { target_row, 0 })
    require("dataview.ui.keymaps").open_file_at_cursor(buf)
    local cur = vim.api.nvim_buf_get_name(0):gsub("\\", "/")
    H.ok(cur:lower():match("10%-work/数学%.md$"), "switched to math.md buffer, got " .. cur)
    -- float still open? it should remain visible
    local w2 = G.result_win()
    H.ok(w2, "float stays open after jump")
    if w2 then
      vim.api.nvim_win_close(w2, true)
    end
    vim.api.nvim_set_current_win(orig)
  end)

  H.it("result window is markdown so user markdown keymaps (gd) fire", function()
    -- user scenario: their config maps `gd` on markdown buffers to follow the
    -- [[wikilink]] under the cursor; the result window must be a markdown
    -- buffer for that mapping to exist there.
    local group = vim.api.nvim_create_augroup("dv_it_gd", { clear = true })
    vim.api.nvim_create_autocmd("FileType", {
      group = group,
      pattern = "markdown",
      callback = function(ev)
        vim.keymap.set("n", "gd", function()
          vim.g.dv_gd_fired = "markdown:" .. vim.bo[ev.buf].filetype
        end, { buffer = ev.buf, nowait = true, silent = true, noremap = true })
      end,
    })
    orig = G.run_block(dir .. "/10-Work/index.md", "dataview", 1)
    local win, buf = G.result_win()
    H.eq(vim.bo[buf].filetype, "markdown", "result buffer must be markdown")
    H.eq(vim.b[buf].dataview_result, true, "result buffer keeps its plugin marker")
    vim.api.nvim_set_current_win(win)
    vim.g.dv_gd_fired = nil
    vim.api.nvim_feedkeys("gd", "x", false)
    vim.wait(2000, function()
      return vim.g.dv_gd_fired ~= nil
    end, 20)
    H.eq(vim.g.dv_gd_fired, "markdown:markdown", "gd mapping set via FileType markdown fires in the result window")
    vim.g.dv_gd_fired = nil
    vim.api.nvim_del_augroup_by_id(group)
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_set_current_win(orig)
  end)

  H.it("user regression: lowercase keywords + ! negation", function()
    G.write(dir .. "/20-Study/10-Tools/00-安装.md", "---\nstatus: todo\n---\n# 00-安装\n")
    G.write(dir .. "/20-Study/10-Tools/00-tools.md", "---\nstatus: todo\n---\n# 00-tools\n")
    local index = require("dataview.core.index")
    index.reset()
    index.build_once()
    local file = dir .. "/工具查询.md"
    G.write(file, [[```dataview
table
from "20-Study/10-Tools"
WHERE  contains(file.name, "00") and !contains(file.name, "00-tools")
```
]])
    orig = G.run_block(file, "dataview", 1)
    local win, buf = G.result_win()
    H.ok(G.has(buf, "00%-安装"), "file with 00 but not 00-tools must match")
    H.ok(not G.has(buf, "00%-tools"), "negated contains must exclude 00-tools")
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_set_current_win(orig)
  end)

  H.it("user regression: bare TABLE over nested Chinese/space folder", function()
    -- exactly the structure a user reported failing with
    -- "unsupported in nvim-dataview v1: FROM"
    G.write(dir .. "/10-Work/UP 主/自己视频文案/脚本A.md", "---\nstatus: todo\n---\n# 脚本A\n")
    G.write(dir .. "/10-Work/UP 主/自己视频文案/脚本B.md", "---\nstatus: doing\n---\n# 脚本B\n")
    G.write(dir .. "/10-Work/UP 主/自己视频文案/脚本C.md", "---\nstatus: done\n---\n# 脚本C\n")
    local index = require("dataview.core.index")
    index.reset()
    index.build_once()
    local file = dir .. "/看板.md"
    G.write(file, [[## todo

```dataview
TABLE
FROM "10-Work/UP 主/自己视频文案"
WHERE status = "todo"
```

## doing

```dataview
TABLE
FROM "10-Work/UP 主/自己视频文案"
WHERE status = "doing"
```

## done

```dataview
TABLE
FROM "10-Work/UP 主/自己视频文案"
WHERE status = "done"
```
]])
    orig = G.run_block(file, "dataview", 1)
    local win, buf = G.result_win()
    H.ok(G.has(buf, "脚本A"), "todo section shows 脚本A")
    H.ok(not G.has(buf, "脚本B") and not G.has(buf, "脚本C"), "todo section filters the rest")
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_set_current_win(orig)
    orig = G.run_block(file, "dataview", 2)
    win, buf = G.result_win()
    H.ok(G.has(buf, "脚本B"), "doing section shows 脚本B")
    H.ok(not G.has(buf, "脚本A") and not G.has(buf, "脚本C"))
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_set_current_win(orig)
    orig = G.run_block(file, "dataview", 3)
    win, buf = G.result_win()
    H.ok(G.has(buf, "脚本C"), "done section shows 脚本C")
    H.ok(not G.has(buf, "脚本A") and not G.has(buf, "脚本B"))
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_set_current_win(orig)
    -- the bare TABLE column defaults to file.link; header shows it
    orig = G.run_block(file, "dataview", 1)
    local w3, b3 = G.result_win()
    H.ok(G.has(b3, "file%.link"), "bare TABLE default header is file.link")
    vim.api.nvim_win_close(w3, true)
    vim.api.nvim_set_current_win(orig)
  end)

  H.it("user regression: WITHOUT ID + AS + GROUP BY with rows.* columns", function()
    local folder = "20-Study/10-Tools/代码编辑器/neovim/neovim 插件总览"
    G.write(dir .. "/" .. folder .. "/01 插件A.md", "---\ntopic: 编辑\ndescription: 描述A\n---\n# A\n")
    G.write(dir .. "/" .. folder .. "/02 插件B.md", "---\ntopic: 编辑\ndescription: 描述B\n---\n# B\n")
    G.write(dir .. "/" .. folder .. "/03 插件C.md", "---\ntopic: 查找\ndescription: 描述C\n---\n# C\n")
    local index = require("dataview.core.index")
    index.reset()
    index.build_once()
    local file = dir .. "/插件总览.md"
    G.write(file, [[```dataview
table without id
topic as 主题,
rows.file.link as Title,
rows.description as 说明
from "20-Study/10-Tools/代码编辑器/neovim/neovim 插件总览"
WHERE !contains(file.name, "00")
group by topic
sort file.name
```
]])
    orig = G.run_block(file, "dataview", 1)
    local win, buf = G.result_win()
    H.ok(G.has(buf, "主题"), "alias header 主题")
    H.ok(G.has(buf, "Title"), "alias header Title")
    H.ok(G.has(buf, "说明"), "alias header 说明")
    H.ok(G.has(buf, "编辑"), "group key 编辑")
    H.ok(G.has(buf, "查找"), "group key 查找")
    H.ok(G.has(buf, "描述A"), "rows.description cell")
    H.ok(G.has(buf, "插件A"), "rows.file.link cell")
    H.ok(G.has(buf, "插件B"), "rows.file.link cell")
    H.ok(not G.has(buf, "描述D"), "no phantom rows")
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_set_current_win(orig)
  end)

  H.it("GROUP BY aggregates: length/sum/min/max/average over rows", function()
    G.write(dir .. "/20-Study/agg/A.md", "---\ntopic: t1\npriority: 3\n---\n# A\n")
    G.write(dir .. "/20-Study/agg/B.md", "---\ntopic: t1\npriority: 1\n---\n# B\n")
    G.write(dir .. "/20-Study/agg/C.md", "---\ntopic: t2\npriority: 5\n---\n# C\n")
    local index = require("dataview.core.index")
    index.reset()
    index.build_once()
    local file = dir .. "/聚合.md"
    G.write(file, [[```dataview
table without id
topic as 主题,
length(rows) as 数量,
sum(rows.priority) as 总,
min(rows.priority) as 小,
max(rows.priority) as 大,
average(rows.priority) as 均
from "20-Study/agg"
group by topic
```
]])
    orig = G.run_block(file, "dataview", 1)
    local win, buf = G.result_win()
    local full = table.concat(G.lines(buf), "\n")
    H.ok(full:find("主题") and full:find("数量"), "aggregate headers")
    H.ok(full:find("t1") and full:find("t2"), "group keys")
    -- t1 row: 2 | 4 | 1 | 3 | 2 ; t2 row: 1 | 5 | 5 | 5 | 5
    H.ok(full:find("2%s*│%s*4%s*│%s*1%s*│%s*3%s*│%s*2"), "t1 aggregates (length/sum/min/max/average):\n" .. full)
    H.ok(full:find("1%s*│%s*5%s*│%s*5%s*│%s*5%s*│%s*5"), "t2 aggregates:\n" .. full)
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_set_current_win(orig)
  end)

  H.it("unsupported DQL errors explicitly (no silent approximation)", function()
    local q = require("dataview.dql.query")
    local index = require("dataview.core.index")
    for _, code in ipairs({
      "TASK\nFROM \"10-Work\"",
      "TABLE x\nFLATTEN status",
      "LIST\nFROM #数学",
    }) do
      local r = q.run(code, { pages = index.get_pages(), this = nil })
      H.eq(r.type, "error", "expected error Result for: " .. code)
      H.ok(r.text:lower():find("unsupported"), "message mentions unsupported: " .. r.text)
    end
    vim.cmd("DataviewClose")
  end)
end)
