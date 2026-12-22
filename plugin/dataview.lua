-- nvim-dataview plugin entry: guard + thin bootstrap. Command bodies live in
-- lua/dataview/init.lua.
if vim.g.loaded_dataview then
  return
end
vim.g.loaded_dataview = true

require("dataview").bootstrap()
