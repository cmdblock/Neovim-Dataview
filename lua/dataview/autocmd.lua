-- Autocommands: incremental index invalidation on save (+ debounced
-- auto-refresh when the result window watches that file), light BufEnter
-- refresh, window reposition on resize, runtime shutdown on exit.
local M = {}

---@type any|nil debounced auto-refresh timer
local refresh_timer = nil

local function cancel_timer()
  if refresh_timer then
    pcall(function()
      refresh_timer:stop()
      refresh_timer:close()
    end)
    refresh_timer = nil
  end
end

---@param bufnr integer
---@return string|nil rel vault-relative path of the buffer file
local function rel_of_buf(bufnr)
  local name = vim.api.nvim_buf_get_name(bufnr)
  if name == "" then
    return nil
  end
  return require("dataview.core.index").rel_of(name)
end

---@param bufnr integer
---@return boolean
local function is_markdown_buf(bufnr)
  if vim.bo[bufnr].filetype == "markdown" then
    return true
  end
  local name = vim.api.nvim_buf_get_name(bufnr)
  return name:lower():match("%.md$") ~= nil
end

--- Debounced refresh of the last query when auto_refresh is on and the
--- result window's source file matches `bufnr`.
---@param bufnr integer
---@param delay integer milliseconds
local function maybe_refresh(bufnr, delay)
  local cfg = require("dataview.config").get()
  if not cfg.auto_refresh then
    return
  end
  local window = require("dataview.ui.window")
  if not window.is_open() then
    return
  end
  local last = window.get_last()
  if not last then
    return
  end
  local rel = rel_of_buf(bufnr)
  local same = last.bufnr == bufnr or (rel ~= nil and rel == last.path)
  if not same then
    return
  end
  cancel_timer()
  refresh_timer = vim.defer_fn(function()
    refresh_timer = nil
    require("dataview").refresh()
  end, delay)
end

--- Register the Dataview augroup (idempotent).
function M.setup()
  local group = vim.api.nvim_create_augroup("Dataview", { clear = true })

  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    pattern = "*.md",
    desc = "dataview: incremental index invalidation + debounced auto-refresh",
    callback = function(ev)
      local rel = rel_of_buf(ev.buf)
      if rel then
        require("dataview.core.index").update(rel)
      end
      maybe_refresh(ev.buf, 500)
    end,
  })

  vim.api.nvim_create_autocmd("BufEnter", {
    group = group,
    pattern = "*",
    desc = "dataview: light auto-refresh check",
    callback = function(ev)
      local cfg = require("dataview.config").get()
      if not cfg.auto_refresh then
        return
      end
      if not is_markdown_buf(ev.buf) then
        return
      end
      maybe_refresh(ev.buf, 500)
    end,
  })

  vim.api.nvim_create_autocmd("VimResized", {
    group = group,
    desc = "dataview: reposition result window",
    callback = function()
      require("dataview.ui.window").relocate()
    end,
  })

  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    desc = "dataview: shut down node runtime",
    callback = function()
      cancel_timer()
      pcall(function()
        require("dataview.node.runtime").shutdown()
      end)
    end,
  })
end

--- Test helper: drop the pending refresh timer.
function M.reset()
  cancel_timer()
end

return M
