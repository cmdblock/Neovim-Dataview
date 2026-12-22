-- Persistent single-process Node runtime client (docs/protocol.md §1, §7):
-- hello handshake (5s), request queue matched by request_id, per-request
-- watchdog (timeout_ms + 3000) that kills+restarts the process, one automatic
-- restart on death then `unavailable`. Any failure stays contained: the DQL
-- path never depends on this module.
local protocol = require("dataview.core.protocol")

local M = {}

local HELLO_TIMEOUT_MS = 5000
local WATCHDOG_GRACE_MS = 3000
local MAX_RESTARTS = 1

local st = {
  ---@type "stopped"|"starting"|"ready"|"unavailable"
  state = "stopped",
  ---@type string|nil
  reason = nil,
  ---@type string|nil node version string from hello
  node = nil,
  ---@type string|nil "npm"|"fallback" from hello
  luxon = nil,
  ---@type string|nil runtime version from hello
  version = nil,
  restarts = 0,
  ---@type table<string, { cb: fun(result: table|nil, err: table|nil), timer: any }>
  pending = {},
  ---@type { req: table, cb: fun(result: table|nil, err: table|nil) }[]
  queue = {},
  ---@type table|nil process handle
  handle = nil,
  ---@type any hello watchdog timer
  hello_timer = nil,
  ---@type integer spawn generation (stale process callbacks are ignored)
  gen = 0,
  ---@type string|nil last stderr line (for :DataviewInfo)
  last_stderr = nil,
  ---@type table explicit overrides from M.setup (tests / advanced config)
  override = {},
}

---@type fun()
local start_process

---@return table
local function resolve_opts()
  local cfg = require("dataview.config").get().engines.dataviewjs
  return {
    node_path = st.override.node_path or cfg.node_path or "node",
    timeout_ms = st.override.timeout_ms or cfg.timeout or 5000,
    entry = st.override.entry, -- nil -> runtimepath lookup
  }
end

---@param t any
local function stop_timer(t)
  if t then
    pcall(function()
      t:stop()
      t:close()
    end)
  end
end

---@param errors table[]|nil
---@return table err
local function error_from(errors)
  if type(errors) == "table" and #errors > 0 then
    local e = errors[1] or {}
    local msg = tostring(e.message or "runtime error")
    if e.type then
      msg = e.type .. ": " .. msg
    end
    return { type = e.type or "RuntimeError", message = msg, line = e.line }
  end
  return { type = "RuntimeError", message = "unknown runtime error" }
end

---@param err table
local function fail_pending(err)
  for id, p in pairs(st.pending) do
    stop_timer(p.timer)
    st.pending[id] = nil
    p.cb(nil, err)
  end
end

---@param err table
local function fail_queue(err)
  local q = st.queue
  st.queue = {}
  for _, item in ipairs(q) do
    item.cb(nil, err)
  end
end

local function stop_hello_timer()
  stop_timer(st.hello_timer)
  st.hello_timer = nil
end

--- Flush queued requests once the handshake succeeded.
local function flush_queue()
  local q = st.queue
  st.queue = {}
  for _, item in ipairs(q) do
    M.send(item.req, item.cb)
  end
end

---@param reason string
local function become_unavailable(reason)
  st.state = "unavailable"
  st.reason = reason
  stop_hello_timer()
  fail_pending({ type = "Unavailable", message = reason })
  fail_queue({ type = "Unavailable", message = reason })
end

--- Resolve the runtime entry script (protocol §1: argv array, no shell).
---@param opts table
---@return string|nil entry
---@return string|nil err
local function resolve_entry(opts)
  if opts.entry then
    return opts.entry, nil
  end
  local found = vim.api.nvim_get_runtime_file("runtime/src/index.js", false)
  if found and found[1] then
    return found[1], nil
  end
  return nil, "runtime/src/index.js not found in runtimepath (Node side not installed)"
end

