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
