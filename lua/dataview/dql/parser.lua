-- DQL (Dataview Query Language) parser: the MVP subset of 开发文档 §5.2.
-- Any syntax outside that subset produces a structured error whose message is
-- "unsupported in nvim-dataview v1: <token>" (compatibility principle: never
-- silently approximate).
local M = {}

---@class DqlParseError
---@field message string always contains "unsupported in nvim-dataview v1"
---@field line integer 1-based line in the query source

local KEYWORDS = {
  TABLE = true,
  LIST = true,
  WITHOUT = true,
  HEADINGS = true,
  FROM = true,
  WHERE = true,
  AND = true,
  OR = true,
  NOT = true,
  SORT = true,
  ASC = true,
  DESC = true,
  LIMIT = true,
  AS = true,
  GROUP = true,
  BY = true,
}

local LITERAL_NAMES = {
  ["true"] = true,
  ["false"] = true,
  ["null"] = true,
  ["TRUE"] = true,
  ["FALSE"] = true,
  ["NULL"] = true,
}

--- Built-in DQL functions (case-insensitive): contains() takes 2 arguments,
--- the aggregate/array functions take 1. Everything else is rejected at
--- parse time with `unsupported in nvim-dataview v1: <name>`.
local FUNCTIONS = {
  contains = true,
  length = true,
  sum = true,
  min = true,
  max = true,
  average = true,
}

---@class DqlToken
---@field type "keyword"|"name"|"number"|"string"|"op"|"hash"|"eof"
---@field text string
---@value value any string/number payload
---@field line integer
---@field s integer start byte offset (1-based)
---@field e integer end byte offset (inclusive)

