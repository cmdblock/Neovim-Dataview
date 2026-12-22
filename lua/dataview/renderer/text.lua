-- Shared cell/text rendering helpers for all Result types (protocol.md §4).
local M = {}

---@param v any
---@return boolean
local function is_list(v)
  local mt = getmetatable(v)
  if mt and mt.__is_array then
    return true
  end
  return #v > 0
end

--- Render one protocol Cell (§4.1) to display text. Arrays join as "a, b"
--- (recursively, skipping nulls); typed cells (date/link/duration/task/json)
--- use their canonical display field.
---@param cell any
---@return string
function M.cell_to_text(cell)
  if cell == nil or cell == vim.NIL then
    return ""
  end
  local t = type(cell)
  if t == "string" then
    return cell
  end
  if t == "number" then
    if cell == math.floor(cell) and math.abs(cell) < 1e15 then
      return string.format("%d", cell)
    end
    return tostring(cell)
  end
  if t == "boolean" then
    return cell and "true" or "false"
  end
  if t ~= "table" then
    return tostring(cell)
  end
  local ct = cell.type
  if ct == "date" then
    return tostring(cell.value or "")
  end
  if ct == "link" then
    -- Obsidian-style wikilink display: [[name]] (path used when no display)
    return "[[" .. tostring(cell.display or cell.path or "") .. "]]"
  end
  if ct == "duration" then
    return tostring(cell.display or cell.value or "")
  end
  if ct == "task" then
    return tostring(cell.text or "")
  end
  if ct == "json" then
    return tostring(cell.text or "")
  end
  if is_list(cell) then
    local parts = {}
    for _, item in ipairs(cell) do
      if item ~= nil and item ~= vim.NIL then
        parts[#parts + 1] = M.cell_to_text(item)
      end
    end
    return table.concat(parts, ", ")
  end
  local ok, js = pcall(vim.json.encode, cell)
  return ok and js or tostring(cell)
end

--- Multi-line cells display as first line + "…" (renderer contract).
---@param s string
---@return string
function M.first_line(s)
  local nl = s:find("\n", 1, true)
  if nl then
    return s:sub(1, nl - 1) .. "…"
  end
  return s
end

--- Split text into display lines.
---@param s string
---@return string[]
function M.split_lines(s)
  local out = {}
  for line in (s .. "\n"):gmatch("(.-)\n") do
    out[#out + 1] = line
  end
  if #out == 0 then
    out[1] = ""
  end
  return out
end

---@class RenderedBlock
---@field lines string[]
---@field jumpmap table<integer, string>
---@field hl { line: integer, group: string }[]

---@return RenderedBlock
function M.empty()
  return { lines = {}, jumpmap = {}, hl = {} }
end

--- `header` Result: `#`*level prefix.
---@param res table
---@return RenderedBlock
function M.render_header(res)
  local level = math.max(1, math.min(6, tonumber(res.level) or 1))
  return {
    lines = { string.rep("#", level) .. " " .. tostring(res.text or "") },
    jumpmap = {},
    hl = { { line = 1, group = "DataviewHeader" } },
  }
end

--- `paragraph` Result: verbatim, newline-split.
---@param res table
---@return RenderedBlock
function M.render_paragraph(res)
  return { lines = M.split_lines(tostring(res.text or "")), jumpmap = {}, hl = {} }
end

--- `span` Result: verbatim text.
---@param res table
---@return RenderedBlock
function M.render_span(res)
  return { lines = M.split_lines(tostring(res.text or "")), jumpmap = {}, hl = {} }
end

--- `json` Result: raw JSON text.
---@param res table
---@return RenderedBlock
function M.render_json(res)
  return { lines = M.split_lines(tostring(res.text or "")), jumpmap = {}, hl = {} }
end

--- `error` Result: single red line.
---@param res table
---@return RenderedBlock
function M.render_error(res)
  local text = tostring(res.text or "error"):gsub("%s*[\r\n]+%s*", " ")
  return {
    lines = { text },
    jumpmap = {},
    hl = { { line = 1, group = "DataviewError" } },
  }
end

return M