local function on_line(gen, line)
  if gen ~= st.gen then
    return
  end
  local obj = protocol.decode(line)
  if not obj then
    st.last_stderr = ("bad stdout line: " .. line):sub(1, 300)
    return
  end
  if obj.request_id == "h1" then
    stop_hello_timer()
    if st.state ~= "starting" then
      return
    end
    if obj.success and type(obj.result) == "table" then
      st.state = "ready"
      st.reason = nil
      st.node = obj.result.node
      st.luxon = obj.result.luxon
      st.version = obj.result.version
      flush_queue()
    else
      become_unavailable("handshake failed: " .. error_from(obj.errors).message)
    end
    return
  end
  local p = st.pending[obj.request_id]
  if not p then
    return
  end
  st.pending[obj.request_id] = nil
  stop_timer(p.timer)
  if obj.success then
    p.cb(obj.result, nil)
  else
    p.cb(nil, error_from(obj.errors))
  end
end

--- Per-request watchdog: fail everything pending with TimeoutError, kill the
--- process; on_exit restarts it (once) per protocol §1.
local function watchdog_fire()
  fail_pending({
    type = "TimeoutError",
    message = "runtime watchdog: no response within timeout",
  })
  local h = st.handle
  st.handle = nil
  if h then
    h.stop()
  end
end

local function on_exit(gen, code, signal)
  if gen ~= st.gen then
    return
  end
  stop_hello_timer()
  st.handle = nil
  local was = st.state
  if was == "starting" then
    become_unavailable(string.format("runtime exited during handshake (code %s)", tostring(code)))
    return
  end
  if was == "ready" then
    local crash = {
      type = "Crash",
      message = string.format("runtime exited (code %s, signal %s)", tostring(code), tostring(signal)),
    }
    fail_pending(crash)
    fail_queue(crash)
    if st.restarts < MAX_RESTARTS then
      st.restarts = st.restarts + 1
      st.state = "stopped"
      st.reason = nil
      vim.schedule(function()
        if st.state == "stopped" then
          start_process()
        end
      end)
    else
      st.state = "unavailable"
      st.reason = string.format("runtime crashed repeatedly (code %s)", tostring(code))
    end
    return
  end
  -- stopped / unavailable: nothing to do
end

--- Spawn the process and send the hello handshake.
start_process = function()
  if st.state == "starting" or st.state == "ready" then
    return
  end
  local opts = resolve_opts()
  local entry, entry_err = resolve_entry(opts)
  if not entry then
    become_unavailable(entry_err or "runtime entry not found")
    return
  end
  st.state = "starting"
  st.gen = st.gen + 1
  local gen = st.gen
  local handle, spawn_err = require("dataview.node.process").spawn({
    node_path = opts.node_path,
    entry = entry,
    on_line = function(line)
      on_line(gen, line)
    end,
    on_stderr = function(line)
      if gen == st.gen then
        st.last_stderr = line:sub(1, 300)
      end
    end,
    on_exit = function(code, signal)
      on_exit(gen, code, signal)
    end,
  })
  if not handle then
    become_unavailable("failed to start node: " .. tostring(spawn_err))
    return
  end
  st.handle = handle
  st.hello_timer = vim.defer_fn(function()
    if st.state == "starting" and st.gen == gen then
      local h = st.handle
      st.handle = nil
      if h then
        h.stop()
      end
      become_unavailable("handshake timeout (no hello response in 5s)")
    end
  end, HELLO_TIMEOUT_MS)
  local line = protocol.encode(protocol.hello())
  if line then
    pcall(handle.write, line)
  end
end

