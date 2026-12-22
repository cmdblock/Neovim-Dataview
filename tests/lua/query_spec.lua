-- DQL query execution against in-memory pages (dql/query): FROM/WHERE/SORT/
-- LIMIT, comparison semantics and protocol.md §4 Result shapes.
local H = dofile("tests/harness.lua")
local query = require("dataview.dql.query")

---@param id string vault-relative path
---@param fields table|nil
---@return table page
local function page(id, fields)
  local base = id:match("([^/]+)$")
  local name = base:match("^(.*)%.[^%.]+$") or base
  local folder = id:match("^(.*)/[^/]+$") or ""
  return {
    id = id,
    file = {
      name = name,
      path = id,
      folder = folder,
      ext = "md",
      size = 1,
      ctime = 1,
      mtime = 100,
      tags = {},
      links = {},
      tasks = {},
    },
    fields = fields or {},
  }
end

local PAGES = {
  page("a.md", {
    status = "todo",
    priority = 3,
    done = false,
    due = { type = "date", value = "2026-11-13" },
    start = { type = "date", value = "2026-01-01" },
    tags = { "x", "y" },
    topic = "A",
    description = "描述a",
  }),
  page("sub/b.md", {
    status = "done",
    priority = 1,
    done = true,
    due = { type = "date", value = "2026-05-01" },
    start = { type = "date", value = "2026-02-01" },
    tags = { "y" },
    topic = "A",
    description = "描述b",
  }),
  page("sub/c.md", { status = "todo", priority = 5, done = false, topic = "B", description = "描述c" }),
}

---@param code string
---@param opts table|nil
---@return table Result
local function run(code, opts)
  opts = opts or {}
  if opts.pages == nil then
    opts.pages = PAGES
  end
  return query.run(code, opts)
end

