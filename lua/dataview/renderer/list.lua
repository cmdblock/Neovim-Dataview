-- List renderer: one entry per line (multi-line cells split), jumpmap from
-- source_paths with link/task cell fallback.
local text = require("dataview.renderer.text")

local M = {}

---@param cell any
---@return string|nil
local function cell_path(cell)
  if type(cell) == "table" and (cell.type == "link" or cell.type == "task") then
    if type(cell.path) == "string" and cell.path ~= "" then
      return cell.path
    end
  end
  return nil
end

--- Render a `list` Result.
---@param res table
---@return RenderedBlock block
function M.render(res)
  local items = res.items or {}
  local sources = res.source_paths or {}
  local lines, jumpmap, hl = {}, {}, {}
  for i, item in ipairs(items) do
    local path = sources[i]
    if path == nil or path == vim.NIL or path == "" then
      path = cell_path(item)
    end
    local disp = text.cell_to_text(item)
    local first = true
    for _, l in ipairs(text.split_lines(disp)) do
      lines[#lines + 1] = l
      if first and type(path) == "string" and path ~= "" then
        jumpmap[#lines] = path
      end
      first = false
    end
  end
  return { lines = lines, jumpmap = jumpmap, hl = hl }
end

return M
