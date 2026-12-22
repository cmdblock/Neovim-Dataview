-- Fenced code block detection: find the ``` / ~~~ block (lang dataview or
-- dataviewjs) enclosing a given cursor row inside a buffer.
local M = {}

---@class DataviewBlock
---@field lang string "dataview" | "dataviewjs" (lowercased)
---@field info string raw info string after the opening fence (e.g. 'dataview some="x"')
---@field lines string[] code lines between the fences
---@field start_row integer 0-based row of the opening fence
---@field end_row integer 0-based row of the closing fence (or last row when unclosed)

--- Match an opening/closing fence marker.
--- Returns fence_char, fence_len, rest_of_line for a fence line, else nil.
---@param line string
---@return string|nil ch, integer|nil len, string|nil rest
local function fence_of(line)
  local ticks = line:match("^%s*(`+)")
  if ticks then
    return "`", #ticks, line:sub(line:find("`", 1, true) + #ticks)
  end
  local tildes = line:match("^%s*(~~~+)")
  if tildes then
    return "~", #tildes, line:sub(line:find("~", 1, true) + #tildes)
  end
  return nil
end

--- All fenced regions in `lines` (1-based, inclusive), skipping nested content.
--- Used by the index layer to ignore tags/links/tasks inside code fences.
---@param lines string[]
---@return { start: integer, finish: integer }[] ranges
function M.fence_ranges(lines)
  local ranges = {}
  local i = 1
  while i <= #lines do
    local ch, len = fence_of(lines[i])
    if ch then
      local close = nil
      for j = i + 1, #lines do
        local cch, clen, crest = fence_of(lines[j])
        if cch == ch and clen >= len and crest and crest:match("^%s*$") then
          close = j
          break
        end
      end
      if not close then
        close = #lines
      end
      ranges[#ranges + 1] = { start = i, finish = close }
      i = close + 1
    else
      i = i + 1
    end
  end
  return ranges
end

--- Find the dataview/dataviewjs fenced block enclosing `row`.
---@param bufnr integer buffer handle
---@param row integer 0-based cursor row
---@return DataviewBlock|nil block nil when the cursor is outside such a block
function M.find(bufnr, row)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local best = nil
  local i = 1
  while i <= #lines do
    local ch, len, rest = fence_of(lines[i])
    if ch then
      local close, unclosed = nil, false
      for j = i + 1, #lines do
        local cch, clen, crest = fence_of(lines[j])
        if cch == ch and clen >= len and crest and crest:match("^%s*$") then
          close = j
          break
        end
      end
      if not close then
        close = #lines
        unclosed = true
      end
      local info = (rest or ""):match("^%s*(.-)%s*$") or ""
      local first = info:match("^(%S+)")
      local lang = first and first:lower() or ""
      if lang == "dataview" or lang == "dataviewjs" then
        local start0, end0 = i - 1, close - 1
        if row >= start0 and row <= end0 then
          if not best or start0 > best.start_row then
            local body = {}
            for k = i + 1, (unclosed and #lines or close - 1) do
              body[#body + 1] = lines[k]
            end
            best = {
              lang = lang,
              info = info,
              lines = body,
              start_row = start0,
              end_row = end0,
            }
          end
        end
      end
      i = close + 1
    else
      i = i + 1
    end
  end
  return best
end

return M