H.describe("dql.query", function()
  H.it("runs TABLE ... FROM/WHERE/SORT/LIMIT end to end", function()
    local res = run('TABLE file.name, status FROM "" WHERE priority >= 2 SORT priority DESC LIMIT 5')
    H.eq(res.type, "table")
    H.eq(res.headers, { "file.name", "status" })
    H.eq(#res.rows, 2)
    H.eq(res.rows[1], { "c", "todo" })
    H.eq(res.rows[2], { "a", "todo" })
    H.eq(res.source_paths, { "sub/c.md", "a.md" })
  end)

  H.it("matches FROM folders on segment boundaries", function()
    local res = run('TABLE file.name FROM "sub"')
    H.eq(#res.rows, 2)
    H.eq(res.rows[1][1], "b")
    H.eq(res.rows[2][1], "c")
    -- "su" must not match "sub/..." (prefix without a segment boundary)
    local res2 = run('TABLE file.name FROM "su"')
    H.eq(#res2.rows, 0)
    -- an exact file path matches itself
    local res3 = run('TABLE file.name FROM "sub/b.md"')
    H.eq(#res3.rows, 1)
    H.eq(res3.rows[1][1], "b")
  end)

  H.it("resolves FROM this.file.folder against the query source", function()
    local res = run("TABLE file.name FROM this.file.folder", { this = page("sub/b.md") })
    H.eq(#res.rows, 2)
    H.eq(res.rows[1][1], "b")
    H.eq(res.rows[2][1], "c")
    -- a non-string resolution is an explicit error, never a silent fallback
    local bad = run("TABLE file.name FROM priority", { this = page("x.md", { priority = 3 }) })
    H.eq(bad.type, "error")
    H.ok(bad.text:find("FROM expects", 1, true), bad.text)
  end)

  H.it("applies comparison semantics (dates, bools, null, mismatch)", function()
    -- date markers compare by their value string
    local d = run("TABLE file.name WHERE due > start")
    H.eq(#d.rows, 2) -- a and b; c has no due (null)
    -- null equals only null; every other null comparison is false (incl. !=)
    local n1 = run("TABLE file.name WHERE due = null")
    H.eq(#n1.rows, 1)
    H.eq(n1.rows[1][1], "c")
    local n2 = run("TABLE file.name WHERE due != null")
    H.eq(#n2.rows, 0)
    -- type mismatch -> false for every operator (no coercion)
    local t1 = run('TABLE file.name WHERE priority > "x"')
    H.eq(#t1.rows, 0)
    -- bools: equality only
    local b1 = run("TABLE file.name WHERE done = true")
    H.eq(#b1.rows, 1)
    H.eq(b1.rows[1][1], "b")
    local b2 = run("TABLE file.name WHERE done > true")
    H.eq(#b2.rows, 0)
    -- strings compare lexicographically
    local s1 = run('TABLE file.name WHERE status > "done"')
    H.eq(#s1.rows, 2) -- "todo" > "done"
    H.eq(s1.rows[1][1], "a")
    H.eq(s1.rows[2][1], "c")
  end)

  H.it("supports contains() on strings and arrays", function()
    local r1 = run('TABLE file.name WHERE contains(file.name, "b")')
    H.eq(#r1.rows, 1)
    H.eq(r1.rows[1][1], "b")
    local r2 = run('TABLE file.name WHERE contains(tags, "y")')
    H.eq(#r2.rows, 2) -- a and b carry the "y" tag
    local r3 = run('LIST file.name WHERE contains(file.name, "z")')
    H.eq(r3.type, "list")
    H.eq(#r3.items, 0)
  end)

  H.it("evaluates AND/OR/NOT with parentheses", function()
    local res = run('TABLE file.name WHERE NOT (status = "done") AND priority >= 3')
    H.eq(#res.rows, 2)
    H.eq(res.rows[1][1], "a")
    H.eq(res.rows[2][1], "c")
    local or_res = run("TABLE file.name WHERE priority = 1 OR priority = 5")
    H.eq(#or_res.rows, 2)
    H.eq(or_res.rows[1][1], "b")
    H.eq(or_res.rows[2][1], "c")
  end)

  H.it("supports ! negation, && / || and == aliases (lowercase keywords too)", function()
    local res = run('table file.name\nfrom ""\nwhere !contains(file.name, "b") && status = "todo"')
    H.eq(res.type, "table")
    H.eq(res.headers, { "file.name" })
    H.eq(#res.rows, 2, "a.md and sub/c.md match; sub/b.md excluded by !contains")
    local eq = run("TABLE file.name WHERE priority == 5")
    H.eq(#eq.rows, 1)
    H.eq(eq.source_paths[1], "sub/c.md")
    local orr = run("TABLE file.name WHERE priority = 5 || priority = 3")
    H.eq(#orr.rows, 2)
  end)

  H.it("supports GROUP BY with rows.* columns, AS aliases and WITHOUT ID", function()
    local res = run('TABLE WITHOUT ID topic AS 主题, rows.file.link AS Title, rows.description AS 说明 FROM "" GROUP BY topic SORT topic DESC')
    H.eq(res.type, "table")
    H.eq(res.headers, { "主题", "Title", "说明" })
    H.eq(#res.rows, 2)
    -- DESC: group B first
    H.eq(res.rows[1][1], "B")
    H.eq(#res.rows[1][2], 1)
    H.eq(res.rows[1][2][1].type, "link")
    H.eq(res.rows[1][2][1].path, "sub/c.md")
    H.eq(res.rows[1][3], { "描述c" })
    H.eq(res.rows[2][1], "A")
    H.eq(#res.rows[2][2], 2)
    H.eq(res.rows[2][3], { "描述a", "描述b" })
    -- group sources point at the representative (first) row
    H.eq(res.source_paths[1], "sub/c.md")
    H.eq(res.source_paths[2], "a.md")
    -- LIST grouping is explicitly unsupported
    local bad = run("LIST\nGROUP BY topic")
    H.eq(bad.type, "error")
    H.ok(bad.text:find("unsupported in nvim-dataview v1: GROUP", 1, true), bad.text)
  end)

  H.it("supports GROUP BY aggregate functions (length/sum/min/max/average)", function()
    local res = run([[TABLE WITHOUT ID
topic AS 主题,
length(rows) AS 数量,
sum(rows.priority) AS 总,
min(rows.priority) AS 小,
max(rows.priority) AS 大,
average(rows.priority) AS 均
FROM "" GROUP BY topic SORT topic ASC]])
    H.eq(res.type, "table")
    H.eq(res.headers, { "主题", "数量", "总", "小", "大", "均" })
    -- group A = a(priority 3) + b(priority 1); group B = c(priority 5)
    H.eq(res.rows[1][1], "A")
    H.eq(res.rows[1][2], 2)
    H.eq(res.rows[1][3], 4)
    H.eq(res.rows[1][4], 1)
    H.eq(res.rows[1][5], 3)
    H.eq(res.rows[1][6], 2)
    H.eq(res.rows[2][1], "B")
    H.eq(res.rows[2][2], 1)
    H.eq(res.rows[2][3], 5)
    H.eq(res.rows[2][4], 5)
    H.eq(res.rows[2][5], 5)
    H.eq(res.rows[2][6], 5)
    -- length on strings; non-numeric sum -> null cell
    local l = run("TABLE length(file.name) AS n")
    H.eq(l.rows[1][1], 1)
    local bad = run('TABLE sum(rows.topic) AS s FROM "" GROUP BY topic')
    H.eq(bad.rows[1][1], vim.NIL, "sum over strings must be null")
    -- min/max over strings
    local sm = run('TABLE min(rows.file.name) AS lo, max(rows.file.name) AS hi FROM "" GROUP BY topic')
    H.eq(sm.rows[1][1], "a")
    H.eq(sm.rows[1][2], "b")
    H.eq(sm.rows[2][1], "c")
    H.eq(sm.rows[2][2], "c")
  end)

  H.it("sorts by multiple keys and honors LIMIT", function()
    local res = run("TABLE file.name SORT status ASC, priority DESC")
    H.eq(#res.rows, 3)
    H.eq(res.rows[1][1], "b") -- "done" before "todo"
    H.eq(res.rows[2][1], "c") -- todo, priority 5
    H.eq(res.rows[3][1], "a") -- todo, priority 3
    local lim = run("TABLE file.name SORT priority DESC LIMIT 2")
    H.eq(#lim.rows, 2)
    H.eq(lim.rows[1][1], "c")
    H.eq(lim.rows[2][1], "a")
    local zero = run("TABLE file.name LIMIT 0")
    H.eq(#zero.rows, 0)
    local over = run("TABLE file.name LIMIT 99")
    H.eq(#over.rows, 3)
  end)

  H.it("LIST defaults to file.link and converts cells", function()
    local res = run("LIST")
    H.eq(res.type, "list")
    H.eq(#res.items, 3)
    H.eq(res.items[1].type, "link")
    H.eq(res.items[1].path, "a.md")
    H.eq(res.items[1].display, "a")
    H.eq(res.source_paths[1], "a.md")
    -- TABLE cells: date marker, link cell, missing value -> vim.NIL
    local t = run("TABLE due, file.link, missing_field")
    H.eq(t.rows[1][1], { type = "date", value = "2026-11-13" })
    H.eq(t.rows[1][2], { type = "link", path = "a.md", display = "a" })
    H.eq(t.rows[1][3], vim.NIL)
    H.eq(t.rows[3][1], vim.NIL) -- c has no due
  end)

  H.it("TABLE WITHOUT HEADINGS yields empty headers", function()
    local res = run("TABLE WITHOUT HEADINGS file.name")
    H.eq(res.headers, {})
    H.eq(#res.rows, 3)
  end)

  H.it("bare TABLE defaults to a single file.link column", function()
    local res = run('TABLE\nFROM ""\nWHERE priority >= 5')
    H.eq(res.type, "table")
    H.eq(res.headers, { "file.link" })
    H.eq(#res.rows, 1)
    H.eq(res.rows[1][1].type, "link")
    H.eq(res.rows[1][1].path, "sub/c.md")
    H.eq(res.source_paths[1], "sub/c.md")
    local noh = run('TABLE WITHOUT HEADINGS\nFROM ""')
    H.eq(noh.headers, {})
    H.ok(#noh.rows >= 1, "rows expected")
  end)

  H.it("returns an error Result for unsupported syntax", function()
    local res = run("TABLE x FLATTEN y")
    H.eq(res.type, "error")
    H.ok(res.text:find("unsupported in nvim-dataview v1: FLATTEN", 1, true), res.text)
  end)

  H.it("handles an empty page set", function()
    local res = query.run("TABLE file.name", { pages = {} })
    H.eq(res.type, "table")
    H.eq(res.headers, { "file.name" })
    H.eq(#res.rows, 0)
    local l = query.run("LIST", { pages = {} })
    H.eq(l.type, "list")
    H.eq(#l.items, 0)
  end)
end)
