-- Configuration defaults, deep-merge, validation and vault_root resolution.
local M = {}

---@class DataviewWindowConfig
---@field border string|table
---@field position string
---@field width number
---@field height number
---@field max_width integer
---@field max_height integer

---@class DataviewScanConfig
---@field exclude string[]
---@field extensions string[]
---@field frontmatter_only boolean only read the file header (≤64 KB) and skip body tag/link/task scanning (for slow/cloud-synced storage)

---@class DataviewConfig
---@field vault_root string|nil absolute vault root (auto-detected when nil)
---@field engines { dql: {enabled: boolean}, dataviewjs: {enabled: boolean, node_path: string, timeout: integer, max_output_size: integer} }
---@field window DataviewWindowConfig
---@field scan DataviewScanConfig
---@field cache { enabled: boolean, persistent: boolean }
---@field auto_refresh boolean
---@field keymaps { close: string, refresh: string, open_file: string }

local state = {
  ---@type DataviewConfig|nil
  merged = nil,
  ---@type string|nil
  resolved_root = nil,
  ---@type integer|nil
  resolved_from_buf = nil,
}

--- Default configuration (开发文档 §10.2).
---@return DataviewConfig
function M.defaults()
  return {
    vault_root = nil,
    engines = {
      dql = { enabled = true },
      dataviewjs = {
        enabled = true,
        node_path = "node",
        timeout = 5000,
        max_output_size = 1024 * 1024,
      },
    },
    window = {
      border = "rounded",
      position = "center",
      width = 0.9,
      height = 0.8,
      max_width = 120,
      max_height = 35,
    },
    scan = {
      exclude = { ".obsidian", ".git", ".trash" },
      extensions = { ".md" },
      frontmatter_only = false,
    },
    cache = {
      enabled = true,
      persistent = false,
    },
    auto_refresh = false,
    keymaps = {
      close = "q",
      refresh = "r",
      open_file = "<CR>",
    },
  }
end

--- Deep-merge `override` into a copy of `base`.
---@param base table
---@param override table|nil
---@return table
local function deep_merge(base, override)
  if type(override) ~= "table" then
    return vim.deepcopy(base)
  end
  local out = vim.deepcopy(base)
  for k, v in pairs(override) do
    if type(v) == "table" and type(out[k]) == "table" and not vim.islist(v) then
      out[k] = deep_merge(out[k], v)
    else
      out[k] = vim.deepcopy(v)
    end
  end
  return out
end

--- Validate a user configuration table.
---@param opts table
---@return string|nil err
local function validate(opts)
  local function bad(path, expected)
    return "dataview: config." .. path .. " must be " .. expected
  end
  if opts == nil then
    return nil
  end
  if type(opts) ~= "table" then
    return bad("<root>", "a table")
  end
  if opts.vault_root ~= nil and type(opts.vault_root) ~= "string" then
    return bad("vault_root", "a string or nil")
  end
  if opts.engines ~= nil then
    local e = opts.engines
    if type(e) ~= "table" then
      return bad("engines", "a table")
    end
    if e.dql ~= nil then
      if type(e.dql) ~= "table" or type(e.dql.enabled) ~= "boolean" then
        return bad("engines.dql.enabled", "a boolean")
      end
    end
    if e.dataviewjs ~= nil then
      local d = e.dataviewjs
      if type(d) ~= "table" then
        return bad("engines.dataviewjs", "a table")
      end
      if d.enabled ~= nil and type(d.enabled) ~= "boolean" then
        return bad("engines.dataviewjs.enabled", "a boolean")
      end
      if d.node_path ~= nil and (type(d.node_path) ~= "string" or d.node_path == "") then
        return bad("engines.dataviewjs.node_path", "a non-empty string")
      end
      if d.timeout ~= nil and (type(d.timeout) ~= "number" or d.timeout <= 0) then
        return bad("engines.dataviewjs.timeout", "a positive number")
      end
      if d.max_output_size ~= nil and (type(d.max_output_size) ~= "number" or d.max_output_size <= 0) then
        return bad("engines.dataviewjs.max_output_size", "a positive number")
      end
    end
  end
  if opts.window ~= nil then
    local w = opts.window
    if type(w) ~= "table" then
      return bad("window", "a table")
    end
    for _, key in ipairs({ "width", "height" }) do
      if w[key] ~= nil and (type(w[key]) ~= "number" or w[key] <= 0) then
        return bad("window." .. key, "a positive number")
      end
    end
    for _, key in ipairs({ "max_width", "max_height" }) do
      if w[key] ~= nil and (type(w[key]) ~= "number" or w[key] < 1) then
        return bad("window." .. key, "a number >= 1")
      end
    end
    if w.border ~= nil and type(w.border) ~= "string" and type(w.border) ~= "table" then
      return bad("window.border", "a string or list")
    end
    if w.position ~= nil and type(w.position) ~= "string" then
      return bad("window.position", "a string")
    end
  end
  if opts.scan ~= nil then
    local s = opts.scan
    if type(s) ~= "table" then
      return bad("scan", "a table")
    end
    for _, key in ipairs({ "exclude", "extensions" }) do
      local v = s[key]
      if v ~= nil then
        if type(v) ~= "table" then
          return bad("scan." .. key, "a list of strings")
        end
        for i, item in ipairs(v) do
          if type(item) ~= "string" then
            return bad("scan." .. key .. "[" .. i .. "]", "a string")
          end
        end
      end
    end
    if s.frontmatter_only ~= nil and type(s.frontmatter_only) ~= "boolean" then
      return bad("scan.frontmatter_only", "a boolean")
    end
  end
  if opts.cache ~= nil then
    local c = opts.cache
    if type(c) ~= "table" then
      return bad("cache", "a table")
    end
    for _, key in ipairs({ "enabled", "persistent" }) do
      if c[key] ~= nil and type(c[key]) ~= "boolean" then
        return bad("cache." .. key, "a boolean")
      end
    end
  end
  if opts.auto_refresh ~= nil and type(opts.auto_refresh) ~= "boolean" then
    return bad("auto_refresh", "a boolean")
  end
  if opts.keymaps ~= nil then
    if type(opts.keymaps) ~= "table" then
      return bad("keymaps", "a table")
    end
    for k, v in pairs(opts.keymaps) do
      if type(k) ~= "string" or type(v) ~= "string" then
        return bad("keymaps", "a map of string -> string")
      end
    end
  end
  return nil
