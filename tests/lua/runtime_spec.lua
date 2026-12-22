-- node/runtime.lua failure-containment unit tests (no real Node needed for
-- the core paths; the handshake-timeout test is gated on node being installed).
-- The happy path is covered by tests/integration + runtime/selftest.js.
local H = dofile("tests/harness.lua")
local runtime = require("dataview.node.runtime")
local executor = require("dataview.node.executor")
local protocol = require("dataview.core.protocol")

local BOGUS_NODE = "dataview_bogus_node_executable_xyz"

--- Send one execute_dataviewjs request through the runtime client and wait
--- (with vim.wait, pumping job callbacks) until the callback fires.
---@return any result
---@return table|nil err
local function request_and_wait()
  local done, res, err
  local req = protocol.execute_dataviewjs({
    code = "dv.list(['never']);",
    pages = {},
    context = { vault_root = "D:/none" },
  })
  runtime.request(req, function(r, e)
    done, res, err = true, r, e
  end)
  H.ok(vim.wait(8000, function()
    return done
  end, 20), "request callback never fired")
  return res, err
end

--- Poll until the runtime state equals `want`.
---@param want string
---@param ms? integer
local function wait_state(want, ms)
  H.ok(vim.wait(ms or 10000, function()
    return runtime.status().state == want
  end, 20), "state did not reach " .. want .. ": " .. vim.inspect(runtime.status()))
end

H.describe("node/runtime failure containment", function()
  H.it("bogus node_path: requests fail with Unavailable, never raise", function()
    runtime.setup({ node_path = BOGUS_NODE })
    H.eq(runtime.status().state, "stopped")
    local r1, e1 = request_and_wait() -- starts the process, fails to spawn/exit
    local r2, e2 = request_and_wait() -- queued while starting OR immediate unavailable
    H.eq(r1, nil)
    H.eq(r2, nil)
    H.eq(e1.type, "Unavailable")
    H.eq(e2.type, "Unavailable")
    H.ok(e1.message ~= nil and e1.message ~= "", "reason must be non-empty")
    H.eq(runtime.is_available(), false)
    H.eq(runtime.status().pending, 0)
  end)

  H.it("missing entry script: handshake never completes -> unavailable", function()
    runtime.setup({ entry = "E:/no/such/dataview_runtime_entry.js" })
    local _, err = request_and_wait()
    H.eq(err.type, "Unavailable")
    wait_state("unavailable")
    local st = runtime.status()
    H.ok((st.reason or ""):find("handshake") ~= nil or (st.reason or ""):find("failed to start") ~= nil,
      "reason should mention handshake or spawn failure, got: " .. tostring(st.reason))
  end)

  H.it("request while unavailable fails immediately with the stored reason", function()
    local res, err = request_and_wait()
    H.eq(res, nil)
    H.eq(err.type, "Unavailable")
    H.ok(err.message ~= nil and err.message ~= "", "reason must be kept")
    H.eq(runtime.status().pending, 0)
    -- the DQL path never depends on the runtime: requesting again is safe
    H.eq(runtime.is_available(), false)
  end)

  H.it("setup() resets to stopped and clears diagnostics", function()
    runtime.setup({})
    local st = runtime.status()
    H.eq(st.state, "stopped")
    H.eq(st.reason, nil)
    H.eq(st.pending, 0)
    H.eq(st.restarts, 0)
    H.eq(st.stderr, nil)
    -- do NOT trigger a request after this: it would spawn the real runtime
  end)

  H.it("handshake timeout kills a silent process (needs node)", function()
    if vim.fn.executable("node") ~= 1 then
      H.ok(true, "node not installed: skipped")
      return
    end
    local tmp = vim.fn.tempname()
    vim.fn.writefile({ "setTimeout(function() {}, 60000);" }, tmp)
    runtime.setup({ entry = tmp })
    local res, err = request_and_wait()
    H.eq(res, nil)
    H.eq(err.type, "Unavailable")
    wait_state("unavailable", 12000)
    local st = runtime.status()
    H.ok((st.reason or ""):find("handshake timeout") ~= nil,
      "expected handshake-timeout reason, got: " .. tostring(st.reason))
    vim.fn.delete(tmp)
    runtime.setup({})
  end)

  H.it("executor.error_result builds explicit, non-duplicated messages", function()
    local u = executor.error_result({ type = "Unavailable", message = "node not found" })
    H.eq(u.type, "error")
    H.ok(u.text:find("Node.js runtime unavailable", 1, true) ~= nil, u.text)
    H.ok(u.text:find("Dataview (DQL) still works", 1, true) ~= nil, u.text)

    local r = executor.error_result({ type = "RuntimeError", message = "RuntimeError: boom" })
    H.eq(r.text, "RuntimeError: boom", "prefix must not be duplicated")

    local p = executor.error_result({ type = "ProtocolError", message = "ProtocolError: context.current_file must be a string or null" })
    H.eq(p.text, "ProtocolError: context.current_file must be a string or null")

    local d = executor.error_result({ type = "RuntimeError", message = "boom" })
    H.eq(d.text, "RuntimeError: boom")

    local n = executor.error_result(nil)
    H.eq(n.text, "RuntimeError: unknown error")
  end)
end)

-- Leave the runtime client clean for anything else in this process.
runtime.setup({})
