-- Page index: builds protocol.md §3 Page objects for every vault file.
-- Incremental invalidation (mtime/size), single-file reparse, deletion cleanup,
-- a synchronous fast path (build_once) and a batched async rebuild.
local blocks = require("dataview.core.blocks")
local cache = require("dataview.core.cache")
local cfg = require("dataview.config")
local frontmatter = require("dataview.core.frontmatter")
local vault = require("dataview.core/vault")

local M = {}

local state = {
  built = false,
  building = false,
  gen = 0,
  ---@type string|nil vault root this index was built for (nil = never built)
  vault_root = nil,
  ---@type boolean|nil scan.frontmatter_only flag the index was built with
  scan_mode = nil,
  ---@type table<string, table>
  pages = {},
  ---@type string[]
  order = {},
  ---@type { path: string, msg: string }[]
  warnings = {},
  parsed = 0,
}

--- Bytes >= 128 are treated as tag characters (CJK tags).
local TAG_CLASS = "[\128-\255%w_%-/]+"
local TAG_STOP = {
  ["]"] = true,
  [")"] = true,
  ["#"] = true,
  ["["] = true,
  ["("] = true,
  ["="] = true,
  ['"'] = true,
  ["'"] = true,
  [":"] = true,
}

---@param rel string
---@return string
local function normalize_rel(rel)
  return (rel:gsub("\\", "/"))
end

---@param rel string
---@return string folder "" for root files
local function folder_of(rel)
  return rel:match("^(.*)/[^/]+$") or ""
end

---@param rel string
---@return string name file name without extension
local function name_of(rel)
  local base = rel:match("([^/]+)$") or rel
  local stem = base:match("^(.*)%.[^%.]+$")
  return stem or base
end

---@param rel string
---@return string ext extension without dot ("" when none)
local function ext_of(rel)
  return rel:match("%.([^%.\\/]+)$") or ""
end

