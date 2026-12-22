-- Renderer entry: dispatch a protocol.md §4 Result to the type-specific
-- renderers, merge `document` blocks (blank line between blocks) and enforce
-- the 2000-line truncation cap.
local list = require("dataview.renderer.list")
local task = require("dataview.renderer.task")
local table_renderer = require("dataview.renderer.table")
local text = require("dataview.renderer.text")

local M = {}

--- Default maximum rendered lines before truncation.
M.MAX_LINES = 2000

---@class RenderedResult
---@field lines string[] 1-based display lines
---@field jumpmap table<integer, string> line number -> vault-relative path
---@field hl { line: integer, group: string }[]

---@param res table single block Result
---@return RenderedBlock
local function render_block(res)
  if type(res) ~= "table" or type(res.type) ~= "string" then
    return text.render_error({ text = "dataview: invalid result value" })
  end
  local t = res.type
  if t == "table" then
    return table_renderer.render(res)
  end
  if t == "list" then
    return list.render(res)
  end
  if t == "task" then
    return task.render(res)
  end
  if t == "header" then
    return text.render_header(res)
  end
  if t == "paragraph" then
    return text.render_paragraph(res)
  end
  if t == "span" then
    return text.render_span(res)
  end
  if t == "json" then
    return text.render_json(res)
  end
  if t == "error" then
    return text.render_error(res)
  end
  return text.render_error({ text = "dataview: unknown result type: " .. tostring(t) })
end

---@param res table
---@return RenderedResult
local function render_document(res)
  local lines, jumpmap, hl = {}, {}, {}
  local blocks = res.blocks or {}
  if #blocks == 0 then
    lines[1] = ""
    return { lines = lines, jumpmap = jumpmap, hl = hl }
  end
  for i, block in ipairs(blocks) do
    if i > 1 then
      lines[#lines + 1] = ""
    end
    local rendered = render_block(block)
    local offset = #lines
    for _, l in ipairs(rendered.lines) do
      lines[#lines + 1] = l
    end
    for ln, path in pairs(rendered.jumpmap) do
      jumpmap[offset + ln] = path
    end
    for _, h in ipairs(rendered.hl) do
      hl[#hl + 1] = { line = offset + h.line, group = h.group }
    end
  end
  return { lines = lines, jumpmap = jumpmap, hl = hl }
end

--- Render any Result into display lines + jumpmap + highlights, truncating at
--- `opts.max_lines` (default 2000) with a "… truncated (N more rows)" notice.
---@param result table|nil
---@param opts { max_lines: integer }|nil
---@return RenderedResult
function M.render(result, opts)
  opts = opts or {}
  local max_lines = opts.max_lines or M.MAX_LINES
  local rendered
  if type(result) ~= "table" or type(result.type) ~= "string" then
    rendered = text.render_error({ text = "dataview: no result" })
  elseif result.type == "document" then
    rendered = render_document(result)
  else
    rendered = render_block(result)
  end
  local lines, jumpmap, hl = rendered.lines, rendered.jumpmap, rendered.hl
  if #lines > max_lines then
    local kept = max_lines - 1
    local removed = #lines - kept
    local new_lines = {}
    for i = 1, kept do
      new_lines[i] = lines[i]
    end
    new_lines[kept + 1] = string.format("… truncated (%d more rows)", removed)
    local new_jump = {}
    for ln, path in pairs(jumpmap) do
      if ln <= kept then
        new_jump[ln] = path
      end
    end
    local new_hl = {}
    for _, h in ipairs(hl) do
      if h.line <= kept then
        new_hl[#new_hl + 1] = h
      end
    end
    new_hl[#new_hl + 1] = { line = kept + 1, group = "DataviewDelimiter" }
    lines, jumpmap, hl = new_lines, new_jump, new_hl
  end
  return { lines = lines, jumpmap = jumpmap, hl = hl }
end

return M
