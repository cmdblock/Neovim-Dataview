-- Frontmatter extraction (core/frontmatter): scalar types, date markers,
-- flow-collection pre-normalization, warnings instead of raised errors.
local H = dofile("tests/harness.lua")
local fm = require("dataview.core.frontmatter")

---@param lines string[]
---@return table fields, string[] warnings
local function extract(lines)
  return fm.extract(lines)
end

H.describe("core.frontmatter", function()
  H.it("returns empty fields when there is no frontmatter", function()
    local fields, warnings = extract({ "# title", "body" })
    H.eq(fields, {})
    H.eq(warnings, {})
    H.eq(extract({}), {})
    H.eq(extract(nil), {})
  end)

  H.it("parses scalar types", function()
    local fields = extract({
      "---",
      "title: Hello World",
      "count: 3",
      "ratio: 2.5",
      "done: true",
      "off: false",
      "nothing: null",
      "---",
      "body",
    })
    H.eq(fields.title, "Hello World")
    H.eq(fields.count, 3)
    H.eq(fields.ratio, 2.5)
    H.eq(fields.done, true)
    H.eq(fields.off, false)
    H.ok(fields.nothing == nil or fields.nothing == vim.NIL, "null -> empty value")
  end)

  H.it("normalizes date strings to protocol markers", function()
    local fields = extract({
      "---",
      "due: 2026-11-13",
      "at: 2026-11-13 10:30",
      "iso: 2026-11-13T10:30:05",
      "---",
    })
    H.eq(fields.due, { type = "date", value = "2026-11-13" })
    H.eq(fields.at, { type = "date", value = "2026-11-13T10:30" })
    H.eq(fields.iso, { type = "date", value = "2026-11-13T10:30:05" })
  end)

  H.it("keeps non-date strings untouched", function()
    local fields = extract({ "---", "version: 2026-11", "name: 123abc", "---" })
    H.eq(fields.version, "2026-11")
    H.eq(fields.name, "123abc")
  end)

  H.it("pre-normalizes simple flow sequences", function()
    local fields, warnings = extract({
      "---",
      'tags: [a, "b", 中文]',
      "empty: []",
      "---",
    })
    H.eq(warnings, {})
    H.eq(#fields.tags, 3)
    H.eq(fields.tags[1], "a")
    H.eq(fields.tags[2], "b")
    H.eq(fields.tags[3], "中文")
    H.eq(#fields.empty, 0)
  end)

  H.it("pre-normalizes simple flow maps", function()
    local fields, warnings = extract({ "---", "obj: {a: 1, b: two}", "---" })
    H.eq(warnings, {})
    H.eq(fields.obj.a, 1)
    H.eq(fields.obj.b, "two")
    H.eq(extract({ "---", "obj: {}", "---" }).obj, {})
  end)

  H.it("drops the conflicting top-level file key with a warning", function()
    local fields, warnings = extract({ "---", "file: should-drop", "keep: yes", "---" })
    H.eq(fields.file, nil)
    H.eq(fields.keep, true) -- YAML 1.1 yes -> true
    local found = false
    for _, w in ipairs(warnings) do
      if w:find("file", 1, true) and w:find("dropped", 1, true) then
        found = true
      end
    end
    H.ok(found, "expected a 'file' drop warning, got " .. vim.inspect(warnings))
  end)

  H.it("reports parse failures as warnings, never raises", function()
    -- non-empty flow collection: the vendored YAML parser rejects it explicitly
    local fields, warnings = extract({ "---", "bad: [unclosed", "---", "body" })
    H.eq(fields, {})
    H.ok(#warnings > 1 or (warnings[1] and warnings[1]:find("frontmatter", 1, true)), vim.inspect(warnings))
    -- nested flow collections are left to the YAML parser (explicit error)
    local f2, w2 = extract({ "---", "obj: {a: {b: 1}}", "---" })
    H.eq(f2.obj, nil)
    H.ok(#w2 > 0, "expected a warning for nested flow")
    -- unterminated block
    local _, w3 = extract({ "---", "a: 1" })
    H.ok(w3[1] and w3[1]:find("unterminated", 1, true), vim.inspect(w3))
  end)

  H.it("handles empty frontmatter blocks", function()
    local fields, warnings = extract({ "---", "---", "body" })
    H.eq(fields, {})
    H.eq(warnings, {})
  end)
end)
