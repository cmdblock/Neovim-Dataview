-- nvim-dataview module entry: setup(), user-command dispatch, engine routing
-- (dataview -> Lua DQL, dataviewjs -> Node runtime), info/reindex helpers.
-- Commands work without setup() via lazy default configuration.
local M = {}

local state = {
  bootstrapped = false,
  commands = false,
}

---@param msg string
function M.echo_warn(msg)
  vim.api.nvim_echo({ { "nvim-dataview: " .. msg, "WarningMsg" } }, true, {})
end

---@param msg string
function M.echo_info(msg)
  vim.api.nvim_echo({ { msg, "MsgArea" } }, true, {})
end

--- Page of a buffer built from its current content (protocol §3.6).
---@param bufnr integer
---@return table|nil page nil for invalid buffers
function M.current_page(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return nil
  end
  local index = require("dataview.core.index")
  local name = vim.api.nvim_buf_get_name(bufnr)
  local rel = name ~= "" and index.rel_of(name) or nil
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  return index.page_from_lines(lines, rel)
end

--- Run a DQL query against the index (synchronous engine).
---@param code string
---@param bufnr integer|nil source buffer for `this.*` (may be invalid)
---@return table Result
function M.run_dql(code, bufnr)
  local index = require("dataview.core.index")
  index.ensure()
  local this = bufnr and M.current_page(bufnr) or nil
  return require("dataview.dql.query").run(code, {
    pages = index.get_pages(),
    this = this,
  })
end

--- Execute DataviewJS through the Node runtime (asynchronous).
---@param code string
---@param bufnr integer|nil source buffer
---@param meta table last-query metadata
local function run_js(code, bufnr, meta)
  local cfg = require("dataview.config")
  local index = require("dataview.core.index")
  local current = bufnr and M.current_page(bufnr) or nil
  local current_file = meta.path
  require("dataview.node.executor").execute(
    code,
    {
      current = current,
      current_file = current_file,
      vault_root = cfg.vault_root(),
    },
    function(result)
      require("dataview.ui.window").open(result, meta, { enter = true })
    end
  )
end

--- `:Dataview` — run the fenced block under the cursor.
function M.run_cursor()
  local buf = vim.api.nvim_get_current_buf()
  -- cursor inside the result window: re-run the most recent query instead of
  -- reporting "no block under cursor" (the result window is also a markdown
  -- buffer, so this is an easy trap to walk into).
  if vim.b[buf].dataview_result == true then
    M.refresh()
    return
  end
  local row = vim.api.nvim_win_get_cursor(0)[1] - 1
  local blocks = require("dataview.core.blocks")
  local block = blocks.find(buf, row)
  if not block then
    local all = blocks.all(buf)
    if #all == 0 then
      M.echo_warn("no dataview/dataviewjs code block in this buffer")
    else
      local desc = {}
      for i, b in ipairs(all) do
        desc[#desc + 1] = string.format("#%d (%s, lines %d-%d)", i, b.lang, b.start_row + 1, b.end_row + 1)
      end
      M.echo_warn(
        "no dataview/dataviewjs code block under cursor; this buffer has "
          .. #all
          .. " block(s): "
          .. table.concat(desc, ", ")
          .. " — move the cursor inside one and re-run"
      )
    end
    return
  end
  local cfg = require("dataview.config").get()
  local code = table.concat(block.lines, "\n")
  local meta = {
    bufnr = buf,
    path = require("dataview.core.index").rel_of(vim.api.nvim_buf_get_name(buf)),
    start_row = block.start_row,
    end_row = block.end_row,
    lang = block.lang,
    engine = block.lang == "dataview" and "dql" or "js",
    code = code,
  }
  if block.lang == "dataview" then
    if not cfg.engines.dql.enabled then
      M.echo_warn("DQL engine is disabled (engines.dql.enabled = false)")
      return
    end
    local result = M.run_dql(code, buf)
    require("dataview.ui.window").open(result, meta, { enter = true })
  else
    if not cfg.engines.dataviewjs.enabled then
      M.echo_warn("DataviewJS engine is disabled (engines.dataviewjs.enabled = false)")
      return
    end
    run_js(code, buf, meta)
  end
end

--- `:DataviewRefresh` — re-run the most recent query.
function M.refresh()
  local window = require("dataview.ui.window")
  local last = window.get_last()
  if not last then
    M.echo_warn("no previous query to refresh")
    return
  end
  if last.engine == "dql" then
    local result = M.run_dql(last.code, last.bufnr)
    window.open(result, last, { enter = false })
  else
    run_js(last.code, last.bufnr, last)
  end
end

--- `:DataviewClose`
function M.close()
  require("dataview.ui.window").close()
end

--- `:DataviewToggle` — close, or re-open with the last rendered result.
function M.toggle()
  require("dataview.ui.window").toggle()
end

--- `:DataviewInfo` — vault/index/cache/engine/runtime status.
function M.info()
  local cfg = require("dataview.config")
  local index = require("dataview.core.index")
  local cache = require("dataview.core.cache")
  local runtime = require("dataview.node.runtime")
  local c = cfg.get()
  local stats = index.stats()
  local cs = cache.stats()
  local rs = runtime.status()
  local lines = {
    "nvim-dataview info",
    "  vault_root: " .. cfg.vault_root(),
    ("  pages: %d%s"):format(stats.files, stats.built and "" or " (index not built)"),
    ("  cache: hits=%d misses=%d entries=%d enabled=%s"):format(
      cs.hits,
      cs.misses,
      cs.entries,
      tostring(cs.enabled)
    ),
    ("  warnings: %d"):format(stats.warning_count or 0),
    ("  DQL engine: %s"):format(c.engines.dql.enabled and "enabled" or "disabled"),
    ("  DataviewJS engine: %s"):format(c.engines.dataviewjs.enabled and "enabled" or "disabled"),
    ("  index mode: %s"):format(
      c.scan.frontmatter_only and "frontmatter-only (body tags/links/tasks not scanned)" or "full"
    ),
    ("  runtime: %s%s"):format(rs.state, rs.reason and (" (" .. rs.reason .. ")") or ""),
  }
  if rs.state == "ready" then
    lines[#lines + 1] = ("  node: %s, luxon: %s, restarts: %d"):format(
      rs.node or "?",
      rs.luxon or "?",
      rs.restarts
    )
  end
  if rs.pending and rs.pending > 0 then
    lines[#lines + 1] = ("  pending requests: %d"):format(rs.pending)
  end
  if rs.stderr then
    lines[#lines + 1] = "  last stderr: " .. rs.stderr
  end
  for i, w in ipairs(stats.warnings or {}) do
    if i > 10 then
      break
    end
    lines[#lines + 1] = "  warn: " .. tostring(w.path) .. ": " .. tostring(w.msg)
  end
  M.echo_info(table.concat(lines, "\n"))
end

--- `:DataviewReindex` — clear cache and rebuild the index asynchronously.
function M.reindex()
  require("dataview.core.index").rebuild(function(s)
    M.echo_info(
      ("dataview: reindexed %d files (parsed %d, reused %d, errors %d, warnings %d)"):format(
        s.files,
        s.parsed,
        s.reused,
        s.errors,
        s.warnings or 0
      )
    )
  end)
end

--- Register the six user commands (idempotent).
function M.setup_commands()
  if state.commands then
    return
  end
  state.commands = true
  local commands = {
    { "Dataview", M.run_cursor, "run the dataview/dataviewjs block under the cursor" },
    { "DataviewRefresh", M.refresh, "re-run the most recent dataview query" },
    { "DataviewClose", M.close, "close the dataview result window" },
    { "DataviewToggle", M.toggle, "toggle the dataview result window" },
    { "DataviewInfo", M.info, "show vault index and runtime status" },
    { "DataviewReindex", M.reindex, "clear the cache and rebuild the vault index" },
  }
  for _, c in ipairs(commands) do
    vim.api.nvim_create_user_command(c[1], c[2], {
      desc = "nvim-dataview: " .. c[3],
      nargs = "*",
    })
  end
end

--- Called from plugin/dataview.lua: highlights, commands, autocommands.
--- Never touches config (lazy defaults) and never starts the Node runtime.
function M.bootstrap()
  if state.bootstrapped then
    return
  end
  state.bootstrapped = true
  require("dataview.ui.highlights").setup()
  M.setup_commands()
  require("dataview.autocmd").setup()
end

--- Apply user configuration (deep-merged over defaults) and initialize.
--- Invalid options return `{ ok = false, err = ... }` and notify; commands
--- still work afterwards using defaults for the invalid keys.
---@param opts table|nil see 开发文档 §10.2
---@return { ok: boolean, err: string|nil } result
function M.setup(opts)
  local res = require("dataview.config").setup(opts or {})
  if not res.ok then
    vim.notify(res.err, vim.log.levels.ERROR)
  end
  M.bootstrap()
  return res
end

return M
