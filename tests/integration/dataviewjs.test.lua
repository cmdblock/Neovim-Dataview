-- Integration: DataviewJS via the real Node runtime in Neovim (dev-doc §12.3 Tests B-D,
-- plus timeout / unsupported-API / empty-vault / toggle / refresh / info).
local H = dofile("tests/harness.lua")
local G = dofile("tests/integration/vault_gen.lua")

local dir, orig

-- block order inside 10-Work/index.md:
--   dataviewjs #1 = dv.table, #2 = header+list, #3 = throw, #4 = list+paragraph
H.describe("integration DataviewJS", function()
  H.it("test B: dv.table through spawned runtime renders in float", function()
    dir = dir or G.small_vault()
    require("dataview").setup({ vault_root = dir, auto_refresh = false })
    local index = require("dataview.core.index")
    index.reset()
    index.build_once()
    orig = G.run_block(dir .. "/10-Work/index.md", "dataviewjs", 1)
    G.wait_for(function()
      local w, b = G.result_win()
      return b ~= nil and G.has(b, "todo") and G.has(b, "数学")
    end, 30000)
    local win, buf = G.result_win()
    H.ok(buf, "float opened")
    H.ok(G.has(buf, "文件名"), "header cell rendered")
    H.ok(not G.has(buf, "english"), "WHERE filtered out in JS engine")
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    vim.api.nvim_set_current_win(orig)
  end)

  H.it("runtime is ready and reports node/luxon", function()
    local st = require("dataview.node.runtime").status()
    H.eq(st.state, "ready")
    H.ok(st.node and st.node:sub(1, 1) == "v", "node version: " .. tostring(st.node))
    H.eq(st.luxon, "npm")
  end)

  H.it("test C: mixed output (header + list) renders as document", function()
    orig = G.run_block(dir .. "/10-Work/index.md", "dataviewjs", 2)
    G.wait_for(function()
      local w, b = G.result_win()
      return b ~= nil and G.has(b, "学习任务")
    end, 20000)
    local win, buf = G.result_win()
    H.ok(G.has(buf, "## 学习任务"), "header block")
    H.ok(G.has(buf, "reading"), "list block")
    if win and vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
    vim.api.nvim_set_current_win(orig)
  end)

  H.it("test D: throwing script shows error, Neovim survives", function()
    orig = G.run_block(dir .. "/10-Work/index.md", "dataviewjs", 3)
    G.wait_for(function()
      local w, b = G.result_win()
      return b ~= nil and G.has(b, "Test Error")
    end, 20000)
    local win, buf = G.result_win()
    H.ok(G.has(buf, "Test Error"), "error line rendered")
    -- still responsive + runtime reusable afterwards
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_set_current_win(orig)
    local done, res
    require("dataview.node.executor").execute("dv.list(['ok'])", { vault_root = dir }, function(r)
      done, res = true, r
    end)
    G.wait_for(function()
      return done
    end, 20000)
    H.eq(res.type, "list")
    H.eq(res.items[1], "ok")
  end)

  H.it("unsupported dv API is explicit, not silent", function()
    local done, res
    require("dataview.node.executor").execute('dv.view("x")', { vault_root = dir }, function(r)
      done, res = true, r
    end)
    G.wait_for(function()
      return done
    end, 20000)
    H.eq(res.type, "error")
    H.ok(res.text:find("UnsupportedError"), res.text)
    H.ok(res.text:find("dv.view"), res.text)
  end)

  H.it("empty vault: pages=[] arrives as JSON array and renders", function()
    local empty = G.mktemp("empty")
    require("dataview").setup({ vault_root = empty, auto_refresh = false })
    require("dataview.core.index").reset()
    require("dataview.core.index").build_once()
    H.eq(#require("dataview.core.index").get_pages(), 0)
    local done, res
    require("dataview.node.executor").execute(
      "dv.list(dv.pages().map(p => p.file.name).array());",
      { vault_root = empty },
      function(r)
        done, res = true, r
      end
    )
    G.wait_for(function()
      return done
    end, 20000)
    -- restore fixture vault config BEFORE asserting so a failure cannot leak
    -- a broken vault_root into later tests
    require("dataview").setup({ vault_root = dir, auto_refresh = false })
    require("dataview.core.index").reset()
    require("dataview.core.index").build_once()
    G.rmrf(empty)
    H.eq(res.type, "list", vim.inspect(res))
    H.eq(#(res.items or {}), 0)
  end)

  H.it(":DataviewRefresh re-runs last query; toggle closes/reopens", function()
    orig = G.run_block(dir .. "/10-Work/index.md", "dataviewjs", 4)
    G.wait_for(function()
      local w, b = G.result_win()
      return b ~= nil and G.has(b, "混合段落第二块")
    end, 20000)
    vim.cmd("DataviewRefresh")
    G.wait_for(function()
      local w, b = G.result_win()
      return b ~= nil and G.has(b, "reading") == false and G.has(b, "混合段落第二块")
    end, 20000)
    vim.cmd("DataviewToggle")
    H.ok(not G.result_win(), "toggle closed")
    vim.cmd("DataviewToggle")
    local w2, b2 = G.result_win()
    H.ok(w2 and G.has(b2, "混合段落第二块"), "toggle reopened with last result")
    vim.api.nvim_win_close(w2, true)
    vim.api.nvim_set_current_win(orig)
  end)

  H.it(":DataviewInfo renders status without error", function()
    local ok = pcall(function()
      vim.cmd("DataviewInfo")
    end)
    H.ok(ok, "DataviewInfo must not error")
  end)

  H.it("user regression: dv.fileLink + file.mday grouped board script", function()
    G.write(dir .. "/80-Projects/写视频-任务流程.md", "---\nstatus: doing\n---\n# 写视频\n")
    G.write(dir .. "/80-Projects/剪视频-任务流程.md", "---\nstatus: todo\n---\n# 剪视频\n")
    G.write(dir .. "/80-Projects/发视频-任务流程.md", "---\nstatus: done\n---\n# 发视频\n")
    G.write(dir .. "/80-Projects/无关笔记.md", "---\nstatus: doing\n---\n# 无关\n")
    local index = require("dataview.core.index")
    index.reset()
    index.build_once()
    local file = dir .. "/项目看板.md"
    G.write(file, [[```dataviewjs
const pages = dv.pages('"80-Projects"').where(p => p.file.name.includes("任务流程"));

// 分组逻辑保持不变
const groups = pages.groupBy(p => p.status);

const statusOrder = {
    "todo": 1,
    "doing": 2,
    "done": 3
};

const sortedGroups = groups.sort(g => statusOrder[g.key] || 99, 'asc');

for (let group of sortedGroups) {
    if (group.key) {
        dv.header(3, group.key);

        // 将 dv.list 改为 dv.table
        dv.table(
            ["任务名称", "更新时间"], // 这里定义表头
            group.rows.map(p => {
                // 处理文件名：去掉“-任务流程”
                const cleanName = p.file.name.replace("-任务流程", "");

                // 返回表格的一行数据
                return [
                    dv.fileLink(p.file.path, false, cleanName), // 第一列：清洁后的链接
                    p.file.mday // 第二列：展示最后修改日期（可选，不需要可删除）
                ];
            })
        );
    }
}
```
]])
    orig = G.run_block(file, "dataviewjs", 1)
    G.wait_for(function()
      local w, b = G.result_win()
      return b ~= nil and G.has(b, "发视频")
    end, 30000)
    local win, buf = G.result_win()
    local full = table.concat(G.lines(buf), "\n")
    H.ok(full:find("### todo") and full:find("### doing") and full:find("### done"), "status headers:\n" .. full)
    H.ok(full:find("任务名称") and full:find("更新时间"), "table headers")
    H.ok(full:find("%[%[写视频%]%]"), "cleanName wikilink")
    H.ok(full:find("%[%[剪视频%]%]"), "cleanName wikilink")
    H.ok(full:find("%[%[发视频%]%]"), "cleanName wikilink")
    H.ok(not full:find("无关", 1, true), "file without 任务流程 must be filtered out")
    H.ok(full:find("%d%d%d%d%-%d%d%-%d%d"), "file.mday date rendered")
    local iTodo = full:find("### todo")
    local iDoing = full:find("### doing")
    local iDone = full:find("### done")
    H.ok(iTodo and iDoing and iDone and iTodo < iDoing and iDoing < iDone, "statusOrder todo < doing < done")
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_set_current_win(orig)
  end)

  H.it("user regression: MOC script with this.app + DataArray.file.link", function()
    G.write(dir .. "/60-todo/MOC/A 笔记.md", "# A\n")
    G.write(dir .. "/60-todo/MOC/B 笔记.md", "# B\n")
    local index = require("dataview.core.index")
    index.reset()
    index.build_once()
    local file = dir .. "/60-todo/MOC/MOC.md"
    G.write(file, [[```dataviewjs
// 获取当前活动的文件
let activeFile = this.app.workspace.getActiveFile();
// 获取当前文件的路径
let activeFilePath = activeFile.path;
// 获取当前文件夹的路径
let activeFolderPath = activeFilePath.substring(0, activeFilePath.lastIndexOf('/'));

// 排除当前文件
dv.paragraph('<center><sub>📁MOC</sub><center>')
dv.span("<sub>" + dv.pages(`"${activeFolderPath}"`)
    .sort()
    .where(f => f.file.path !== activeFilePath) // 用完整的路径比较，确保排除当前文件
    .sort(k => k.file.name, 'asc')
    .file.link.join(" <sup><sub>  | </sub></sup>"));
dv.span("<br><br>");
```
]])
    orig = G.run_block(file, "dataviewjs", 1)
    G.wait_for(function()
      local w, b = G.result_win()
      return b ~= nil and G.has(b, "MOC")
    end, 30000)
    local win, buf = G.result_win()
    local full = table.concat(G.lines(buf), "\n")
    H.ok(full:find("📁MOC", 1, true), "MOC marker rendered")
    H.ok(full:find("%[%[A 笔记%]%]"), "wikilink to A 笔记")
    H.ok(full:find("%[%[B 笔记%]%]"), "wikilink to B 笔记")
    H.ok(not full:find("%[%[MOC%]%]"), "current file must be excluded")
    H.ok(not full:find("undefined", 1, true), "no TypeError artifacts")
    vim.api.nvim_win_close(win, true)
    vim.api.nvim_set_current_win(orig)
  end)

  H.it("hard timeout kills the worker loop, runtime recovers", function()
    require("dataview").setup({
      vault_root = dir,
      auto_refresh = false,
      engines = { dataviewjs = { timeout = 800 } },
    })
    local done, res
    require("dataview.node.executor").execute("dv.list(['never']); while (true) {}", { vault_root = dir }, function(r)
      done, res = true, r
    end)
    G.wait_for(function()
      return done
    end, 20000)
    H.eq(res.type, "error", vim.inspect(res))
    H.ok(res.text:find("Timeout"), "expected TimeoutError, got: " .. tostring(res.text))
    -- runtime must serve the next request afterwards
    local done2, res2
    require("dataview.node.executor").execute("dv.list(['alive'])", { vault_root = dir }, function(r)
      done2, res2 = true, r
    end)
    G.wait_for(function()
      return done2
    end, 25000)
    H.eq(res2.type, "list", vim.inspect(res2))
    require("dataview").setup({ vault_root = dir, auto_refresh = false })
  end)
end)
