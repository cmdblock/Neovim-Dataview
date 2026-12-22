-- Frontmatter extraction: locate the leading `---` block, pre-normalize simple
-- flow collections (the vendored YAML parser only accepts empty [] / {}),
-- parse with dataview.vendor.yaml, normalize date strings to {type="date"}
-- markers, and drop the conflicting top-level `file` key.
-- Parse failures never raise: they yield empty fields plus a warning list.
local y = require("dataview.vendor.yaml")

local M = {}

---@param s string
---@return string[]|nil items nil when quotes are unbalanced (let YAML report it)
local function split_flow_items(s)
  local items, buf, q = {}, {}, nil
  for i = 1, #s do
    local c = s:sub(i, i)
    if q then
      buf[#buf + 1] = c
      if c == q then
        q = nil
      end
    elseif c == '"' or c == "'" then
      q = c
      buf[#buf + 1] = c
    elseif c == "," then
      items[#items + 1] = table.concat(buf)
      buf = {}
    else
      buf[#buf + 1] = c
    end
  end
  if q then
    return nil
  end
  items[#items + 1] = table.concat(buf)
  return items
end

--- Rewrite simple flow collections into block form so the vendored YAML
--- parser (which only supports empty `[]` / `{}`) can read them.
--- Nested flow collections are left untouched so yaml.parse reports a clear
--- error instead of silently approximating.
---@param lines string[]
---@return string[]
local function pre_normalize(lines)
  local out = {}
  for _, line in ipairs(lines) do
    local converted = nil
    if not line:match("^%s*%-") then
      local indent, key, rest, comment =
        line:match("^(%s*)([^%s:#][^:]*):%s*(%b[])(.*)$")
      -- comment holds the trailing tail: empty or a `# ...` comment only
      if indent and rest and (comment == "" or comment:match("^%s*#")) then
        if rest == "[]" then
          converted = { line }
        else
          local items = split_flow_items(rest:sub(2, -2))
          local ok_items = items ~= nil
          if ok_items then
            for _, it in ipairs(items) do
              local t = it:match("^%s*(.-)%s*$") or ""
              if t == "" or t:find("[", 1, true) or t:find("{", 1, true) then
                ok_items = false
                break
              end
            end
          end
          if ok_items then
            converted = { indent .. key .. ":" .. comment }
            for _, it in ipairs(items) do
              local t = it:match("^%s*(.-)%s*$") or ""
              if t ~= "" then
                converted[#converted + 1] = indent .. "  - " .. t
              end
            end
          end
        end
      end
      if not converted then
        local map_indent, map_key, map_rest, map_comment =
          line:match("^(%s*)([^%s:#][^:]*):%s*(%b{})(.*)$")
        -- map_comment holds the trailing tail: empty or a `# ...` comment only
        if map_indent and map_rest and (map_comment == "" or map_comment:match("^%s*#")) then
          if map_rest == "{}" then
            converted = { line }
          else
            local items = split_flow_items(map_rest:sub(2, -2))
            local ok_items = items ~= nil
            if ok_items then
              for _, it in ipairs(items) do
                local t = it:match("^%s*(.-)%s*$") or ""
                if t == "" or not t:find(":", 1, true) or t:find("[", 1, true) or t:find("{", 1, true) then
                  ok_items = false
                  break
                end
              end
            end
            if ok_items then
              converted = { map_indent .. map_key .. ":" .. map_comment }
              for _, it in ipairs(items) do
                local t = it:match("^%s*(.-)%s*$") or ""
                if t ~= "" then
                  converted[#converted + 1] = map_indent .. "  " .. t
                end
              end
            end
          end
        end
      end
    end
    if converted then
      for _, l in ipairs(converted) do
        out[#out + 1] = l
      end
    else
      out[#out + 1] = line
    end
  end
  return out
end

--- Date patterns per protocol.md §3.2 (full-string match).
local DATE_ONLY = "^%d%d%d%d%-%d%d%-%d%d$"
local DATE_TIME = "^%d%d%d%d%-%d%d%-%d%d[T ]%d%d:%d%d:%d%d$"
local DATE_TIME_SHORT = "^%d%d%d%d%-%d%d%-%d%d[T ]%d%d:%d%d$"

---@param v string
---@return boolean
local function is_date_string(v)
  return v:match(DATE_ONLY) ~= nil or v:match(DATE_TIME) ~= nil or v:match(DATE_TIME_SHORT) ~= nil
end

--- Recursively convert date-like strings to { type="date", value=... } markers
--- (space between date and time normalized to `T`).
---@param value any
---@return any
local function normalize_dates(value)
  if type(value) == "string" and is_date_string(value) then
    local iso = value
    if iso:sub(11, 11) == " " then
      iso = iso:sub(1, 10) .. "T" .. iso:sub(12)
    end
    return { type = "date", value = iso }
  end
  if type(value) == "table" then
    local mt = getmetatable(value)
    for k, v in pairs(value) do
      value[k] = normalize_dates(v)
    end
    setmetatable(value, mt)
  end
  return value
end

--- Extract frontmatter fields from full file lines.
---@param lines string[] file lines
---@return table fields empty table when absent/invalid
---@return string[] warnings human-readable issues (for :DataviewInfo)
function M.extract(lines)
  local warnings = {}
  if type(lines) ~= "table" or #lines == 0 then
    return {}, warnings
  end
  if not lines[1]:match("^%-%-%-%s*$") then
    return {}, warnings
  end
  local close_idx
  for i = 2, #lines do
    if lines[i]:match("^%-%-%-%s*$") or lines[i]:match("^%.%.%.%s*$") then
      close_idx = i
      break
    end
  end
  if not close_idx then
    return {}, { "frontmatter: unterminated block (missing closing ---)" }
  end
  if close_idx == 2 then
    return {}, warnings
  end
  local content = {}
  for i = 2, close_idx - 1 do
    content[#content + 1] = lines[i]
  end
  local normalized = pre_normalize(content)
  local ok, data, err = pcall(y.parse, table.concat(normalized, "\n"))
  if not ok then
    return {}, { "frontmatter: " .. tostring(data) }
  end
  if not data then
    return {}, { "frontmatter: " .. tostring(err) }
  end
  if type(data) ~= "table" then
    return {}, { "frontmatter: top level is not a mapping" }
  end
  if vim.islist(data) and #data > 0 then
    return {}, { "frontmatter: top level is a sequence, not a mapping" }
  end
  if data.file ~= nil then
    data.file = nil
    warnings[#warnings + 1] = "frontmatter: key 'file' dropped (namespace conflict)"
  end
  normalize_dates(data)
  return data, warnings
end

return M