--- Collect frontmatter `tags` values (array or comma/whitespace-separated string).
---@param value any
---@return string[]
local function frontmatter_tags(value)
  local out = {}
  local function add(raw)
    if type(raw) ~= "string" and type(raw) ~= "number" then
      return
    end
    local tag = tostring(raw):gsub("^#", "")
    if tag ~= "" then
      out[#out + 1] = tag
    end
  end
  if type(value) == "string" then
    for word in value:gmatch("[^,%s]+") do
      add(word)
    end
  elseif type(value) == "table" then
    for _, item in ipairs(value) do
      add(item)
    end
  end
  return out
end

--- Scan body lines (outside fences, after frontmatter) for tags, links, tasks.
---@param lines string[]
---@param body_start integer 1-based first body line
---@return string[] tags
---@return string[] links
---@return { text: string, completed: boolean, line: integer, section: string|nil }[] tasks
local function scan_body(lines, body_start)
  local tags, links, tasks = {}, {}, {}
  local tag_seen, link_seen = {}, {}
  local section = nil
  local ranges = blocks.fence_ranges(lines)
  local ri = 1
  for i = body_start, #lines do
    while ranges[ri] and ranges[ri].finish < i do
      ri = ri + 1
    end
    local r = ranges[ri]
    local fenced = r ~= nil and i >= r.start and i <= r.finish
    if not fenced then
      local line = lines[i]
      local heading = line:match("^%s*(#+%s+.+)$")
      if heading then
        section = heading:match("^%s*(.-)%s*$")
      end
      -- tags
      local j = 1
      while true do
        local s = line:find("#", j, true)
        if not s then
          break
        end
        local tag = line:sub(s + 1):match("^" .. TAG_CLASS)
        local prev = s > 1 and line:sub(s - 1, s - 1) or nil
        local prev_ok = prev == nil
          or prev:match("^%s$") ~= nil
          or (prev:match("^[%p]$") ~= nil and not TAG_STOP[prev])
        if tag and prev_ok then
          if not tag_seen[tag] then
            tag_seen[tag] = true
            tags[#tags + 1] = tag
          end
          j = s + 1 + #tag
        else
          j = s + 1
        end
      end
      -- wikilinks [[target|alias]]
      for target in line:gmatch("%[%[([^%[%]]*)%]%]") do
        local t = target
        local pipe = t:find("|", 1, true)
        if pipe then
          t = t:sub(1, pipe - 1)
        end
        local hash = t:find("#", 1, true)
        if hash then
          t = t:sub(1, hash - 1)
        end
        t = t:match("^%s*(.-)%s*$") or ""
        if t ~= "" and not link_seen[t] then
          link_seen[t] = true
          links[#links + 1] = t
        end
      end
      -- markdown links [text](target)
      for _, target in line:gmatch("%[([^%[%]]*)%]%(([^%(%)]+)%)") do
        local t = target:match("^%s*(.-)%s*$") or ""
        local keep = t ~= ""
          and not t:match("^https?://")
          and not t:match("^mailto:")
          and t:sub(1, 1) ~= "#"
        if keep then
          local hash = t:find("#", 1, true)
          if hash then
            t = t:sub(1, hash - 1)
          end
          local base = t:match("([^/\\]+)$") or t
          base = base:gsub("%.[Mm][Dd]$", "")
          if base ~= "" and not link_seen[base] then
            link_seen[base] = true
            links[#links + 1] = base
          end
        end
      end
      -- tasks - [ ] / - [x]
      local mark, text = line:match("^%s*%-%s+%[([ xX])%]%s*(.*)$")
      if mark then
        text = (text or ""):gsub("%s+$", "")
        tasks[#tasks + 1] = {
          text = text,
          completed = mark ~= " ",
          line = i,
          section = section,
        }
      end
    end
  end
  return tags, links, tasks
end

--- Build a Page from file lines.
---@param lines string[]
---@param rel string|nil vault-relative path (nil/"" for unsaved buffers)
---@param stat { mtime: integer, ctime: integer, size: integer }|nil
---@param body_scan boolean|nil false = skip body tag/link/task scanning
--- (frontmatter_only mode; tags come from frontmatter only)
---@return table page
---@return string[] warnings
local function build_page(lines, rel, stat, body_scan)
  local fields, warns = frontmatter.extract(lines)
  local body_start = 1
  if lines[1] and lines[1]:match("^%-%-%-%s*$") then
    local closed = false
    for i = 2, #lines do
      if lines[i]:match("^%-%-%-%s*$") or lines[i]:match("^%.%.%.%s*$") then
        body_start = i + 1
        closed = true
        break
      end
    end
    if not closed then
      body_start = 2 -- unterminated frontmatter: rest of file treated as body
    end
  end
  local body_tags, links, tasks = {}, {}, {}
  if body_scan ~= false then
    body_tags, links, tasks = scan_body(lines, body_start)
  end

  local tags = {}
  local seen = {}
  for _, t in ipairs(frontmatter_tags(fields.tags)) do
    if not seen[t] then
      seen[t] = true
      tags[#tags + 1] = t
    end
  end
  for _, t in ipairs(body_tags) do
    if not seen[t] then
      seen[t] = true
      tags[#tags + 1] = t
    end
  end

  local path = normalize_rel(rel or "")
  local file = {
    name = path ~= "" and name_of(path) or "",
    path = path,
    folder = path ~= "" and folder_of(path) or "",
    ext = path ~= "" and ext_of(path):lower() or "md",
    size = stat and stat.size or 0,
    ctime = stat and stat.ctime or 0,
    mtime = stat and stat.mtime or 0,
    tags = tags,
    links = links,
    tasks = tasks,
  }
  return { id = path, file = file, fields = fields }, warns
end

--- frontmatter_only mode: read the first 4 KB (fast on cloud/synced storage
--- where the small head chunk is cached); escalate to 64 KB only when the
--- leading `---` block does not close inside the first chunk.
local FRONTMATTER_FIRST_READ = 4096
local FRONTMATTER_MAX_READ = 65536

--- Whether the leading `---` block is closed within `lines` (or absent).
---@param lines string[]
---@return boolean
local function frontmatter_closed(lines)
  if not lines[1] or not lines[1]:match("^%-%-%-%s*$") then
    return true -- no frontmatter opener: nothing to close
  end
  for i = 2, #lines do
    if lines[i]:match("^%-%-%-%s*$") or lines[i]:match("^%.%.%.%s*$") then
      return true
    end
  end
  return false
end

--- Read at most the first `n` bytes of a file (frontmatter_only mode).
---@param abs string
---@param n integer
---@return string|nil data
---@return string|nil err
local function read_prefix(abs, n)
  local fd, open_err = vim.uv.fs_open(abs, "r", 438)
  if not fd then
    return nil, tostring(open_err)
  end
  local data, read_err = vim.uv.fs_read(fd, n, 0)
  vim.uv.fs_close(fd)
  if not data then
    return nil, tostring(read_err)
  end
  return data
end

--- Read + parse one scanned file.
---@param f { rel: string, abs: string, mtime: integer, ctime: integer, size: integer }
---@return table|nil page
---@return string[] warnings
local function parse_entry(f)
  local fm_only = cfg.get().scan.frontmatter_only == true
  local content, err
  if fm_only then
    -- frontmatter-only mode: read the small head chunk instead of the whole
    -- file — a big win on cloud/synced storage where the head is cached but
    -- larger reads hydrate the entire file. Escalate only when the leading
    -- frontmatter block does not close inside the first chunk.
    content, err = read_prefix(f.abs, FRONTMATTER_FIRST_READ)
    if content then
      if not frontmatter_closed(vault.split_lines(content)) then
        content, err = read_prefix(f.abs, FRONTMATTER_MAX_READ)
      end
    end
  else
    content, err = vault.read_file(f.abs)
  end
  if not content then
    return nil, { tostring(err) }
  end
  local lines = vault.split_lines(content)
  local page, warns = build_page(lines, f.rel, f, not fm_only)
  if fm_only and warns then
    for i, w in ipairs(warns) do
      if w:find("unterminated block", 1, true) then
        warns[i] = "frontmatter: exceeds frontmatter_only read limit (64 KB)"
      end
    end
  end
  return page, warns
end

--- Build the full index synchronously (first-run fast path / tests).
---@return { files: integer, parsed: integer, reused: integer, errors: integer } stats
function M.build_once()
  local root = cfg.vault_root()
  local fm_only = cfg.get().scan.frontmatter_only == true
  if state.vault_root ~= nil and (state.vault_root ~= root or state.scan_mode ~= fm_only) then
    -- switched to a different vault or index mode: the parse cache is keyed
    -- by relative path only, so it must not leak across vaults/modes
    cache.clear()
    state.parsed = 0
  end
  local files = vault.scan()
  local pages, order, warnings = {}, {}, {}
  local stats = { files = #files, parsed = 0, reused = 0, errors = 0 }
  for _, f in ipairs(files) do
    local page = nil
    local entry = cache.get(f.rel)
    if entry and entry.mtime == f.mtime and entry.size == f.size then
      page = entry.page
      stats.reused = stats.reused + 1
      for _, w in ipairs(entry.warnings or {}) do
        warnings[#warnings + 1] = { path = f.rel, msg = w }
      end
    else
      local warns
      page, warns = parse_entry(f)
      if page then
        stats.parsed = stats.parsed + 1
        state.parsed = state.parsed + 1
        cache.set(f.rel, f.mtime, f.size, page, warns)
      else
        stats.errors = stats.errors + 1
      end
      for _, w in ipairs(warns or {}) do
        warnings[#warnings + 1] = { path = f.rel, msg = w }
      end
    end
    if page then
      pages[f.rel] = page
      order[#order + 1] = f.rel
    end
  end
  state.pages = pages
  state.order = order
  state.warnings = warnings
  state.built = true
  state.building = false
  state.vault_root = root
  state.scan_mode = fm_only
  return stats
end

--- Ensure the index exists for the ACTIVE vault (synchronous fast path on
--- first use). Switching vaults (multi-vault setups) transparently rebuilds.
---@return table
function M.ensure()
  local fm_only = cfg.get().scan.frontmatter_only == true
  if (state.built or state.building)
    and cfg.vault_root() == state.vault_root
    and state.scan_mode == fm_only then
    return M
  end
  M.build_once()
  return M
end

--- Batched asynchronous rebuild (~50 files per batch, never blocks the loop).
---@param cb fun(stats: table)|nil called on completion (may be on next tick)
function M.rebuild(cb)
  M.clear()
  cache.clear() -- :DataviewReindex explicitly drops the cache
  state.vault_root = cfg.vault_root()
  state.scan_mode = cfg.get().scan.frontmatter_only == true
  local gen = state.gen
  state.building = true
  local files = vault.scan()
  local i = 1
  local BATCH = 50
  local stats = { files = #files, parsed = 0, reused = 0, errors = 0 }
  local function step()
    if state.gen ~= gen or not state.building then
      return
    end
    local n = 0
    while i <= #files and n < BATCH do
      local f = files[i]
      i = i + 1
      n = n + 1
      local entry = cache.get(f.rel)
      local page
      if entry and entry.mtime == f.mtime and entry.size == f.size then
        page = entry.page
        stats.reused = stats.reused + 1
      else
        local warns
        page, warns = parse_entry(f)
        if page then
          stats.parsed = stats.parsed + 1
          state.parsed = state.parsed + 1
          cache.set(f.rel, f.mtime, f.size, page, warns)
        else
          stats.errors = stats.errors + 1
        end
        for _, w in ipairs(warns or {}) do
          state.warnings[#state.warnings + 1] = { path = f.rel, msg = w }
        end
      end
      if page then
        state.pages[f.rel] = page
        state.order[#state.order + 1] = f.rel
      end
    end
    if i <= #files then
      vim.defer_fn(step, 0)
    else
      state.building = false
      state.built = true
      table.sort(state.order)
      if cb then
        cb(stats)
      end
    end
  end
  vim.schedule(step)
end

--- All pages in stable (path-sorted) order.
---@return table[]
function M.get_pages()
  local out = {}
  for _, p in ipairs(state.order) do
    local page = state.pages[p]
    if page then
      out[#out + 1] = page
    end
  end
  return out
end

---@param path string vault-relative path
---@return table|nil page
function M.get_page(path)
  return state.pages[normalize_rel(path)]
end

--- Incrementally invalidate + reparse one file (BufWritePost / mtime change).
--- Removes the page when the file disappeared.
---@param path string vault-relative path
---@return boolean changed
function M.update(path)
  if not state.built then
    return false
  end
  if cfg.vault_root() ~= state.vault_root
    or (cfg.get().scan.frontmatter_only == true) ~= state.scan_mode then
    -- the file belongs to a different vault or index mode than the current
    -- index; the next ensure()/build_once() will rebuild for the active one
    return false
  end
  path = normalize_rel(path)
  local root = cfg.vault_root()
  local abs = root .. "/" .. path
  local st = vim.uv.fs_stat(abs)
  if not st then
    M.remove_file(path)
    return true
  end
  local f = {
    rel = path,
    abs = abs,
    mtime = st.mtime.sec,
    ctime = (st.birthtime and st.birthtime.sec or st.ctime.sec),
    size = st.size,
  }
  local page, warns = parse_entry(f)
  -- replace warnings for this path
  local kept = {}
  for _, w in ipairs(state.warnings) do
    if w.path ~= path then
      kept[#kept + 1] = w
    end
  end
  state.warnings = kept
  for _, w in ipairs(warns) do
    state.warnings[#state.warnings + 1] = { path = path, msg = w }
  end
  if page then
    state.pages[path] = page
    cache.set(path, f.mtime, f.size, page, warns)
    state.parsed = state.parsed + 1
    local found = false
    for _, p in ipairs(state.order) do
      if p == path then
        found = true
        break
      end
    end
    if not found then
      state.order[#state.order + 1] = path
      table.sort(state.order)
    end
    return true
  end
  M.remove_file(path)
  return true
end

--- Drop a deleted file from the index and cache.
---@param path string
function M.remove_file(path)
  path = normalize_rel(path)
  state.pages[path] = nil
  cache.remove(path)
  local order = {}
  for _, p in ipairs(state.order) do
    if p ~= path then
      order[#order + 1] = p
    end
  end
  state.order = order
  local warns = {}
  for _, w in ipairs(state.warnings) do
    if w.path ~= path then
      warns[#warns + 1] = w
    end
  end
  state.warnings = warns
end

--- Build a Page from raw lines (unsaved/current buffer).
---@param lines string[]
---@param rel_or_nil string|nil vault-relative path when known
---@return table page
---@return string[] warnings
function M.page_from_lines(lines, rel_or_nil)
  local stat = nil
  local rel = normalize_rel(rel_or_nil or "")
  if rel ~= "" then
    local st = vim.uv.fs_stat(cfg.vault_root() .. "/" .. rel)
    if st then
      stat = {
        mtime = st.mtime.sec,
        ctime = (st.birthtime and st.birthtime.sec or st.ctime.sec),
        size = st.size,
      }
    end
  end
  return build_page(lines, rel, stat)
end

--- Is `abs` path inside the current vault root, returning the relative path?
---@param abs string
---@return string|nil rel
function M.rel_of(abs)
  if not abs or abs == "" then
    return nil
  end
  local root = cfg.vault_root()
  local norm = abs:gsub("\\", "/")
  if not vault.within(root, norm) then
    return nil
  end
  return norm:sub(#root + 2)
end

--- Drop all index state (keeps the parse cache for incremental reuse).
function M.clear()
  state.pages = {}
  state.order = {}
  state.warnings = {}
  state.built = false
  state.building = false
  state.gen = state.gen + 1
end

--- Full reset including cache and counters (tests).
function M.reset()
  M.clear()
  cache.clear()
  state.parsed = 0
  state.vault_root = nil
  state.scan_mode = nil
end

---@return { built: boolean, building: boolean, files: integer, parsed: integer, warnings: { path: string, msg: string }[], cache: table }
function M.stats()
  local warns = {}
  for i = 1, math.min(#state.warnings, 50) do
    warns[i] = state.warnings[i]
  end
  return {
    built = state.built,
    building = state.building,
    files = #state.order,
    parsed = state.parsed,
    warnings = warns,
    warning_count = #state.warnings,
    cache = cache.stats(),
  }
end

return M
