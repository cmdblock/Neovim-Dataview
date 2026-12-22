-- Minimal busted-compatible test harness (no external deps).
-- Specs do: local H = dofile("tests/harness.lua")  then H.describe/H.it/H.eq/H.ok.
-- Runner: tests/run.lua (from repo root: nvim --headless -u NONE -c "set rtp+=." -c "luafile tests/run.lua")
-- Singleton: dofile() re-executes its chunk, so every call must yield the SAME
-- registry or the runner would never see tests registered by specs.
if _G.__dv_test_harness then
  return _G.__dv_test_harness
end

local M = { tests = {}, passed = 0, failed = 0, failures = {} }
local stack = {}

function M.describe(name, fn)
  table.insert(stack, name)
  local ok, err = pcall(fn)
  table.remove(stack)
  if not ok then
    table.insert(M.failures, { name = table.concat(stack, " > ") .. " > " .. name .. " (load)", msg = tostring(err) })
    M.failed = M.failed + 1
  end
end

function M.it(name, fn)
  table.insert(M.tests, { name = table.concat(stack, " > ") .. " > " .. name, fn = fn })
end

local function fail(msg)
  error(msg, 3)
end

function M.ok(v, msg)
  if not v then fail(msg or "expected truthy, got " .. tostring(v)) end
end

function M.eq(a, b, msg)
  if not vim.deep_equal(a, b) then
    fail((msg and (msg .. ": ") or "") .. "expected " .. vim.inspect(b) .. ", got " .. vim.inspect(a))
  end
end

-- Assert fn() errors; optionally message matches pattern
function M.throws(fn, pattern, msg)
  local ok, err = pcall(fn)
  if ok then fail(msg or "expected error, none raised") end
  if pattern and not tostring(err):find(pattern, 1, true) then
    fail((msg or "wrong error") .. ": got " .. tostring(err))
  end
  return err
end

function M.run()
  for _, t in ipairs(M.tests) do
    local ok, err = pcall(t.fn)
    if ok then
      M.passed = M.passed + 1
    else
      M.failed = M.failed + 1
      table.insert(M.failures, { name = t.name, msg = tostring(err) })
    end
  end
  for _, f in ipairs(M.failures) do
    io.stdout:write("FAIL  " .. f.name .. "\n      " .. (f.msg:gsub("\n", "\n      ")) .. "\n")
  end
  io.stdout:write(string.format("lua tests: %d passed, %d failed, %d total\n", M.passed, M.failed, #M.tests))
  return M.failed
end

_G.__dv_test_harness = M
return M
