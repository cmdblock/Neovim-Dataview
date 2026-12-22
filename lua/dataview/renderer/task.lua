-- Task renderer: `[x]` / `[ ]` prefix, per-line highlight, jumpmap to task path.
local text = require("dataview.renderer.text")

local M = {}

--- Render a `task` Result.
---@param res table
---@return RenderedBlock block
function M.render(res)
  local items = res.items or {}
  local lines, jumpmap, hl = {}, {}, {}
  for _, item in ipairs(items) do
    local body = tostring(item.text or ""):gsub("%s*[\r\n]+%s*", " ")
    lines[#lines + 1] = (item.completed and "[x] " or "[ ] ") .. body
    hl[#hl + 1] = {
      line = #lines,
      group = item.completed and "DataviewTaskDone" or "DataviewTaskTodo",
    }
    local path = item.path
    if type(path) == "string" and path ~= "" then
      jumpmap[#lines] = path
    end
  end
  return { lines = lines, jumpmap = jumpmap, hl = hl }
end

return M
