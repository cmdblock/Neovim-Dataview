-- Buffer-local keymaps for the result window (开发文档 §9.4):
-- q/Esc close, r refresh, gg/G top/bottom, <CR> jump via jumpmap.
local M = {}

--- Open the file mapped to the current cursor line.
--- Prefers an existing window/buffer showing the file, else :edit.
--- Missing files echom a warning; unmapped lines do nothing.
---@param bufnr integer result buffer
function M.open_file_at_cursor(bufnr)
  local win = vim.api.nvim_get_current_win()
  local row = vim.api.nvim_win_get_cursor(win)[1]
  local window = require("dataview.ui.window")
  local path = window.jumpmap_line(bufnr, row)
  if not path then
    return
  end
  local cfg = require("dataview.config")
  local abs
  if path:match("^%a:[/\\]") or path:sub(1, 1) == "/" then
    abs = path
  else
    abs = cfg.vault_root() .. "/" .. path
  end
  abs = abs:gsub("\\", "/")
  if vim.fn.filereadable(abs) == 0 then
    vim.api.nvim_echo({ { "nvim-dataview: file not found: " .. path, "WarningMsg" } }, true, {})
    return
  end
  -- prefer a window already displaying the file
  local target
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if w ~= win then
      local wbuf = vim.api.nvim_win_get_buf(w)
      local name = vim.api.nvim_buf_get_name(wbuf):gsub("\\", "/")
      if name ~= "" and (name == abs or name:lower() == abs:lower()) then
        target = w
        break
      end
    end
  end
  if target then
    vim.api.nvim_set_current_win(target)
    return
  end
  -- reuse an existing (hidden) buffer if any
  local existing = vim.fn.bufnr(abs)
  if existing ~= -1 and vim.api.nvim_buf_is_valid(existing) then
    local shown
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_get_buf(w) == existing then
        shown = w
        break
      end
    end
    if shown then
      vim.api.nvim_set_current_win(shown)
    else
      -- leave the float: edit in a normal editor window
      local editor = nil
      for _, w in ipairs(vim.api.nvim_list_wins()) do
        if w ~= win and vim.api.nvim_win_get_config(w).relative == "" then
          editor = w
          break
        end
      end
      if editor then
        vim.api.nvim_set_current_win(editor)
      end
      vim.api.nvim_set_current_buf(existing)
    end
    return
  end
  -- open in a normal window so the result float stays visible
  local editor = nil
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if w ~= win and vim.api.nvim_win_get_config(w).relative == "" then
      editor = w
      break
    end
  end
  if editor then
    vim.api.nvim_set_current_win(editor)
  else
    require("dataview.ui.window").close()
  end
  vim.cmd("edit " .. vim.fn.fnameescape(abs))
end

--- Apply buffer-local, nowait keymaps to the result buffer.
---@param bufnr integer
function M.apply(bufnr)
  local cfg = require("dataview.config").get()
  local km = cfg.keymaps or {}
  local opts = { buffer = bufnr, nowait = true, silent = true, noremap = true, desc = "dataview" }

  vim.keymap.set("n", km.close or "q", function()
    require("dataview").close()
  end, opts)
  vim.keymap.set("n", "<Esc>", function()
    require("dataview").close()
  end, opts)
  vim.keymap.set("n", km.refresh or "r", function()
    require("dataview").refresh()
  end, opts)
  vim.keymap.set("n", "gg", function()
    vim.api.nvim_win_set_cursor(0, { 1, 0 })
  end, opts)
  vim.keymap.set("n", "G", function()
    local last = vim.api.nvim_buf_line_count(bufnr)
    vim.api.nvim_win_set_cursor(0, { math.max(1, last), 0 })
  end, opts)
  vim.keymap.set("n", km.open_file or "<CR>", function()
    M.open_file_at_cursor(bufnr)
  end, opts)
end

return M
