-- DQL expression evaluator: path resolution, comparison semantics (protocol
-- date markers compare by `value`), boolean logic and contains().
local M = {}

---@param v any
---@return boolean
function M.is_date(v)
  return type(v) == "table" and v.type == "date" and type(v.value) == "string"
end

--- Value category used for comparison rules (开发文档 §5.2 / task contract).
---@param v any
---@return "null"|"number"|"string"|"bool"|"date"|"table"|"other"
function M.category(v)
  if v == nil or v == vim.NIL then
    return "null"
  end
  local t = type(v)
  if t == "number" then
    return "number"
  end
  if t == "string" then
    return "string"
  end
  if t == "boolean" then
    return "bool"
  end
  if t == "table" then
    if M.is_date(v) then
      return "date"
    end
    return "table"
  end
  return "other"
end

--- Comparison semantics:
--- * numbers compare by value, strings lexicographically, date markers by
---   their `value`, bools only for equality, tables by deep equality;
--- * null equals only null — every other comparison involving null is false;
--- * type mismatches are false for every operator (no silent coercion).
---@param a any
---@param op string "="|"!="|">"|"<"|">="|"<="
---@param b any
---@return boolean
function M.compare(a, op, b)
  local ca, cb = M.category(a), M.category(b)
  if ca == "null" or cb == "null" then
    return op == "=" and ca == "null" and cb == "null"
  end
  if ca ~= cb then
    return false
  end
  if ca == "table" then
    local eq = vim.deep_equal(a, b)
    if op == "=" then
      return eq
    end
    if op == "!=" then
      return not eq
    end
    return false
  end
  if ca == "bool" then
    if op == "=" then
      return a == b
    end
    if op == "!=" then
      return a ~= b
    end
    return false
  end
  local av = ca == "date" and a.value or a
  local bv = ca == "date" and b.value or b
  if op == "=" then
    return av == bv
  end
  if op == "!=" then
    return av ~= bv
  end
  if op == ">" then
    return av > bv
  end
  if op == "<" then
    return av < bv
  end
  if op == ">=" then
    return av >= bv
  end
  if op == "<=" then
    return av <= bv
  end
  return false
end

--- Lua truthiness: nil/false (and vim.NIL) are false, everything else true.
---@param v any
---@return boolean
function M.truthy(v)
  if v == nil or v == false or v == vim.NIL then
    return false
  end
  return true
end

--- `contains(haystack, needle)`: substring test for strings, membership for
--- arrays; false for other combinations.
---@param a any
---@param b any
---@return boolean
function M.contains(a, b)
  if type(a) == "string" then
    if type(b) ~= "string" then
      return false
    end
    return a:find(b, 1, true) ~= nil
  end
  if type(a) == "table" then
    for _, item in ipairs(a) do
      if M.compare(item, "=", b) then
        return true
      end
    end
    return false
  end
  return false
end

---@param sec integer unix seconds
---@return table { type="date", value="YYYY-MM-DDTHH:MM:SS" } local time
local function date_cell(sec)
  return { type = "date", value = os.date("%Y-%m-%dT%H:%M:%S", sec) }
end

---@param v any
---@return boolean
local function is_list(v)
  if type(v) ~= "table" then
    return false
  end
  local mt = getmetatable(v)
  if mt and mt.__is_array then
    return true
  end
  return vim.islist(v)
end