--- Send an already-constructed request once the process is ready.
---@param req table
---@param cb fun(result: table|nil, err: table|nil)
function M.send(req, cb)
  local line, enc_err = protocol.encode(req)
  if not line then
    vim.schedule(function()
      cb(nil, { type = "ProtocolError", message = tostring(enc_err) })
    end)
    return
  end
  local opts = resolve_opts()
  local timeout = (req.limits and req.limits.timeout_ms) or opts.timeout_ms
  local timer = vim.defer_fn(function()
    watchdog_fire()
  end, timeout + WATCHDOG_GRACE_MS)
  st.pending[req.request_id] = { cb = cb, timer = timer }
  local h = st.handle
  if not h then
    st.pending[req.request_id] = nil
    stop_timer(timer)
    cb(nil, { type = "Crash", message = "runtime process is not running" })
    return
  end
  local ok, err = pcall(h.write, line)
  if not ok then
    st.pending[req.request_id] = nil
    stop_timer(timer)
    cb(nil, { type = "Crash", message = "write failed: " .. tostring(err) })
  end
end

--- Queue or send a request; starts the process on first use.
--- `cb` always runs on the main loop: cb(result, nil) or cb(nil, err).
---@param req table request with protocol/request_id/type (protocol.md §2.1)
---@param cb fun(result: table|nil, err: table|nil)
function M.request(req, cb)
  if st.state == "unavailable" then
    local reason = st.reason or "runtime unavailable"
    vim.schedule(function()
      cb(nil, { type = "Unavailable", message = reason })
    end)
    return
  end
  if st.state == "stopped" then
    start_process()
  end
  if st.state == "unavailable" then
    local reason = st.reason or "runtime unavailable"
    vim.schedule(function()
      cb(nil, { type = "Unavailable", message = reason })
    end)
    return
  end
  if st.state == "starting" then
    st.queue[#st.queue + 1] = { req = req, cb = cb }
    return
  end
  M.send(req, cb)
end

---@return boolean available ready to execute requests
function M.is_available()
  return st.state == "ready"
end

--- Status snapshot for :DataviewInfo (never spawns anything).
---@return { state: string, reason: string|nil, node: string|nil, luxon: string|nil, version: string|nil, restarts: integer, pending: integer, stderr: string|nil }
function M.status()
  local pending = 0
  for _ in pairs(st.pending) do
    pending = pending + 1
  end
  pending = pending + #st.queue
  return {
    state = st.state,
    reason = st.reason,
    node = st.node,
    luxon = st.luxon,
    version = st.version,
    restarts = st.restarts,
    pending = pending,
    stderr = st.last_stderr,
  }
end

--- Configure explicit overrides (node_path / timeout_ms / entry) and reset
--- runtime state. `entry` lets tests exercise the spawn-failure path without
--- the Node side being installed.
---@param opts { node_path: string|nil, timeout_ms: integer|nil, entry: string|nil }|nil
function M.setup(opts)
  opts = opts or {}
  st.override = {
    node_path = opts.node_path,
    timeout_ms = opts.timeout_ms,
    entry = opts.entry,
  }
  st.gen = st.gen + 1 -- invalidate in-flight process callbacks
  stop_hello_timer()
  fail_pending({ type = "Unavailable", message = "runtime reconfigured" })
  fail_queue({ type = "Unavailable", message = "runtime reconfigured" })
  local h = st.handle
  st.handle = nil
  if h then
    h.stop()
  end
  st.state = "stopped"
  st.reason = nil
  st.node = nil
  st.luxon = nil
  st.version = nil
  st.restarts = 0
  st.last_stderr = nil
end

--- Best-effort shutdown: send `shutdown`, stop the process ≤500ms later.
function M.shutdown()
  if st.state == "ready" and st.handle then
    local line = protocol.encode(protocol.shutdown())
    if line then
      pcall(st.handle.write, line)
    end
  end
  stop_hello_timer()
  fail_pending({ type = "Unavailable", message = "runtime shutting down" })
  fail_queue({ type = "Unavailable", message = "runtime shutting down" })
  local h = st.handle
  st.handle = nil
  st.state = "stopped"
  st.reason = nil
  if h then
    vim.defer_fn(function()
      pcall(h.stop)
    end, 500)
  end
end

return M
