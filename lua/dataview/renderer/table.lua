-- Table renderer: `─ │` box, strdisplaywidth column alignment (CJK double
-- width), header highlight, jumpmap per data row (source_paths first, then
-- first link/task cell fallback).
local text = require("dataview.renderer.text")

local M = {}

--- Resolve the jump target for a data row.
---@param row any[] raw cells
---@param source any source_paths entry (may be vim.NIL / nil)
---@return string|nil path
local function jump_target(row, source)
  if source ~= nil and source ~= vim.NIL and type(source) == "string" and source ~= "" then
    return source
  end
  for _, cell in ipairs(row or {}) do
    if type(cell) == "table" and (cell.type == "link" or cell.type == "task") then
      if type(cell.path) == "string" and cell.path ~= "" then
        return cell.path
      end
    end
  end
  return nil
end

--- Pad `s` to display width `w`.
---@param s string
---@param w integer
---@return string
local function pad(s, w)
  local dw = vim.fn.strdisplaywidth(s)
  if dw >= w then
    return s
  end
  return s .. string.rep(" ", w - dw)
end

--- Render a `table` Result.
---@param res table
---@return RenderedBlock block
function M.render(res)
  local headers = res.headers or {}
  local rows = res.rows or {}
  local sources = res.source_paths or {}

  local ncols = #headers
  for _, row in ipairs(rows) do
    if #row > ncols then
      ncols = #row
    end
  end

  local cells = {}
  local widths = {}
  for r, row in ipairs(rows) do
    cells[r] = {}
    for c = 1, ncols do
      local disp = text.first_line(text.cell_to_text(row[c]))
      cells[r][c] = disp
      local w = vim.fn.strdisplaywidth(disp)
      if not widths[c] or w > widths[c] then
        widths[c] = w
      end
    end
  end
  local hcells = {}
  for c = 1, ncols do
    local disp = headers[c]
    if type(disp) ~= "string" then
      disp = ""
    end
    hcells[c] = disp
    local w = vim.fn.strdisplaywidth(disp)
    if not widths[c] or w > widths[c] then
      widths[c] = w
    end
  end

  local has_header = #headers > 0
  local total = 0
  for c = 1, ncols do
    total = total + widths[c]
  end
  if ncols > 0 then
    total = total + 3 * (ncols - 1)
  end

  local lines, jumpmap, hl = {}, {}, {}
  local function push(line, group)
    lines[#lines + 1] = line
    if group then
      hl[#hl + 1] = { line = #lines, group = group }
    end
  end
  local function row_text(vals)
    local parts = {}
    for c = 1, ncols do
      parts[c] = pad(vals[c] or "", widths[c] or 0)
    end
    return table.concat(parts, " │ ")
  end
  local function rule(sep)
    local parts = {}
    for c = 1, ncols do
      parts[c] = string.rep("─", widths[c] or 0)
    end
    return table.concat(parts, sep)
  end

  if ncols == 0 then
    return text.empty()
  end

  push(rule("───"), "DataviewDelimiter")
  if has_header then
    push(row_text(hcells), "DataviewTableHeader")
    push(rule("─┼─"), "DataviewDelimiter")
  end
  for r, row in ipairs(rows) do
    push(row_text(cells[r]))
    local path = jump_target(row, sources[r])
    if path then
      jumpmap[#lines] = path
    end
  end
  push(rule("───"), "DataviewDelimiter")

  return { lines = lines, jumpmap = jumpmap, hl = hl }
end

return M