--- Resolve `rows.<rest>` for GROUP BY: map the accessor over each group row
--- (Dataview semantics — `rows.file.link` yields an array of link cells,
--- `rows.description` an array of field values).
---@param path string[] full path starting with "rows"
---@param rows table[]|nil group rows (pages)
---@return any
local function resolve_rows(path, rows)
  if type(rows) ~= "table" then
    return nil
  end
  local rest = {}
  for i = 2, #path do
    rest[#rest + 1] = path[i]
  end
  local out = {}
  for _, row in ipairs(rows) do
    if #rest == 0 then
      out[#out + 1] = row
    elseif rest[1] == "file" and #rest == 2 and rest[2] == "link" then
      if type(row) == "table" and row.file then
        out[#out + 1] = {
          type = "link",
          path = row.id or row.file.path or "",
          display = row.file.name or "",
        }
      end
    else
      local cur
      if rest[1] == "file" then
        cur = type(row) == "table" and row.file or nil
      else
        cur = type(row) == "table" and row.fields and row.fields[rest[1]] or nil
      end
      for i = 2, #rest do
        if type(cur) ~= "table" then
          cur = nil
          break
        end
        if is_list(cur) then
          local mapped = {}
          for _, item in ipairs(cur) do
            if type(item) == "table" then
              mapped[#mapped + 1] = item[rest[i]]
            end
          end
          cur = mapped
        else
          cur = cur[rest[i]]
        end
      end
      out[#out + 1] = cur
    end
  end
  return out
end

--- Resolve a dotted identifier path against the query context.
--- Special cells: `file.link` -> Link cell, `file.mtime`/`file.ctime`
--- (unix seconds) -> Date markers (local time, with seconds).
--- `rows.*` (GROUP BY) resolves against the group rows (see resolve_rows);
--- array values are implicitly mapped over (Dataview semantics).
---@param path string[]
---@param ctx { page: table|nil, this: table|nil, rows: table[]|nil }
---@return any value
function M.resolve_path(path, ctx)
  ctx = ctx or { page = nil, this = nil }
  local page = ctx.page
  if #path == 2 and path[1] == "file" then
    if path[2] == "link" then
      if page and page.file then
        return {
          type = "link",
          path = page.id or page.file.path or "",
          display = page.file.name or "",
        }
      end
      return nil
    end
    if path[2] == "mtime" or path[2] == "ctime" then
      local v = page and page.file and page.file[path[2]]
      if type(v) == "number" then
        return date_cell(v)
      end
      return nil
    end
  end
  local first = path[1]
  if first == "rows" then
    return resolve_rows(path, ctx.rows)
  end
  local cur
  if first == "file" then
    cur = page and page.file or nil
  elseif first == "this" then
    cur = ctx.this
  else
    cur = page and page.fields and page.fields[first]
  end
  if cur == nil then
    return nil
  end
  for i = 2, #path do
    if type(cur) ~= "table" then
      return nil
    end
    if is_list(cur) then
      -- implicit map over arrays (Dataview semantics)
      local out = {}
      for _, item in ipairs(cur) do
        if type(item) == "table" then
          out[#out + 1] = item[path[i]]
        end
      end
      cur = out
    else
      cur = cur[path[i]]
    end
  end
  return cur
end

---@class DqlEvalContext
---@field page table|nil page the expression is evaluated against
---@field this table|nil page of the query source file (`this.*`)

--- Evaluate an AST expression node.
---@param expr table
---@param ctx DqlEvalContext
---@return any
function M.eval(expr, ctx)
  local kind = expr.kind
  if kind == "literal" then
    return expr.value
  end
  if kind == "path" then
    return M.resolve_path(expr.path, ctx)
  end
  if kind == "unary" then
    return not M.truthy(M.eval(expr.expr, ctx))
  end
  if kind == "binary" then
    local op = expr.op
    if op == "and" then
      return M.truthy(M.eval(expr.left, ctx)) and M.truthy(M.eval(expr.right, ctx))
    end
    if op == "or" then
      return M.truthy(M.eval(expr.left, ctx)) or M.truthy(M.eval(expr.right, ctx))
    end
    return M.compare(M.eval(expr.left, ctx), op, M.eval(expr.right, ctx))
  end
  if kind == "call" then
    if expr.name == "contains" then
      return M.contains(M.eval(expr.args[1], ctx), M.eval(expr.args[2], ctx))
    end
    return false
  end
  return nil
end

return M
