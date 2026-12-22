-- DataviewJS executor: assembles the execute_dataviewjs request (full page
-- index + buffer-preferring current page + config limits), runs it through the
-- runtime and maps every failure to an explicit error Result. Runtime
-- unavailability never breaks the DQL path.
local M = {}

---@class DataviewjsExecuteOpts
---@field current table|nil Page built from the current buffer
---@field current_file string|nil vault-relative path of the query source
---@field vault_root string|nil
---@field limits { timeout_ms: integer, max_output_bytes: integer }|nil

--- Build a protocol §4 error Result from a runtime error table.
---@param err { type: string|nil, message: string|nil }|nil
---@return table Result
function M.error_result(err)
  local etype = (err and err.type) or "RuntimeError"
  local msg = (err and err.message) or "unknown error"
  if etype == "Unavailable" then
    return {
      type = "error",
      text = "Node.js runtime unavailable: " .. msg .. ". Dataview (DQL) still works.",
    }
  end
  return {
    type = "error",
    text = etype .. ": " .. (msg:sub(1, #etype) == etype and (msg:sub(#etype + 1):gsub("^:%s*", "") or msg) or msg),
  }
end

--- Execute DataviewJS code asynchronously.
---@param code string
---@param opts DataviewjsExecuteOpts|nil
---@param cb fun(result: table) always called on the main loop with a Result
function M.execute(code, opts, cb)
  opts = opts or {}
  local cfg = require("dataview.config").get().engines.dataviewjs
  if not cfg.enabled then
    cb({ type = "error", text = "DataviewJS engine is disabled (engines.dataviewjs.enabled = false)." })
    return
  end
  local index = require("dataview.core.index")
  index.ensure()
  local protocol = require("dataview.core.protocol")
  local req = protocol.execute_dataviewjs({
    context = {
      vault_root = opts.vault_root or require("dataview.config").vault_root(),
      current_file = opts.current_file,
    },
    pages = index.get_pages(),
    current = opts.current,
    code = code,
    limits = opts.limits
      or {
        timeout_ms = cfg.timeout,
        max_output_bytes = cfg.max_output_size,
      },
  })
  require("dataview.node.runtime").request(req, function(result, err)
    if err then
      cb(M.error_result(err))
      return
    end
    if type(result) ~= "table" or type(result.type) ~= "string" then
      cb({ type = "error", text = "DataviewJS runtime returned an invalid response" })
      return
    end
    cb(result)
  end)
end

return M
