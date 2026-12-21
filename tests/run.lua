-- Lua test runner. Execute from repo root:
--   nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/run.lua"
-- Exit code 0 = all pass, 1 = failures.
local H = dofile("tests/harness.lua")
local specs = vim.fn.glob("tests/lua/*_spec.lua", false, true)
if #specs == 0 then io.stdout.write("no spec files found\n") end
for _, spec in ipairs(specs) do dofile(spec) end
local failed = H.run()
vim.cmd("redraw")
os.exit(failed > 0 and 1 or 0)
