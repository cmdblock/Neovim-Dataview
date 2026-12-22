-- DQL query runner: parse -> FROM/WHERE/SORT/LIMIT -> protocol.md §4 Result.
local evaluator = require("dataview.dql.evaluator")
local parser = require("dataview.dql.parser")

local M = {}

---@param v any
---@return boolean
local function is_array(v)
  local mt = getmetatable(v)
  if mt and mt.__is_array then
    return true
  end
  return #v > 0
end

--- Convert an evaluated value into a protocol Cell (§4.1).
---@param value any
---@return any cell
local function to_cell(value)
  if value == nil or value == vim.NIL then
    return vim.NIL
  end
  local t = type(value)
  if t == "string" or t == "number" or t == "boolean" then
    return value
  end
  if t ~= "table" then
    return tostring(value)
  end
  local ct = value.type
  if ct == "date" or ct == "link" or ct == "duration" or ct == "task" or ct == "json" then
    return value
  end
  if is_array(value) then
    local out = {}
    for _, item in ipairs(value) do
      local c = to_cell(item)
      if c ~= vim.NIL then
        out[#out + 1] = c
      end
    end
    return out
  end
  local ok, js = pcall(vim.json.encode, value)
  return { type = "json", text = ok and js or tostring(value) }
end

--- Match a page path against a folder source (`FROM "folder"` semantics):
--- exact match or segment-boundary prefix.
---@param path string
---@param folder string
---@return boolean
local function path_in_folder(path, folder)
  if folder == "" then
    return true
  end
  return path == folder or path:sub(1, #folder + 1) == folder .. "/"
end

---@param from table AST node (literal string or path)
---@param pages table[]
---@param this table|nil
---@return table[]|nil matched nil when the FROM source did not resolve to a string
local function apply_from(from, pages, this)
  local folder
  if from.kind == "literal" then
    folder = from.value
  else
    local v = evaluator.resolve_path(from.path, { page = nil, this = this })
    if type(v) ~= "string" then
      return nil
    end
    folder = v
  end
  folder = folder:gsub("^%./", ""):gsub("^/", ""):gsub("/+$", "")
  if folder == "" then
    return pages
  end
  local out = {}
  for _, p in ipairs(pages) do
    local path = (p.file and p.file.path) or p.id or ""
    if path_in_folder(path, folder) then
      out[#out + 1] = p
    end
  end
  return out
end

--- Sort ordering: nulls last, otherwise by category (numbers by value,
--- strings/dates lexicographically, bools false<true, tables equal).
---@param a any
---@param b any
---@return integer -1|0|1
local function cmp_for_sort(a, b)
  local ca, cb = evaluator.category(a), evaluator.category(b)
  if ca == "null" and cb == "null" then
    return 0
  end
  if ca == "null" then
    return 1
  end
  if cb == "null" then
    return -1
  end
  if ca ~= cb then
    local order = { number = 1, string = 2, date = 3, bool = 4, table = 5, other = 6 }
    return (order[ca] or 6) < (order[cb] or 6) and -1 or 1
  end
  if ca == "bool" then
    if a == b then
      return 0
    end
    return a == false and -1 or 1
  end
  if ca == "table" then
    return 0
  end
  local av = ca == "date" and a.value or a
  local bv = cb == "date" and b.value or b
  if av == bv then
    return 0
  end
  return av < bv and -1 or 1
end

--- Stable multi-key sort (ASC/DESC per key).
---@param pages table[]
---@param keys { expr: table, dir: string }[]
---@param this table|nil
---@return table[]
local function sort_pages(pages, keys, this)
  local ctx = { page = nil, this = this }
  local vals = {}
  for i, p in ipairs(pages) do
    ctx.page = p
    vals[i] = {}
    for k, key in ipairs(keys) do
      vals[i][k] = evaluator.eval(key.expr, ctx)
    end
  end
  local order = {}
  for i = 1, #pages do
    order[i] = i
  end
  table.sort(order, function(x, y)
    for k, key in ipairs(keys) do
      local c = cmp_for_sort(vals[x][k], vals[y][k])
      if c ~= 0 then
        if key.dir == "desc" then
          c = -c
        end
        return c < 0
      end
    end
    return x < y
  end)
  local out = {}
  for i, idx in ipairs(order) do
    out[i] = pages[idx]
  end
  return out
end

---@param ast table
---@param pages table[]
---@param opts table
---@return table Result
local function build_table(ast, pages, opts)
  local exprs = ast.exprs
  if #exprs == 0 then
    -- bare TABLE: default single file.link column (Dataview semantics)
    exprs = { { kind = "path", path = { "file", "link" }, src = "file.link" } }
  end
  local headers = {}
  if not ast.without_headings then
    for _, e in ipairs(exprs) do
      headers[#headers + 1] = e.src or ""
    end
  end
  local ctx = { page = nil, this = opts.this }
  local rows, sources = {}, {}
  for _, p in ipairs(pages) do
    ctx.page = p
    local row = {}
    for _, e in ipairs(exprs) do
      row[#row + 1] = to_cell(evaluator.eval(e, ctx))
    end
    rows[#rows + 1] = row
    sources[#sources + 1] = p.id or (p.file and p.file.path) or vim.NIL
  end
  return { type = "table", headers = headers, rows = rows, source_paths = sources }
end

---@param ast table
---@param pages table[]
---@param opts table
---@return table Result
local function build_list(ast, pages, opts)
  local expr = ast.expr or { kind = "path", path = { "file", "link" }, src = "file.link" }
  local ctx = { page = nil, this = opts.this }
  local items, sources = {}, {}
  for _, p in ipairs(pages) do
    ctx.page = p
    items[#items + 1] = to_cell(evaluator.eval(expr, ctx))
    sources[#sources + 1] = p.id or (p.file and p.file.path) or vim.NIL
  end
  return { type = "list", items = items, source_paths = sources }
end

---@class DqlRunOpts
---@field pages table[] candidate pages
---@field this table|nil page of the query source file (for `this.*` / FROM)

--- Run a DQL query. Always returns a Result: parse/eval failures become
--- `{ type = "error", text = ... }` (never raises to the user).
---@param code string
---@param opts DqlRunOpts|nil
---@return table Result protocol.md §4
function M.run(code, opts)
  opts = opts or {}
  local ast, perr = parser.parse(code)
  if not ast then
    return { type = "error", text = (perr and perr.message) or "parse error" }
  end
  local pages = opts.pages or {}

  if ast.from then
    local filtered = apply_from(ast.from, pages, opts.this)
    if not filtered then
      return { type = "error", text = 'FROM expects a folder string or a path like this.file.folder' }
    end
    pages = filtered
  end

  if ast.where then
    local ctx = { page = nil, this = opts.this }
    local out = {}
    for _, p in ipairs(pages) do
      ctx.page = p
      if evaluator.truthy(evaluator.eval(ast.where, ctx)) then
        out[#out + 1] = p
      end
    end
    pages = out
  end

  if ast.sort then
    pages = sort_pages(pages, ast.sort, opts.this)
  end

  if ast.limit ~= nil then
    local out = {}
    for i = 1, math.min(ast.limit, #pages) do
      out[i] = pages[i]
    end
    pages = out
  end

  if ast.kind == "table" then
    return build_table(ast, pages, opts)
  end
  return build_list(ast, pages, opts)
end

return M
