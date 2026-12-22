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

  H.it("unsupported DQL errors explicitly (no silent approximation)", function()
    local q = require("dataview.dql.query")
    local index = require("dataview.core.index")
    for _, code in ipairs({
      "TASK\nFROM \"10-Work\"",
      "TABLE x\nGROUP BY status",
      "LIST\nFROM #数学",
    }) do
      local r = q.run(code, { pages = index.get_pages(), this = nil })
      H.eq(r.type, "error", "expected error Result for: " .. code)
      H.ok(r.text:lower():find("unsupported"), "message mentions unsupported: " .. r.text)
    end
    vim.cmd("DataviewClose")
  end)
end)
