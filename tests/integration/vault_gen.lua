-- Integration fixture helpers: UTF-8-safe vault generation via libuv (Windows-safe).
local M = {}

--- Create a fresh temp directory (caller removes with M.rmrf).
---@param tag string
---@return string dir absolute, forward slashes
function M.mktemp(tag)
  local base = vim.fn.fnamemodify(vim.fn.tempname(), ":h"):gsub("\\", "/")
  local dir = string.format("%s/dv-it-%s-%d-%d", base, tag, vim.uv.now(), math.random(100000, 999999))
  vim.fn.mkdir(dir, "p")
  return dir
end

---@param dir string
function M.rmrf(dir)
  vim.fn.delete(dir, "rf")
end

--- Write a utf-8 text file, creating parents. Uses libuv so Chinese paths work
--- on Windows regardless of ACP.
---@param path string absolute, forward slashes
---@param text string
function M.write(path, text)
  local parent = vim.fn.fnamemodify(path, ":h")
  if vim.fn.isdirectory(parent) == 0 then
    vim.fn.mkdir(parent, "p")
  end
  local fd = vim.uv.fs_open(path, "w", tonumber("644", 8))
  assert(fd, "fs_open failed: " .. path)
  local off = 0
  local data = text
  while off < #data do
    local n = vim.uv.fs_write(fd, data:sub(off + 1), off)
    assert(n, "fs_write failed: " .. path)
    off = off + n
  end
  vim.uv.fs_close(fd)
end

--- Standard small fixture vault (Tests A-D).
--- @return string dir
function M.small_vault()
  local dir = M.mktemp("vault")
  M.write(dir .. "/10-Work/index.md", [[---
title: 工作索引
---
# 工作

```dataview
TABLE file.name, status, priority
FROM "10-Work"
WHERE status = "todo"
SORT priority DESC
LIMIT 10
```

```dataviewjs
dv.table(
  ["文件名", "状态"],
  dv.pages('"10-Work"')
    .where((p) => p.status === "todo")
    .map((p) => [p.file.name, p.status]),
);
```

```dataviewjs
dv.header(2, "学习任务");
dv.list(dv.pages('"20-Study"').map((p) => p.file.name).array());
```

```dataviewjs
throw new Error("Test Error");
```

```dataviewjs
dv.list(dv.pages('"10-Work"').map((p) => p.file.name).array());

dv.paragraph("混合段落第二块");
```
]])
  M.write(dir .. "/10-Work/数学.md", [==[---
status: todo
priority: 5
due: 2026-11-20
tags: [数学, 学习]
---
# 数学笔记 #几何

- [ ] 做习题
- [x] 复习公式

链接到 [[index]]
]==])
  M.write(dir .. "/10-Work/english.md", [[---
status: done
priority: 2
---
# English notes

- [x] finish reading
]])
  M.write(dir .. "/20-Study/reading.md", [[---
status: todo
priority: 3
---
# 阅读 #待办

- [ ] 第三章
]])
  M.write(dir .. "/.obsidian/workspace.json", "{}")
  M.write(dir .. "/not-markdown.txt", "ignored")
  return dir
end

--- Large vault for Test E: n files, Chinese folders/names interleaved.
---@param n integer
---@return string dir
function M.large_vault(n)
  local dir = M.mktemp("large")
  local groups = math.max(1, math.floor(n / 10))
  for i = 1, n do
    local g = math.floor((i - 1) / 10) + 1
    local name = (i % 4 == 0) and ("笔记" .. i) or ("note" .. i)
    local folder = (i % 3 == 0) and ("10-工作/组" .. g) or (i % 3 == 1 and "10-Work/g" .. g or "20-Study/g" .. g)
    local status = (i % 2 == 0) and "done" or "todo"
    local priority = i % 7
    local d = 10 + (i % 18)
    M.write(dir .. "/" .. folder .. "/" .. name .. ".md", string.format(
      "---\nstatus: %s\npriority: %d\ndue: 2026-%02d-15\ntags: [%s, 批量]\n---\n# %s #%s\n\n- [ ] 任务%d\n- [x] 完成%d\n",
      status, priority, d, (i % 5 == 0) and "重点" or "普通", name, (i % 2 == 0) and "复习" or "新学", i, i))
  end
  return dir
end

--- Current dataview float window + buffer, or nils.
---@return integer|nil win, integer|nil buf
function M.result_win()
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local ok, cfg = pcall(vim.api.nvim_win_get_config, w)
    if ok and cfg.relative ~= "" then
      local buf = vim.api.nvim_win_get_buf(w)
      if vim.b[buf].dataview_result == true then
        return w, buf
      end
    end
  end
  return nil, nil
end

---@param buf integer
---@return string[]
function M.lines(buf)
  return vim.api.nvim_buf_get_lines(buf, 0, -1, false)
end

---@param buf integer
---@param pat string lua pattern
---@return boolean
function M.has(buf, pat)
  for _, l in ipairs(M.lines(buf)) do
    if l:find(pat) then
      return true
    end
  end
  return false
end

--- Open file, park cursor on the nth fenced block (1-based) whose info string
--- matches `lang`, and run :Dataview. Returns original win for restoration.
---@param file string absolute path
---@param lang string "dataview"|"dataviewjs"
---@param which? integer nth block with that lang (default 1)
---@return integer orig_win, integer row
function M.run_block(file, lang, which)
  which = which or 1
  vim.cmd("edit " .. vim.fn.fnameescape(file))
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local seen, start = 0, nil
  for i, l in ipairs(lines) do
    if l:match("^%s*```" .. lang .. "$") then
      seen = seen + 1
      if seen == which then
        start = i
        break
      end
    end
  end
  assert(start, "no ```" .. lang .. " block #" .. which .. " in " .. file)
  vim.api.nvim_win_set_cursor(0, { start + 1, 0 })
  local orig = vim.fn.win_findbuf(buf)[1]
  vim.cmd("Dataview")
  return orig
end

--- Poll until predicate true (drains lua events).
---@param fn fun():boolean
---@param ms? integer
function M.wait_for(fn, ms)
  local ok = vim.wait(ms or 25000, fn, 50)
  assert(ok, "timed out waiting for condition")
  return ok
end

return M
