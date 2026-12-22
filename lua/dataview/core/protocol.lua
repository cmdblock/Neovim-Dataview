-- NDJSON message codec + request constructors (docs/protocol.md §1, §2).
local M = {}

--- Request line size limit in bytes (protocol.md §1).
M.MAX_REQUEST_BYTES = 33554432

local seq = 0

--- Next unique query request id: `q-<n>`.
---@param prefix string|nil defaults to "q"
---@return string
function M.next_id(prefix)
  seq = seq + 1
  return (prefix or "q") .. "-" .. seq
end

--- Encode one request as a single JSON line terminated by `\n`.
---@param msg table
---@param max_bytes integer|nil override (defaults to M.MAX_REQUEST_BYTES)
---@return string|nil line
---@return string|nil err "request too large" when the line exceeds the limit
function M.encode(msg, max_bytes)
  local ok, json = pcall(vim.json.encode, msg)
  if not ok then
    return nil, "encode failed: " .. tostring(json)
  end
  local line = json .. "\n"
  if #line > (max_bytes or M.MAX_REQUEST_BYTES) then
    return nil, "request too large"
  end
  return line
end

--- Decode one response line (JSON object).
---@param line string
---@return table|nil obj
---@return string|nil err
function M.decode(line)
  -- Responses are JSON objects; reject arrays/scalars before decoding
  -- (a JSON array decodes to a Lua table and would pass a type check).
  if type(line) ~= "string" or not line:match("^%s*{") then
    return nil, "invalid JSON: expected an object"
  end
  local ok, obj = pcall(vim.json.decode, line)
  if not ok then
    return nil, "invalid JSON: " .. tostring(obj)
  end
  if type(obj) ~= "table" then
    return nil, "invalid JSON: expected an object"
  end
  return obj
end

--- Handshake request (protocol.md §2.1).
---@return table
function M.hello()
  return { protocol = 1, request_id = "h1", type = "hello" }
end

---@class ExecuteDataviewjsOpts
---@field context { vault_root: string, current_file: string|nil }
---@field pages table[] Page list (protocol.md §3)
---@field current table|nil current buffer's Page
---@field code string JavaScript source
---@field limits { timeout_ms: integer, max_output_bytes: integer }

--- Build an execute_dataviewjs request with a unique `q-<n>` id.
---@param opts ExecuteDataviewjsOpts
---@return table
function M.execute_dataviewjs(opts)
  local ctx = opts.context or {}
  return {
    protocol = 1,
    request_id = M.next_id("q"),
    type = "execute_dataviewjs",
    context = {
      vault_root = ctx.vault_root or "",
      current_file = ctx.current_file or vim.NIL,
    },
    pages = opts.pages,
    current = opts.current or vim.NIL,
    code = opts.code,
    limits = opts.limits,
  }
end

--- Shutdown request (best effort; no response required).
---@return table
function M.shutdown()
  return { protocol = 1, request_id = "s1", type = "shutdown" }
end

return M
