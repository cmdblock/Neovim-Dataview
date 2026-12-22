-- Integration runner. From repo root:
--   nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/integration/run.lua"
-- Test E (1000-file vault) additionally:  $env:NVIM_DV_PERF=1  before the command.
-- Exit 0 = all pass, 1 = failures.
math.randomseed(vim.uv.getpid())
local H = dofile("tests/harness.lua")

local only = vim.env.NVIM_DV_ONLY -- "dql" | "js" | "perf" | nil = all functional
if only == nil or only == "dql" then
  dofile("tests/integration/dql.test.lua")
end
if only == nil or only == "js" then
  dofile("tests/integration/dataviewjs.test.lua")
end
if vim.env.NVIM_DV_PERF and (only == nil or only == "perf") then
  dofile("tests/integration/perf.test.lua")
end

local failed = H.run()

-- sweep temp fixtures we own
local base = vim.fn.fnamemodify(vim.fn.tempname(), ":h")
for _, d in ipairs(vim.fn.glob(base .. "/dv-it-*", true, true)) do
  vim.fn.delete(d, "rf")
end

-- do not leave the node runtime (and its workers) behind
pcall(function()
  require("dataview.node.runtime").shutdown()
end)
vim.wait(300, function()
  return false
end)

vim.cmd("redraw")
if failed > 0 then
  os.exit(1)
end
os.exit(0)
