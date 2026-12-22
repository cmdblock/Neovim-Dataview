-- DQL parser: MVP grammar (开发文档 §5.2) + structured "unsupported" errors.
local H = dofile("tests/harness.lua")
local parser = require("dataview.dql.parser")

---@param code string
---@return table ast
local function ok_ast(code)
  local ast, err = parser.parse(code)
  H.ok(ast, "parse failed for [" .. code .. "]: " .. tostring(err and err.message))
  return ast
end

---@param code string
---@return { message: string, line: integer } err
local function err_of(code)
  local ast, err = parser.parse(code)
  H.eq(ast, nil, "expected a parse failure for: " .. code)
  H.ok(err and err.message, "expected a structured error for: " .. code)
  return err
end

H.describe("dql.parser", function()
  H.it("parses a full TABLE query", function()
    local ast = ok_ast(
      'TABLE WITHOUT HEADINGS file.name, status FROM "10-Work" '
        .. 'WHERE priority >= 2 AND status = "todo" '
        .. "SORT priority DESC, file.name ASC LIMIT 10"
    )
    H.eq(ast.kind, "table")
    H.eq(ast.without_headings, true)
    H.eq(#ast.exprs, 2)
    H.eq(ast.exprs[1].src, "file.name")
    H.eq(ast.exprs[2].src, "status")
    H.eq(ast.from.kind, "literal")
    H.eq(ast.from.value, "10-Work")
    H.ok(ast.where, "WHERE node expected")
    H.eq(#ast.sort, 2)
    H.eq(ast.sort[1].dir, "desc")
    H.eq(ast.sort[2].dir, "asc")
    H.eq(ast.limit, 10)
  end)

  H.it("parses a minimal TABLE with defaults", function()
    local ast = ok_ast("TABLE file.name")
    H.eq(ast.kind, "table")
    H.eq(ast.without_headings, false)
    H.eq(ast.from, nil)
    H.eq(ast.where, nil)
    H.eq(ast.sort, nil)
    H.eq(ast.limit, nil)
    H.eq(#ast.exprs, 1)
    -- bare TABLE (no columns) is legal and yields an empty expression list
    local bare = ok_ast("TABLE")
    H.eq(bare.kind, "table")
    H.eq(#bare.exprs, 0)
    local bare_from = ok_ast('TABLE\nFROM "10-Work/UP 主/自己视频文案"\nWHERE status = "todo"')
    H.eq(bare_from.kind, "table")
    H.eq(#bare_from.exprs, 0)
    H.eq(bare_from.from.value, "10-Work/UP 主/自己视频文案")
    H.ok(bare_from.where, "WHERE node expected")
  end)

  H.it("parses LIST with and without an expression", function()
    local a = ok_ast("LIST")
    H.eq(a.kind, "list")
    H.eq(a.expr, nil)
    local b = ok_ast('LIST file.link WHERE status = "todo"')
    H.eq(b.kind, "list")
    H.eq(b.expr.kind, "path")
    H.eq(b.expr.path, { "file", "link" })
    H.ok(b.where, "WHERE node expected")
  end)

  H.it("parses FROM as a folder string or a dotted path", function()
    local a = ok_ast('LIST FROM "sub"')
    H.eq(a.from.kind, "literal")
    H.eq(a.from.value, "sub")
    local b = ok_ast("LIST FROM this.file.folder")
    H.eq(b.from.kind, "path")
    H.eq(b.from.path, { "this", "file", "folder" })
    local c = ok_ast('TABLE file.name FROM ""')
    H.eq(c.from.kind, "literal")
    H.eq(c.from.value, "")
  end)

  H.it("parses WHERE boolean structure with parens", function()
    local ast = ok_ast('TABLE x WHERE NOT (status = "done" OR contains(file.name, "y"))')
    H.eq(ast.where.kind, "unary")
    H.eq(ast.where.expr.kind, "binary")
    H.eq(ast.where.expr.op, "or")
    H.eq(ast.where.expr.left.kind, "binary")
    H.eq(ast.where.expr.left.op, "=")
    H.eq(ast.where.expr.right.kind, "call")
    H.eq(ast.where.expr.right.name, "contains")
    H.eq(#ast.where.expr.right.args, 2)
  end)

  H.it("accepts Dataview operator aliases and case-insensitive keywords", function()
    local ast = ok_ast('table x from "a" where !contains(file.name, "y") and a == 1 || b != 2')
    H.eq(ast.kind, "table")
    H.eq(ast.from.kind, "literal")
    H.eq(ast.from.value, "a")
    H.eq(ast.where.kind, "binary")
    H.eq(ast.where.op, "or") -- || is OR
    H.eq(ast.where.left.kind, "binary")
    H.eq(ast.where.left.op, "and") -- lowercase `and`
    H.eq(ast.where.left.left.kind, "unary")
    H.eq(ast.where.left.left.op, "not") -- ! is NOT
    H.eq(ast.where.left.right.kind, "binary")
    H.eq(ast.where.left.right.op, "=") -- == normalized to =
    H.eq(ast.where.right.op, "!=")
    -- mixed-case clause keywords
    local m = ok_ast('TaBlE x FrOm "b" WhErE a = 1 SoRt x LiMiT 3')
    H.eq(m.kind, "table")
    H.eq(m.limit, 3)
  end)

  H.it("parses multi-key SORT with default ASC", function()
    local ast = ok_ast("TABLE x SORT file.name, priority DESC")
    H.eq(#ast.sort, 2)
    H.eq(ast.sort[1].dir, "asc")
    H.eq(ast.sort[2].dir, "desc")
    H.eq(ast.sort[1].expr.kind, "path")
    H.eq(ast.sort[2].expr.kind, "path")
  end)

  H.it("rejects everything outside the v1 subset", function()
    local e = err_of("TABLE x GROUP BY y")
    H.ok(e.message:find("unsupported in nvim-dataview v1: GROUP", 1, true), e.message)
    local e2 = err_of("TABLE x FLATTEN y")
    H.ok(e2.message:find("unsupported in nvim-dataview v1: FLATTEN", 1, true), e2.message)
    local e3 = err_of('LIST file.name WHERE matches(file.name, "a")')
    H.ok(e3.message:find("unsupported in nvim-dataview v1: matches", 1, true), e3.message)
    -- tag literals are not part of the v1 WHERE subset
    local e5 = err_of("TABLE x WHERE tags = #work")
    H.ok(e5.message:find("unsupported in nvim-dataview v1: #work", 1, true), e5.message)
  end)

  H.it("reports the failing line", function()
    local e = err_of("TABLE x\nWHERE y\nGROUP BY z")
    H.eq(e.line, 3)
    local e2 = err_of("TABLE x\nWHERE y = ")
    H.ok(e2.line >= 2, "expected line >= 2, got " .. tostring(e2.line))
  end)

  H.it("rejects unterminated strings and bad LIMIT values", function()
    local e = err_of('TABLE x FROM "abc')
    H.ok(e.message:find("unterminated string", 1, true), e.message)
    local e2 = err_of("TABLE x LIMIT -1")
    H.ok(e2.message:find("unsupported in nvim-dataview v1: -1", 1, true), e2.message)
    local e3 = err_of("TABLE x LIMIT 1.5")
    H.ok(e3.message:find("unsupported in nvim-dataview v1: 1.5", 1, true), e3.message)
  end)

  H.it("rejects duplicated clauses", function()
    local e = err_of("TABLE x WHERE a = 1 WHERE b = 2")
    H.ok(e.message:find("unsupported in nvim-dataview v1: WHERE", 1, true), e.message)
    local e2 = err_of("TABLE x LIMIT 1 LIMIT 2")
    H.ok(e2.message:find("unsupported in nvim-dataview v1: LIMIT", 1, true), e2.message)
    local e3 = err_of('LIST FROM "a" FROM "b"')
    H.ok(e3.message:find("unsupported in nvim-dataview v1: FROM", 1, true), e3.message)
  end)

  H.it("rejects non-string input", function()
    local ast, err = parser.parse(nil)
    H.eq(ast, nil)
    H.ok(err.message:find("unsupported in nvim-dataview v1", 1, true), err.message)
  end)
end)
