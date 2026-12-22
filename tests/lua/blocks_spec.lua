-- Fenced code block detection (core/blocks): fence_ranges + find().
local H = dofile("tests/harness.lua")
local blocks = require("dataview.core.blocks")

---@param lines string[]
---@return integer bufnr
local function buf_with(lines)
  local b = vim.api.nvim_create_buf(true, false)
  vim.api.nvim_buf_set_lines(b, 0, -1, false, lines)
  return b
end

H.describe("core.blocks", function()
  H.it("finds the dataview block under the cursor", function()
    local b = buf_with({
      "# note",
      "```dataview",
      "TABLE file.name",
      'FROM ""',
      "```",
      "tail",
    })
    local blk = blocks.find(b, 2) -- 0-based row of "TABLE file.name"
    H.ok(blk, "expected a block under the cursor")
    H.eq(blk.lang, "dataview")
    H.eq(blk.info, "dataview")
    H.eq(blk.lines, { "TABLE file.name", 'FROM ""' })
    H.eq(blk.start_row, 1)
    H.eq(blk.end_row, 4)
    vim.api.nvim_buf_delete(b, { force = true })
  end)

  H.it("returns nil outside dataview blocks", function()
    local b = buf_with({ "plain", "```lua", "x = 1", "```" })
    H.eq(blocks.find(b, 0), nil)
    H.eq(blocks.find(b, 1), nil)
    vim.api.nvim_buf_delete(b, { force = true })
  end)

  H.it("recognizes dataviewjs behind ~~~ fences", function()
    local b = buf_with({ "~~~dataviewjs", "dv.table(1)", "~~~" })
    local blk = blocks.find(b, 1)
    H.ok(blk, "expected a dataviewjs block")
    H.eq(blk.lang, "dataviewjs")
    H.eq(blk.lines, { "dv.table(1)" })
    H.eq(blk.start_row, 0)
    H.eq(blk.end_row, 2)
    vim.api.nvim_buf_delete(b, { force = true })
  end)

  H.it("keeps extra info string after the language", function()
    local b = buf_with({ "```dataview   limit=5", "TABLE x", "```" })
    local blk = blocks.find(b, 1)
    H.ok(blk)
    H.eq(blk.lang, "dataview")
    H.eq(blk.info, "dataview   limit=5")
    vim.api.nvim_buf_delete(b, { force = true })
  end)

  H.it("treats an unclosed block as running to EOF", function()
    local b = buf_with({ "```dataview", "TABLE x" })
    local blk = blocks.find(b, 1)
    H.ok(blk)
    H.eq(blk.lines, { "TABLE x" })
    H.eq(blk.start_row, 0)
    H.eq(blk.end_row, 1)
    vim.api.nvim_buf_delete(b, { force = true })
  end)

  H.it("finds each of two sequential blocks", function()
    local b = buf_with({
      "```dataview",
      "TABLE a",
      "```",
      "```dataviewjs",
      "dv.list(1)",
      "```",
    })
    H.eq(blocks.find(b, 1).lang, "dataview")
    local second = blocks.find(b, 4)
    H.ok(second)
    H.eq(second.lang, "dataviewjs")
    H.eq(second.start_row, 3)
    H.eq(second.end_row, 5)
    vim.api.nvim_buf_delete(b, { force = true })
  end)

  H.it("reports fence ranges for the index layer", function()
    local ranges = blocks.fence_ranges({ "intro #keep", "```", "#inner", "```", "tail #nope" })
    H.eq(#ranges, 1)
    H.eq(ranges[1].start, 2)
    H.eq(ranges[1].finish, 4)
    -- a shorter inner fence does not close a longer opening fence
    local r2 = blocks.fence_ranges({ "````", "```", "x", "````" })
    H.eq(#r2, 1)
    H.eq(r2[1].start, 1)
    H.eq(r2[1].finish, 4)
    -- no fences at all
    H.eq(#blocks.fence_ranges({ "a", "b" }), 0)
  end)

  H.it("tolerates the cursor on the adjacent blank line above/below a block", function()
    -- single block: blank line directly below the closing fence
    local b = buf_with({
      "```dataview",
      "TABLE a",
      "```",
      "",
    })
    local blk = blocks.find(b, 3)
    H.ok(blk, "expected tolerance below the closing fence")
    H.eq(blk.lang, "dataview")
    -- between two blocks: the block BELOW wins
    local b2 = buf_with({
      "```dataview",
      "TABLE a",
      "```",
      "",
      "```dataviewjs",
      "dv.list(1)",
      "```",
    })
    local between = blocks.find(b2, 3)
    H.eq(between.lang, "dataviewjs", "block below the cursor wins between two blocks")
    -- above the opening fence
    local b3 = buf_with({ "", "```dataview", "TABLE a", "```" })
    local above = blocks.find(b3, 0)
    H.ok(above)
    H.eq(above.lang, "dataview")
    vim.api.nvim_buf_delete(b, { force = true })
    vim.api.nvim_buf_delete(b2, { force = true })
    vim.api.nvim_buf_delete(b3, { force = true })
  end)

  H.it("all() lists every dataview block with its line range", function()
    local b = buf_with({
      "```dataview",
      "TABLE a",
      "```",
      "```dataviewjs",
      "dv.list(1)",
      "```",
    })
    local all = blocks.all(b)
    H.eq(#all, 2)
    H.eq(all[1].lang, "dataview")
    H.eq(all[1].start_row, 0)
    H.eq(all[1].end_row, 2)
    H.eq(all[2].lang, "dataviewjs")
    H.eq(all[2].start_row, 3)
    H.eq(all[2].end_row, 5)
    vim.api.nvim_buf_delete(b, { force = true })
  end)
end)