---@param code string
---@return DqlToken[]|nil tokens
---@return DqlParseError|nil err
local function tokenize(code)
  local toks = {}
  local i, line = 1, 1
  local n = #code

  local function push(tok)
    toks[#toks + 1] = tok
  end

  while i <= n do
    local c = code:sub(i, i)
    if c == "\n" then
      line = line + 1
      i = i + 1
    elseif c:match("%s") then
      i = i + 1
    elseif c == "#" then
      local rest = code:sub(i)
      local tag = rest:match("^#[\128-\255%w_%-/]+") or rest:match("^#[%w_%-/]*") or "#"
      push({ type = "hash", text = tag, line = line, s = i, e = i + #tag - 1 })
      i = i + #tag
    elseif c == '"' or c == "'" then
      local start = i
      local j = i + 1
      local buf = {}
      local closed = false
      while j <= n do
        local ch = code:sub(j, j)
        if ch == "\\" then
          local nx = code:sub(j + 1, j + 1)
          if nx == "n" then
            buf[#buf + 1] = "\n"
          elseif nx == "t" then
            buf[#buf + 1] = "\t"
          else
            buf[#buf + 1] = nx
          end
          j = j + 2
        elseif ch == c then
          closed = true
          j = j + 1
          break
        elseif ch == "\n" then
          break
        else
          buf[#buf + 1] = ch
          j = j + 1
        end
      end
      if not closed then
        return nil, { message = "unsupported in nvim-dataview v1: unterminated string", line = line }
      end
      push({ type = "string", text = code:sub(start, j - 1), value = table.concat(buf), line = line, s = start, e = j - 1 })
      i = j
    elseif c:match("%d") or (c == "-" and code:sub(i + 1, i + 1):match("%d")) then
      local start = i
      if c == "-" then
        i = i + 1
      end
      while code:sub(i, i):match("%d") do
        i = i + 1
      end
      if code:sub(i, i) == "." and code:sub(i + 1, i + 1):match("%d") then
        i = i + 1
        while code:sub(i, i):match("%d") do
          i = i + 1
        end
      end
      local text = code:sub(start, i - 1)
      push({ type = "number", text = text, value = tonumber(text), line = line, s = start, e = i - 1 })
    elseif c:match("[%a_\128-\255]") then
      local start = i
      while i <= n and code:sub(i, i):match("[%w_\128-\255]") do
        i = i + 1
      end
      while code:sub(i, i) == "." and code:sub(i + 1, i + 1):match("[%a_\128-\255]") do
        i = i + 1
        while i <= n and code:sub(i, i):match("[%w_\128-\255]") do
          i = i + 1
        end
      end
      local text = code:sub(start, i - 1)
      -- Dataview keywords are case-insensitive (`table` == `TABLE`); store the
      -- canonical uppercase form so downstream keyword checks stay unchanged.
      local upper = text:upper()
      local typ = KEYWORDS[upper] and "keyword" or "name"
      if typ == "keyword" then
        text = upper
      end
      push({ type = typ, text = text, line = line, s = start, e = i - 1 })
    elseif code:sub(i, i + 1) == ">="
      or code:sub(i, i + 1) == "<="
      or code:sub(i, i + 1) == "!="
      or code:sub(i, i + 1) == "=="
      or code:sub(i, i + 1) == "&&"
      or code:sub(i, i + 1) == "||"
      or c == "="
      or c == ">"
      or c == "<"
      or c == "!"
      or c == "("
      or c == ")"
      or c == "," then
      local two = code:sub(i, i + 1)
      local text
      if two == ">=" or two == "<=" or two == "!=" or two == "==" or two == "&&" or two == "||" then
        text = two
      else
        text = c
      end
      push({ type = "op", text = text, line = line, s = i, e = i + #text - 1 })
      i = i + #text
    else
      return nil, { message = "unsupported in nvim-dataview v1: " .. c, line = line }
    end
  end
  push({ type = "eof", text = "<eof>", line = line, s = n + 1, e = n })
  return toks
end

---@param tok DqlToken
---@return DqlParseError
local function fail(tok)
  return { message = "unsupported in nvim-dataview v1: " .. tok.text, line = tok.line }
end

---@class DqlParser
local parser = {}

function parser:init(code, toks)
  self.code = code
  self.toks = toks
  self.pos = 1
end

---@return DqlToken
function parser:peek()
  return self.toks[self.pos]
end

---@return DqlToken
function parser:advance()
  local t = self.toks[self.pos]
  self.pos = self.pos + 1
  return t
end

---@param typ string
---@param text string|nil
---@return boolean
function parser:at(typ, text)
  local t = self:peek()
  return t.type == typ and (text == nil or t.text == text)
end

---@param typ string
---@param text string|nil
---@return DqlToken|nil
function parser:accept(typ, text)
  if self:at(typ, text) then
    return self:advance()
  end
  return nil
end

---@param typ string
---@param text string|nil
---@return DqlToken
function parser:expect(typ, text)
  local t = self:peek()
  if t.type ~= typ or (text ~= nil and t.text ~= text) then
    error(fail(t), 0)
  end
  return self:advance()
end

---@return table node
function parser:parse_or()
  local node = self:parse_and()
  while self:at("keyword", "OR") or self:at("op", "||") do
    self:advance()
    node = { kind = "binary", op = "or", left = node, right = self:parse_and() }
  end
  return node
end

---@return table node
function parser:parse_and()
  local node = self:parse_not()
  while self:at("keyword", "AND") or self:at("op", "&&") do
    self:advance()
    node = { kind = "binary", op = "and", left = node, right = self:parse_not() }
  end
  return node
end

---@return table node
function parser:parse_not()
  if self:at("keyword", "NOT") or self:at("op", "!") then
    self:advance()
    return { kind = "unary", op = "not", expr = self:parse_not() }
  end
  return self:parse_comparison()
end

local COMPARISON_OPS = {
  ["="] = true,
  ["=="] = true,
  ["!="] = true,
  [">"] = true,
  ["<"] = true,
  [">="] = true,
  ["<="] = true,
}

---@return table node
function parser:parse_comparison()
  local left = self:parse_primary()
  local t = self:peek()
  if t.type == "op" and COMPARISON_OPS[t.text] then
    self:advance()
    local right = self:parse_primary()
    -- Dataview alias: `==` behaves exactly like `=`
    local op = t.text == "==" and "=" or t.text
    return { kind = "binary", op = op, left = left, right = right }
  end
  return left
end

---@return table node
function parser:parse_primary()
  local t = self:peek()
  if t.type == "string" then
    self:advance()
    return { kind = "literal", value = t.value }
  end
  if t.type == "number" then
    self:advance()
    return { kind = "literal", value = t.value }
  end
  if t.type == "op" and t.text == "(" then
    self:advance()
    local inner = self:parse_or()
    self:expect("op", ")")
    return inner
  end
  if t.type == "name" then
    if LITERAL_NAMES[t.text] then
      self:advance()
      local low = t.text:lower()
      local value = nil
      if low == "true" then
        value = true
      elseif low == "false" then
        value = false
      end
      return { kind = "literal", value = value }
    end
    local next_tok = self.toks[self.pos + 1]
    if next_tok and next_tok.type == "op" and next_tok.text == "(" then
      self:advance() -- name
      self:advance() -- (
      local fname = t.text:lower()
      if not FUNCTIONS[fname] then
        error(fail(t), 0)
      end
      local args = { self:parse_or() }
      while self:accept("op", ",") do
        args[#args + 1] = self:parse_or()
      end
      self:expect("op", ")")
      local arity = fname == "contains" and 2 or 1
      if #args ~= arity then
        error({
          message = "unsupported in nvim-dataview v1: "
            .. fname .. " (expects " .. arity .. " argument(s))",
          line = t.line,
        }, 0)
      end
      return { kind = "call", name = fname, args = args }
    end
    self:advance()
    local path = {}
    for seg in t.text:gmatch("[^.]+") do
      path[#path + 1] = seg
    end
    return { kind = "path", path = path }
  end
  error(fail(t), 0)
end

--- Parse a whole DQL query (TABLE/LIST + FROM/WHERE/SORT/LIMIT clauses).
---@param code string
---@return table|nil ast
---@return DqlParseError|nil err
function M.parse(code)
  if type(code) ~= "string" then
    return nil, { message = "unsupported in nvim-dataview v1: <not a string>", line = 1 }
  end
  local toks, terr = tokenize(code)
  if not toks then
    return nil, terr
  end
  local p = setmetatable({}, { __index = parser })
  p:init(code, toks)

  local ok, ast = pcall(function()
    local first = p:peek()
    local head
    if first.type == "keyword" and first.text == "TABLE" then
      p:advance()
      local without_headings = false
      local without_id = false
      if p:at("keyword", "WITHOUT") then
        p:advance()
        if p:at("keyword", "HEADINGS") then
          p:advance()
          without_headings = true
        elseif p:peek().type == "name" and p:peek().text:upper() == "ID" then
          -- `TABLE WITHOUT ID`: Dataview drops the implicit File column. This
          -- engine never adds one, so the flag is accepted and matches the
          -- explicit-columns semantics (documented Partial).
          p:advance()
          without_id = true
        else
          error(fail(p:peek()), 0)
        end
      end
      local exprs = {}
      local t = p:peek()
      -- bare `TABLE` (no column list) is legal Dataview and defaults to a
      -- single file.link column; only parse expressions when the next token
      -- can actually start one (same rule as LIST).
      local starts_expr = t.type == "string"
        or t.type == "number"
        or (t.type == "name")
        or (t.type == "op" and (t.text == "(" or t.text == "!"))
        or (t.type == "keyword" and t.text == "NOT")
      if starts_expr then
        -- one column: expression [AS 别名]
        local function parse_col()
          local start_tok = p:peek()
          local e = p:parse_or()
          e.src = code:sub(start_tok.s, p.toks[p.pos - 1].e)
          if p:at("keyword", "AS") then
            p:advance()
            local alias_tok = p:peek()
            if alias_tok.type ~= "name" and alias_tok.type ~= "string" then
              error(fail(alias_tok), 0)
            end
            p:advance()
            e.as = alias_tok.type == "string" and alias_tok.value or alias_tok.text
          end
          return e
        end
        exprs[1] = parse_col()
        while p:accept("op", ",") do
          exprs[#exprs + 1] = parse_col()
        end
      end
      head = { kind = "table", exprs = exprs, without_headings = without_headings, without_id = without_id }
    elseif first.type == "keyword" and first.text == "LIST" then
      p:advance()
      local expr = nil
      local t = p:peek()
      local starts_expr = t.type == "string"
        or t.type == "number"
        or (t.type == "name")
        or (t.type == "op" and (t.text == "(" or t.text == "!"))
        or (t.type == "keyword" and t.text == "NOT")
      if starts_expr then
        local start_tok = p:peek()
        expr = p:parse_or()
        expr.src = code:sub(start_tok.s, p.toks[p.pos - 1].e)
      end
      head = { kind = "list", expr = expr }
    else
      error(fail(first), 0)
    end

    while not p:at("eof") do
      local c = p:peek()
      if c.type == "keyword" and c.text == "FROM" then
        if head.from then
          error(fail(c), 0)
        end
        p:advance()
        local src_tok = p:peek()
        if src_tok.type == "string" then
          p:advance()
          head.from = { kind = "literal", value = src_tok.value }
        elseif src_tok.type == "name" then
          p:advance()
          local path = {}
          for seg in src_tok.text:gmatch("[^.]+") do
            path[#path + 1] = seg
          end
          head.from = { kind = "path", path = path }
        else
          error(fail(src_tok), 0)
        end
      elseif c.type == "keyword" and c.text == "WHERE" then
        if head.where then
          error(fail(c), 0)
        end
        p:advance()
        head.where = p:parse_or()
      elseif c.type == "keyword" and c.text == "GROUP" then
        if head.group then
          error(fail(c), 0)
        end
        p:advance()
        p:expect("keyword", "BY")
        local keys = {}
        repeat
          keys[#keys + 1] = { expr = p:parse_or() }
        until not p:accept("op", ",")
        head.group = keys
      elseif c.type == "keyword" and c.text == "SORT" then
        if head.sort then
          error(fail(c), 0)
        end
        p:advance()
        local keys = {}
        repeat
          local key = { expr = p:parse_or(), dir = "asc" }
          if p:at("keyword", "ASC") then
            p:advance()
          elseif p:at("keyword", "DESC") then
            p:advance()
            key.dir = "desc"
          end
          keys[#keys + 1] = key
        until not p:accept("op", ",")
        head.sort = keys
      elseif c.type == "keyword" and c.text == "LIMIT" then
        if head.limit ~= nil then
          error(fail(c), 0)
        end
        p:advance()
        local num = p:peek()
        if num.type ~= "number" or num.value ~= math.floor(num.value) or num.value < 0 then
          error(fail(num), 0)
        end
        p:advance()
        head.limit = num.value
      else
        error(fail(c), 0)
      end
    end
    return head
  end)

  if ok then
    return ast, nil
  end
  if type(ast) == "table" and type(ast.message) == "string" then
    return nil, ast
  end
  -- unexpected internal error: still surface a structured parse failure
  return nil, { message = "unsupported in nvim-dataview v1: " .. tostring(ast), line = 1 }
end

return M
