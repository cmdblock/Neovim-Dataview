-- NDJSON codec + request constructors (core/protocol, docs/protocol.md §1–2).
local H = dofile("tests/harness.lua")
local protocol = require("dataview.core.protocol")

H.describe("core.protocol", function()
  H.it("assigns unique request ids", function()
    local a = protocol.next_id("q")
    local b = protocol.next_id("q")
    H.ok(a:match("^q%-%d+$"), "unexpected id: " .. a)
    H.ok(b:match("^q%-%d+$"), "unexpected id: " .. b)
    H.ok(a ~= b, "ids must be unique")
    H.ok(protocol.next_id():match("^q%-%d+$"), "default prefix is q")
  end)

  H.it("encodes one NDJSON line and round-trips", function()
    local line, err = protocol.encode({ protocol = 1, request_id = "q-1", type = "hello" })
    H.ok(line, tostring(err))
    H.eq(line:sub(-1), "\n")
    H.eq(line:sub(1, -2):find("\n", 1, true), nil, "payload must be a single line")
    local obj = protocol.decode((line:gsub("\n", "")))
    H.ok(obj, "decode failed")
    H.eq(obj.type, "hello")
    H.eq(obj.protocol, 1)
    H.eq(obj.request_id, "q-1")
  end)

  H.it("rejects oversized requests", function()
    local line, err = protocol.encode({ blob = string.rep("a", 100) }, 16)
    H.eq(line, nil)
    H.eq(err, "request too large")
    H.eq(protocol.MAX_REQUEST_BYTES, 33554432)
  end)

  H.it("reports encode failures", function()
    local line, err = protocol.encode({ bad = function() end })
    H.eq(line, nil)
    H.ok(type(err) == "string" and err:find("encode failed", 1, true), tostring(err))
  end)

  H.it("rejects invalid response lines", function()
    local obj, err = protocol.decode("{not json")
    H.eq(obj, nil)
    H.ok(err:find("invalid JSON", 1, true), tostring(err))
    local obj2, err2 = protocol.decode("[1,2]")
    H.eq(obj2, nil)
    H.ok(err2:find("expected an object", 1, true), tostring(err2))
  end)

  H.it("builds hello / execute_dataviewjs / shutdown requests", function()
    local h = protocol.hello()
    H.eq(h.protocol, 1)
    H.eq(h.request_id, "h1")
    H.eq(h.type, "hello")

    local q = protocol.execute_dataviewjs({
      context = { vault_root = "D:/notes", current_file = "a.md" },
      pages = {},
      code = "dv.list(1)",
      limits = { timeout_ms = 100, max_output_bytes = 1000 },
    })
    H.eq(q.protocol, 1)
    H.ok(q.request_id:match("^q%-%d+$"), "unexpected id: " .. tostring(q.request_id))
    H.ok(q.request_id ~= "h1", "query id must not collide with hello")
    H.eq(q.type, "execute_dataviewjs")
    H.eq(q.context.vault_root, "D:/notes")
    H.eq(q.context.current_file, "a.md")
    H.eq(q.code, "dv.list(1)")
    H.eq(q.limits.timeout_ms, 100)
    H.eq(q.limits.max_output_bytes, 1000)
    H.eq(q.current, vim.NIL)

    local s = protocol.shutdown()
    H.eq(s.protocol, 1)
    H.eq(s.request_id, "s1")
    H.eq(s.type, "shutdown")
  end)

  H.it("defaults omitted request fields", function()
    local q = protocol.execute_dataviewjs({ code = "1" })
    H.eq(q.context.vault_root, "")
    H.eq(q.context.current_file, vim.NIL)
    H.eq(q.current, vim.NIL)
    H.eq(q.pages, nil)
    H.eq(q.limits, nil)
  end)

  H.it("encodes every request type as one line", function()
    for _, msg in ipairs({ protocol.hello(), protocol.shutdown() }) do
      local line, err = protocol.encode(msg)
      H.ok(line, tostring(err))
      H.eq((line:gsub("\n", "")):sub(-1), "}")
    end
  end)
end)
