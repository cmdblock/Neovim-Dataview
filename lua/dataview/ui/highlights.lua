-- Highlight groups for rendered output (all `default = true` so users can
-- override without `!`).
local M = {}

--- Groups and their default links.
M.GROUPS = {
  DataviewHeader = "Title",
  DataviewTableHeader = "Column",
  DataviewDelimiter = "Comment",
  DataviewTaskDone = "Comment",
  DataviewTaskTodo = "Type",
  DataviewError = "ErrorMsg",
}

--- Register the default highlight links.
function M.setup()
  for group, link in pairs(M.GROUPS) do
    vim.api.nvim_set_hl(0, group, { default = true, link = link })
  end
end

return M
