-- Floating result window (开发文档 §9.3 / §9.5): scratch buffer, centered
-- minimal float, last-query state for refresh/toggle and jumpmap storage.
local renderer = require("dataview.renderer")

local M = {}

local state = {
  ---@type integer|nil
  buf = nil,
  ---@type integer|nil
  win = nil,
  ---@type integer|nil
  ns = nil,
  ---@type table<integer, string>
  jumpmap = {},
  ---@type table|nil last Result (for :DataviewToggle reopen)
  last_result = nil,
  ---@type table|nil { bufnr, path, start_row, end_row, engine, lang, code }
  last_meta = nil,
}

---@return boolean
function M.is_open()
  return state.win ~= nil and vim.api.nvim_win_is_valid(state.win)
end

---@return boolean
function M.is_buf_open()
  return state.buf ~= nil and vim.api.nvim_buf_is_valid(state.buf)
end

--- Record the most recent query (source file, block range, engine, code).
---@param meta table
function M.set_last(meta)
  state.last_meta = meta
end

---@return table|nil
function M.get_last()
  return state.last_meta
end

---@return table|nil
function M.get_last_result()
  return state.last_result
end

--- Look up the jump target for a result-buffer line.
---@param bufnr integer
---@param row integer 1-based line number
---@return string|nil path
function M.jumpmap_line(bufnr, row)
  if state.buf == bufnr then
    local p = state.jumpmap[row]
    if p then
      return p
    end
  end
  local ok, jm = pcall(function()
    return vim.b[bufnr].dataview_jumpmap
  end)
  if ok and type(jm) == "table" then
    return jm[tostring(row)]
  end
  return nil
end

--- Persist the jumpmap into `b:dataview_jumpmap` (string keys -> Vim dict).
---@param buf integer
---@param map table<integer, string>
local function persist_jumpmap(buf, map)
  local str_keys = {}
  for k, v in pairs(map) do
    str_keys[tostring(k)] = v
  end
  local ok = pcall(function()
    vim.b[buf].dataview_jumpmap = str_keys
  end)
  return ok
end

---@return integer
local function namespace()
  if not state.ns then
    state.ns = vim.api.nvim_create_namespace("dataview")
  end
  return state.ns
end

---@return integer buf
local function ensure_buf()
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    return state.buf
  end
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  -- markdown filetype so the user's markdown keymaps (e.g. `gd` on a
  -- [[wikilink]]), syntax highlighting and ftplugins work inside the result
  -- window; `b:dataview_result` marks it for the plugin and tests. Set the
  -- filetype BEFORE our keymaps so user FileType keymaps yield on conflicts.
  vim.bo[buf].filetype = "markdown"
  vim.b[buf].dataview_result = true
  state.buf = buf
  require("dataview.ui.keymaps").apply(buf)
  return buf
end

--- Window geometry per 开发文档 §9.3:
--- width = min(max_width, floor(cols * width)), height adaptive and bounded by
--- min(max_height, floor(80% of lines)).
---@param nlines integer content line count
---@return integer width, integer height, integer row, integer col
local function geometry(nlines)
  local wcfg = require("dataview.config").get().window
  local cols = vim.o.columns
  local total = vim.o.lines
  local width = math.floor(cols * (wcfg.width or 0.9))
  if wcfg.max_width then
    width = math.min(width, wcfg.max_width)
  end
  width = math.max(1, math.min(width, cols - 2))
  local cap = math.min(wcfg.max_height or 35, math.floor(total * 0.8))
  local height = math.min(math.max(nlines, 1), cap)
  height = math.max(1, math.min(height, total - 2))
  local row = math.max(0, math.floor((total - (height + 2)) / 2))
  local col = math.max(0, math.floor((cols - (width + 2)) / 2))
  return width, height, row, col
end

--- Write lines + highlights + jumpmap into the scratch buffer.
---@param buf integer
---@param rendered RenderedResult
local function fill(buf, rendered)
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, rendered.lines)
  vim.bo[buf].modifiable = false
  pcall(function()
    vim.bo[buf].modified = false
  end)
  local ns = namespace()
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, h in ipairs(rendered.hl or {}) do
    if h.line >= 1 and h.line <= #rendered.lines then
      pcall(vim.api.nvim_buf_add_highlight, buf, ns, h.group, h.line - 1, 0, -1)
    end
  end
  state.jumpmap = rendered.jumpmap or {}
  persist_jumpmap(buf, state.jumpmap)
end

--- Apply window-local options (开发文档 §9.3).
---@param win integer
local function apply_win_opts(win)
  local wo = vim.wo[win]
  wo.wrap = false
  wo.cursorline = true
  wo.number = false
  wo.relativenumber = false
  wo.signcolumn = "no"
  wo.foldcolumn = "0"
end

--- Show a Result in the floating window (reusing it when already open).
---@param result table protocol.md §4 Result
---@param meta table|nil last-query metadata (see set_last)
---@param opts { enter: boolean }|nil focus the window on first open (default true)
---@return boolean ok
function M.open(result, meta, opts)
  opts = opts or {}
  local rendered = renderer.render(result)
  state.last_result = result
  if meta then
    state.last_meta = meta
  end
  local buf = ensure_buf()
  fill(buf, rendered)

  if M.is_open() then
    M.relocate()
    return true
  end

  local wcfg = require("dataview.config").get().window
  local width, height, row, col = geometry(#rendered.lines)
  local ok, win = pcall(vim.api.nvim_open_win, buf, opts.enter ~= false, {
    relative = "editor",
    style = "minimal",
    border = wcfg.border or "rounded",
    row = row,
    col = col,
    width = width,
    height = height,
  })
  if not ok then
    state.win = nil
    return false
  end
  state.win = win
  apply_win_opts(win)
  return true
end

--- Close the result window (buffer wipes via bufhidden=wipe).
function M.close()
  if M.is_open() then
    pcall(vim.api.nvim_win_close, state.win, true)
  end
  state.win = nil
end

--- Toggle: close when open, otherwise re-open with the last rendered result.
---@return boolean open now open?
function M.toggle()
  if M.is_open() then
    M.close()
    return false
  end
  if state.last_result then
    M.open(state.last_result, state.last_meta, { enter = true })
    return true
  end
  return false
end

--- Recompute geometry after VimResized / content changes.
function M.relocate()
  if not M.is_open() then
    return
  end
  local buf = vim.api.nvim_win_get_buf(state.win)
  local nlines = vim.api.nvim_buf_line_count(buf)
  local wcfg = require("dataview.config").get().window
  local width, height, row, col = geometry(nlines)
  pcall(vim.api.nvim_win_set_config, state.win, {
    relative = "editor",
    style = "minimal",
    border = wcfg.border or "rounded",
    row = row,
    col = col,
    width = width,
    height = height,
  })
end

--- Test helper: drop window state.
function M.reset()
  M.close()
  state.buf = nil
  state.jumpmap = {}
  state.last_result = nil
  state.last_meta = nil
end

return M
