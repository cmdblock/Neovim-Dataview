-- Node.js child process wrapper: argv-array spawn (no shell, Windows-safe),
-- stdout line framing for NDJSON, buffered stderr, exit notification.
local M = {}

---@class ProcessSpawnOpts
---@field node_path string executable (no shell)
---@field entry string absolute path to runtime entry script
---@field on_line fun(line: string) called per complete stdout line
---@field on_stderr fun(line: string)|nil called per stderr line (best effort)
---@field on_exit fun(code: integer, signal: integer)|nil
---@field env table|nil environment overrides (merged onto parent env)

---@class ProcessHandle
---@field job_id integer
---@field write fun(line: string) send one NDJSON line (appends nothing)
---@field stop fun() kill the job
---@field pid integer|nil

--- Spawn the runtime process. Never raises: jobstart errors (e.g. missing
--- executable) are converted to `nil, err`.
---@param opts ProcessSpawnOpts
---@return ProcessHandle|nil handle
---@return string|nil err
function M.spawn(opts)
  local stdout_buf, stderr_buf = "", ""
  local exited = false

  local ok, job_id = pcall(vim.fn.jobstart, { opts.node_path, opts.entry }, {
    rpc = false,
    stdout_buffered = false,
    stderr_buffered = true,
    -- an empty env *dict* (a plain Lua {} would be read as a list -> E475)
    env = opts.env or vim.empty_dict(),
    on_stdout = function(_, data)
      if not data or exited then
        return
      end
      stdout_buf = stdout_buf .. table.concat(data, "\n")
      while true do
        local idx = stdout_buf:find("\n", 1, true)
        if not idx then
          break
        end
        local line = stdout_buf:sub(1, idx - 1)
        stdout_buf = stdout_buf:sub(idx + 1)
        if line ~= "" then
          opts.on_line(line)
        end
      end
    end,
    on_stderr = function(_, data)
      if not data or not opts.on_stderr then
        return
      end
      stderr_buf = stderr_buf .. table.concat(data, "\n")
      while true do
        local idx = stderr_buf:find("\n", 1, true)
        if not idx then
          break
        end
        local line = stderr_buf:sub(1, idx - 1)
        stderr_buf = stderr_buf:sub(idx + 1)
        if line ~= "" then
          opts.on_stderr(line)
        end
      end
    end,
    on_exit = function(_, code, signal)
      exited = true
      if opts.on_exit then
        opts.on_exit(code, signal)
      end
    end,
  })
  if not ok then
    return nil, tostring(job_id)
  end
  if type(job_id) ~= "number" or job_id <= 0 then
    return nil, "jobstart returned " .. tostring(job_id)
  end
  local pid
  local pok, res = pcall(vim.fn.jobpid, job_id)
  if pok then
    pid = res
  end
  return {
    job_id = job_id,
    pid = pid,
    write = function(line)
      vim.fn.chansend(job_id, line)
    end,
    stop = function()
      pcall(vim.fn.jobstop, job_id)
    end,
  }
end

return M
