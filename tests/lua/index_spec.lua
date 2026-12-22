-- Index build over a real temp vault: Chinese paths, .obsidian exclusion,
-- frontmatter/tags/links/tasks, cache reuse, mtime invalidation, update(),
-- deletion cleanup.
local H = dofile("tests/harness.lua")
local cache = require("dataview.core.cache")
local config = require("dataview.config")
local index = require("dataview.core.index")

local root = vim.fn.tempname()

---@param rel string vault-relative path
---@param lines string[]
---@return string abs absolute path
local function write_md(rel, lines)
  local abs = root .. "/" .. rel
  vim.fn.mkdir(vim.fn.fnamemodify(abs, ":h"), "p")
  vim.fn.writefile(lines, abs)
  return abs
end

---@param abs string
---@param t integer unix seconds
local function set_mtime(abs, t)
  local _, err = vim.uv.fs_utime(abs, t, t)
  if err then
    error("fs_utime failed for " .. abs .. ": " .. tostring(err))
  end
  local st = vim.uv.fs_stat(abs)
  H.eq(st and st.mtime.sec, t, "mtime not applied for " .. abs)
end

H.describe("core.index (temp vault)", function()
  ---------------------------------------------------------------- fixtures --
  write_md("root.md", {
    "# root",
    "```dataview",
    "TABLE file.name #fencetag",
    "```",
    "#tagroot",
    "- [ ] write tests",
    "- [x] done task",
  })
  write_md("10-Work/math.md", {
    "---",
    "status: todo",
    "priority: 3",
    "due: 2026-11-13",
    "tags: [数学, 学习]",
    "---",
    "#math #insidetask",
    "see [[other-note]] and [link](sub/page.md)",
    "- [ ] math task",
  })
  write_md("10-Work/中文/子.md", { "# 子", "#中文标签" })
  write_md("日记/中文笔记.md", {
    "---",
    "status: done",
    "---",
    "日记正文 #日记tag",
    "- [ ] 日记任务",
  })
  write_md(".obsidian/app.md", { "# hidden" })
  write_md("notes.txt", { "not markdown" })
  write_md("bad.md", { "---", "broken: [unclosed", "---", "body" })

  set_mtime(root .. "/10-Work/math.md", 1700000000)

  config.setup({ vault_root = root })
  index.reset()

  H.it("scans the vault with exclusions and Chinese paths", function()
    local stats = index.build_once()
    H.eq(stats.files, 5)
    H.eq(stats.errors, 0)
    H.eq(stats.parsed, 5)
    -- Chinese directory and file names resolve
    local diary = index.get_page("日记/中文笔记.md")
    H.ok(diary, "expected 日记/中文笔记.md page")
    H.eq(diary.file.folder, "日记")
    H.eq(diary.file.name, "中文笔记")
    local zh = index.get_page("10-Work/中文/子.md")
    H.ok(zh, "expected 10-Work/中文/子.md page")
    H.eq(zh.file.folder, "10-Work/中文")
    H.eq(zh.file.name, "子")
    -- exclusions
    H.eq(index.get_page(".obsidian/app.md"), nil)
    H.eq(index.get_page("notes.txt"), nil)
    -- sorted stable order
    local ids = {}
    for _, p in ipairs(index.get_pages()) do
      ids[#ids + 1] = p.id
    end
    H.eq(#ids, 5)
    H.eq(ids[1], "10-Work/math.md")
    H.eq(ids[5], "日记/中文笔记.md") -- byte order: CJK sorts after ASCII
  end)

  H.it("builds Page fields, tags, links and tasks", function()
    local math_page = index.get_page("10-Work/math.md")
    H.eq(math_page.fields.status, "todo")
    H.eq(math_page.fields.priority, 3)
    H.eq(math_page.fields.due, { type = "date", value = "2026-11-13" })
    -- frontmatter tags first, body tags appended, fences skipped
    H.eq(math_page.file.tags[1], "数学")
    H.eq(math_page.file.tags[2], "学习")
    H.ok(vim.tbl_contains(math_page.file.tags, "math"), "body tag expected")
    H.ok(vim.tbl_contains(math_page.file.tags, "insidetask"), "second body tag expected")
    -- wikilink target + markdown link basename
    H.ok(vim.tbl_contains(math_page.file.links, "other-note"), "wikilink target")
    H.ok(vim.tbl_contains(math_page.file.links, "page"), "markdown link basename")
    H.eq(#math_page.file.tasks, 1)
    H.eq(math_page.file.tasks[1].text, "math task")
    H.eq(math_page.file.tasks[1].completed, false)
    H.eq(math_page.file.tasks[1].line, 9)

    local root_page = index.get_page("root.md")
    H.eq(#root_page.file.tasks, 2)
    H.eq(root_page.file.tasks[1].text, "write tests")
    H.eq(root_page.file.tasks[1].completed, false)
    H.eq(root_page.file.tasks[1].line, 6)
    H.eq(root_page.file.tasks[2].completed, true)
    H.eq(root_page.file.tasks[2].line, 7)
    H.ok(vim.tbl_contains(root_page.file.tags, "tagroot"), "body tag on root.md")
    H.ok(not vim.tbl_contains(root_page.file.tags, "fencetag"), "fence content must be skipped")

    -- Chinese body tag
    local zh = index.get_page("10-Work/中文/子.md")
    H.ok(vim.tbl_contains(zh.file.tags, "中文标签"), "CJK body tag expected")

    -- broken frontmatter -> page still exists, with a warning
    local bad = index.get_page("bad.md")
    H.ok(bad, "bad.md should still be indexed")
    H.eq(bad.fields.status, nil)
    local st = index.stats()
    H.ok(st.warning_count >= 1, "expected at least one warning")
    H.eq(st.warnings[1].path, "bad.md")
  end)

  H.it("reuses cached pages when mtime and size are unchanged", function()
    index.clear() -- keeps the parse cache
    local stats = index.build_once()
    H.eq(stats.parsed, 0)
    H.eq(stats.reused, 5)
    H.eq(cache.count(), 5)
    H.eq(#index.get_pages(), 5)
  end)

  H.it("re-parses only the file whose mtime changed", function()
    write_md("10-Work/math.md", { "---", "status: blocked", "---", "changed body" })
    set_mtime(root .. "/10-Work/math.md", 1700000100)
    index.clear()
    local stats = index.build_once()
    H.eq(stats.parsed, 1)
    H.eq(stats.reused, 4)
    H.eq(index.get_page("10-Work/math.md").fields.status, "blocked")
  end)

  H.it("updates one file incrementally (BufWritePost path)", function()
    write_md("10-Work/math.md", { "---", "status: review", "---", "body v3" })
    set_mtime(root .. "/10-Work/math.md", 1700000200)
    local changed = index.update("10-Work/math.md")
    H.ok(changed, "update() should report a change")
    H.eq(index.get_page("10-Work/math.md").fields.status, "review")
    local entry = cache.get("10-Work/math.md")
    H.ok(entry, "cache entry refreshed by update()")
    H.eq(entry.mtime, 1700000200)
    H.eq(#index.get_pages(), 5)
  end)

  H.it("removes deleted files from the index and cache", function()
    local abs = root .. "/10-Work/math.md"
    local _, err = vim.uv.fs_unlink(abs)
    H.eq(err, nil, "unlink failed: " .. tostring(err))
    local changed = index.update("10-Work/math.md")
    H.ok(changed, "update() on a missing file reports a change")
    H.eq(index.get_page("10-Work/math.md"), nil)
    H.eq(cache.get("10-Work/math.md"), nil)
    for _, p in ipairs(index.get_pages()) do
      H.ok(p.id ~= "10-Work/math.md", "deleted page still in index")
    end
    H.eq(#index.get_pages(), 4)
    -- a fresh build after deletion stays clean
    index.clear()
    local stats = index.build_once()
    H.eq(stats.files, 4)
    H.eq(stats.parsed, 0)
    H.eq(stats.reused, 4)
  end)

  H.it("rebuilds automatically when the vault root changes (multi-vault)", function()
    -- current state: index built for `root` (4 pages after the deletion test)
    H.eq(#index.get_pages(), 4)

    local root2 = vim.fn.tempname()
    vim.fn.mkdir(root2 .. "/B", "p")
    vim.fn.writefile({ "---", "status: todo", "---", "# vault B" }, root2 .. "/B/b.md")

    config.setup({ vault_root = root2 })
    index.ensure() -- must detect the switch and rebuild for root2
    H.eq(#index.get_pages(), 1)
    H.eq(index.get_pages()[1].file.path, "B/b.md")
    H.ok(index.get_page("10-Work/math.md") == nil, "old vault pages must be gone")
    H.eq(cache.count(), 1, "cache must not leak across vaults")

    -- a direct build for the same vault reuses the cache
    local st = index.build_once()
    H.eq(st.reused, 1)
    H.eq(#index.get_pages(), 1)

    -- a save event for the OTHER vault must not pollute this index
    config.setup({ vault_root = root })
    local changed = index.update("日记/中文笔记.md")
    H.eq(changed, false, "update() for a foreign vault must be ignored")
    H.eq(#index.get_pages(), 1)

    -- switching back does not rebuild (still the same vault)
    config.setup({ vault_root = root2 })
    index.ensure()
    H.eq(#index.get_pages(), 1)
    H.eq(index.get_page("B/b.md").fields.status, "todo")

    -- restore the fixture vault for the cleanup test
    config.setup({ vault_root = root })
    index.reset()
    vim.fn.delete(root2, "rf")
  end)

  H.it("frontmatter_only mode reads headers only and skips body scanning", function()
    local root3 = vim.fn.tempname()
    vim.fn.mkdir(root3 .. "/A", "p")
    vim.fn.writefile({
      "---",
      "status: todo",
      "tags: [fm标签]",
      "---",
      "# 正文",
      "#正文标签",
      "链接 [[other]]",
      "- [ ] 任务",
    }, root3 .. "/A/a.md")
    vim.fn.writefile({ "# 没有frontmatter", "#bodytag", "- [ ] t" }, root3 .. "/plain.md")
    -- frontmatter larger than the first read chunk must still parse (escalation)
    local big = { "---" }
    for i = 1, 3000 do
      big[#big + 1] = "k" .. i .. ": v" .. i
    end
    big[#big + 1] = "status: big"
    big[#big + 1] = "---"
    big[#big + 1] = "# 正文"
    vim.fn.writefile(big, root3 .. "/big.md")

    local bad = config.setup({ vault_root = root3, scan = { frontmatter_only = "yes" } })
    H.eq(bad.ok, false, "non-boolean frontmatter_only must be rejected")

    config.setup({ vault_root = root3, scan = { frontmatter_only = true } })
    index.reset()
    local st = index.build_once()
    H.eq(st.files, 3)

    local a = index.get_page("A/a.md")
    H.eq(a.fields.status, "todo")
    H.eq(a.file.tags, { "fm标签" }, "only frontmatter tags; body tag must be skipped")
    H.eq(#a.file.links, 0, "body links not scanned in frontmatter_only mode")
    H.eq(#a.file.tasks, 0, "body tasks not scanned in frontmatter_only mode")

    local bigpage = index.get_page("big.md")
    H.eq(bigpage.fields.status, "big", "frontmatter beyond the first chunk must still parse")
    H.eq(#bigpage.file.tasks, 0)

    local plain = index.get_page("plain.md")
    H.eq(vim.tbl_count(plain.fields), 0, "no frontmatter -> no fields")
    H.eq(#plain.file.tasks, 0)

    -- flipping back to full mode must invalidate the mode-bound cache
    config.setup({ vault_root = root3, scan = { frontmatter_only = false } })
    index.ensure()
    local a2 = index.get_page("A/a.md")
    H.ok(vim.tbl_contains(a2.file.tags, "正文标签"), "full mode must rescan body tags")
    H.eq(#a2.file.tasks, 1)

    config.setup({ vault_root = root })
    index.reset()
    vim.fn.delete(root3, "rf")
  end)

  H.it("cleans up the temp vault", function()
    index.reset()
    config.reset()
    vim.fn.delete(root, "rf")
    H.eq(vim.fn.isdirectory(root), 0, "temp vault not removed")
  end)
end)