end

--- Apply user options (deep-merged over defaults) with validation.
--- The resolved vault_root cache is invalidated when the root config changes.
---@param opts table|nil
---@return { ok: boolean, err: string|nil } result
function M.setup(opts)
  local err = validate(opts)
  if err then
    return { ok = false, err = err }
  end
  state.merged = deep_merge(M.defaults(), opts or {})
  state.resolved_root = nil
  state.resolved_from_buf = nil
  return { ok = true, err = nil }
end

--- Current merged configuration (defaults if setup() was never called).
--- Treat the returned table as read-only.
---@return DataviewConfig
function M.get()
  if not state.merged then
    state.merged = M.defaults()
  end
  return state.merged
end

--- Normalize a path to an absolute, forward-slash path without a trailing slash.
---@param path string
---@return string
function M.normalize(path)
  local abs = vim.fn.fnamemodify(path, ":p")
  abs = abs:gsub("\\", "/")
  abs = abs:gsub("/+", "/")
  -- keep a single trailing slash only for filesystem roots like "C:/"
  if #abs > 1 and abs:sub(-1) == "/" and not abs:match("^%a:/$") then
    abs = abs:sub(1, -2)
  end
  return abs
end

--- Walk upward from `start_dir` looking for a `.obsidian` directory.
---@param start_dir string|nil
---@return string|nil root absolute normalized root
function M.find_obsidian_root(start_dir)
  local dir = start_dir
  if not dir or dir == "" then
    return nil
  end
  dir = M.normalize(dir)
  while true do
    if vim.fn.isdirectory(dir .. "/.obsidian") == 1 then
      return dir
    end
    local parent = M.normalize(vim.fn.fnamemodify(dir, ":h"))
    if parent == dir then
      return nil
    end
    dir = parent
  end
end

--- Resolve the effective vault root: config value -> nearest `.obsidian`
--- above the current file -> `getcwd()`. Auto-detected roots are cached per
--- source buffer.
---@return string root absolute, forward slashes
function M.vault_root()
  local cfg = M.get()
  if type(cfg.vault_root) == "string" and cfg.vault_root ~= "" then
    state.resolved_root = M.normalize(cfg.vault_root)
    state.resolved_from_buf = nil
    return state.resolved_root
  end
  local bufnr = vim.api.nvim_get_current_buf()
  if state.resolved_root and state.resolved_from_buf == bufnr then
    return state.resolved_root
  end
  local buf_path = vim.api.nvim_buf_get_name(0)
  local root
  if buf_path ~= "" then
    root = M.find_obsidian_root(vim.fn.fnamemodify(buf_path, ":p:h"))
  end
  root = root or M.normalize(vim.fn.getcwd())
  state.resolved_root = root
  state.resolved_from_buf = bufnr
  return root
end

--- Forget cached configuration (tests / reindex).
function M.reset()
  state.merged = nil
  state.resolved_root = nil
  state.resolved_from_buf = nil
end

return M
