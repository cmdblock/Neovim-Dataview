-- Renderer: protocol.md §4 Results -> display lines + jumpmap + highlights.
local H = dofile("tests/harness.lua")
local renderer = require("dataview.renderer")
local text = require("dataview.renderer.text")

---@param rendered table
---@return table<integer, string> line -> highlight group
local function hl_groups(rendered)
  local out = {}
  for _, h in ipairs(rendered.hl) do
    out[h.line] = h.group
  end
  return out
end

H.describe("renderer", function()
  H.it("renders a table with box drawing and column alignment", function()
    local res = renderer.render({
      type = "table",
      headers = { "File", "状态" },
      rows = {
        { "math", "todo" },
        { "中文笔记", "done" },
        { "x", vim.NIL },
      },
      source_paths = { "10-Work/math.md", "日记/中文笔记.md", vim.NIL },
    })
    -- rule, header, rule, 3 rows, rule
    H.eq(#res.lines, 7)
    local hl = hl_groups(res)
    H.eq(hl[1], "DataviewDelimiter")
    H.eq(hl[2], "DataviewTableHeader")
    H.eq(hl[3], "DataviewDelimiter")
    H.eq(hl[7], "DataviewDelimiter")
    H.ok(res.lines[2]:find("File", 1, true))
    H.ok(res.lines[2]:find("状态", 1, true))
    H.ok(res.lines[4]:find("math", 1, true))
    H.ok(res.lines[5]:find("中文笔记", 1, true))
    H.ok(res.lines[6]:find("x", 1, true))
    -- padded columns: every line has the same display width (CJK = 2 cells)
    local width = vim.fn.strdisplaywidth(res.lines[1])
    for i = 2, #res.lines do
      H.eq(vim.fn.strdisplaywidth(res.lines[i]), width, "display width of line " .. i)
    end
    H.eq(width, 15) -- 8 (col1) + 3 (" │ ") + 4 (col2)
    -- jumpmap follows source_paths on data lines only
    H.eq(res.jumpmap[4], "10-Work/math.md")
    H.eq(res.jumpmap[5], "日记/中文笔记.md")
    H.eq(res.jumpmap[6], nil)
    H.eq(res.jumpmap[1], nil)
  end)

  H.it("falls back to the first link cell when source_paths is missing", function()
    local res = renderer.render({
      type = "table",
      headers = { "Note" },
      rows = { { { type = "link", path = "sub/b.md", display = "b" } } },
    })
    H.eq(#res.lines, 5) -- rule, header, rule, row, rule
    H.eq(res.jumpmap[4], "sub/b.md")
    H.ok(res.lines[4]:find("[[b]]", 1, true), "link cell renders as wikilink: " .. res.lines[4])
  end)

  H.it("skips the header row when headers are empty", function()
    local res = renderer.render({ type = "table", headers = {}, rows = { { "a" }, { "b" } } })
    H.eq(#res.lines, 4) -- rule, 2 rows, rule
    local hl = hl_groups(res)
    H.eq(hl[1], "DataviewDelimiter")
    H.eq(hl[2], nil)
    H.eq(hl[4], "DataviewDelimiter")
  end)

  H.it("renders lists with jumpmap and multi-line cells", function()
    local res = renderer.render({
      type = "list",
      items = {
        { type = "link", path = "a.md", display = "a" },
        "plain",
        "line1\nline2",
      },
      source_paths = { "a.md", vim.NIL, vim.NIL },
    })
    H.eq(#res.lines, 4)
    H.eq(res.lines[1], "[[a]]")
    H.eq(res.lines[2], "plain")
    H.eq(res.lines[3], "line1")
    H.eq(res.lines[4], "line2")
    H.eq(res.jumpmap[1], "a.md")
    H.eq(res.jumpmap[2], nil)
    H.eq(res.jumpmap[3], nil)
    -- link-cell fallback when source_paths is absent
    local res2 = renderer.render({ type = "list", items = { { type = "link", path = "z.md", display = "z" } } })
    H.eq(res2.jumpmap[1], "z.md")
  end)

  H.it("renders tasks with state prefixes and highlights", function()
    local res = renderer.render({
      type = "task",
      items = {
        { text = "open task", completed = false, path = "a.md", line = 3 },
        { text = "done task", completed = true, path = "b.md", line = 4 },
      },
    })
    H.eq(#res.lines, 2)
    H.eq(res.lines[1], "[ ] open task")
    H.eq(res.lines[2], "[x] done task")
    local hl = hl_groups(res)
    H.eq(hl[1], "DataviewTaskTodo")
    H.eq(hl[2], "DataviewTaskDone")
    H.eq(res.jumpmap[1], "a.md")
    H.eq(res.jumpmap[2], "b.md")
  end)

  H.it("renders header, error and unknown results", function()
    local h = renderer.render({ type = "header", level = 3, text = "Section" })
    H.eq(h.lines, { "### Section" })
    H.eq(hl_groups(h)[1], "DataviewHeader")

    local e = renderer.render({ type = "error", text = "boom\nnow" })
    H.eq(#e.lines, 1)
    H.ok(e.lines[1]:find("boom", 1, true), e.lines[1])
    H.eq(hl_groups(e)[1], "DataviewError")

    local u = renderer.render({ type = "nope" })
    H.eq(#u.lines, 1)
    H.ok(u.lines[1]:find("unknown result type", 1, true), u.lines[1])

    local n = renderer.render(nil)
    H.ok(n.lines[1]:find("no result", 1, true), n.lines[1])
  end)

  H.it("merges document blocks with blank lines and offsets", function()
    local res = renderer.render({
      type = "document",
      blocks = {
        { type = "header", level = 2, text = "任务" },
        { type = "task", items = { { text = "写总结", completed = false, path = "a.md", line = 3 } } },
        { type = "paragraph", text = "hello" },
      },
    })
    H.eq(#res.lines, 5) -- header, blank, task, blank, paragraph
    H.eq(res.lines[1], "## 任务")
    H.eq(res.lines[2], "")
    H.eq(res.lines[3], "[ ] 写总结")
    H.eq(res.lines[4], "")
    H.eq(res.lines[5], "hello")
    local hl = hl_groups(res)
    H.eq(hl[1], "DataviewHeader")
    H.eq(hl[3], "DataviewTaskTodo")
    H.eq(res.jumpmap[3], "a.md")
  end)

  H.it("truncates oversized output", function()
    local items = {}
    for i = 1, 3000 do
      items[i] = "row " .. i
    end
    local res = renderer.render({ type = "list", items = items }, { max_lines = 10 })
    H.eq(#res.lines, 10)
    H.ok(res.lines[10]:find("truncated", 1, true), res.lines[10])
    H.ok(res.lines[10]:find("2991", 1, true), res.lines[10])
  end)

  H.it("converts protocol cells to display text", function()
    H.eq(text.cell_to_text(vim.NIL), "")
    H.eq(text.cell_to_text(nil), "")
    H.eq(text.cell_to_text("hi"), "hi")
    H.eq(text.cell_to_text(3), "3")
    H.eq(text.cell_to_text(2.5), "2.5")
    H.eq(text.cell_to_text(true), "true")
    H.eq(text.cell_to_text(false), "false")
    H.eq(text.cell_to_text({ type = "date", value = "2026-11-13" }), "2026-11-13")
    H.eq(text.cell_to_text({ type = "link", path = "a.md", display = "a" }), "[[a]]")
    H.eq(text.cell_to_text({ type = "link", path = "b.md" }), "[[b.md]]", "empty display falls back to path")
    H.eq(text.cell_to_text({ type = "json", text = "{}" }), "{}")
    H.eq(text.cell_to_text({ "a", "b" }), "a, b")
    H.eq(text.cell_to_text({ "a", vim.NIL, "b" }), "a, b")
    H.eq(text.cell_to_text(10), "10")
  end)
end)
