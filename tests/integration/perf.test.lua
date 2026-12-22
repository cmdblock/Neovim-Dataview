-- Integration Test E: large vault (>=1000 md files, Chinese paths).
-- Gated: run only when $env:NVIM_DV_PERF is set. Reports timings.
-- NOTE: timings use vim.uv.hrtime() — on this Windows build vim.uv.now() is
-- stale inside sync loops (a 96ms busy loop measured 0), so hrtime is the
-- only trustworthy monotonic clock here.
local H = dofile("tests/harness.lua")
local G = dofile("tests/integration/vault_gen.lua")

local N = tonumber(vim.env.NVIM_DV_FILES or "1000")
local dir

local function ms(fn)
  local t0 = vim.uv.hrtime()
  fn()
  return math.floor((vim.uv.hrtime() - t0) / 1e6 + 0.5)
end

H.describe("integration perf (test E)", function()
  H.it("generate " .. N .. "-file vault", function()
    dir = G.large_vault(N)
    local found = vim.fn.glob(dir .. "/**/*.md", false, true)
    H.ok(#found >= N, "generated " .. #found .. " files")
  end)

  H.it("cold index parses everything within budget", function()
    require("dataview").setup({ vault_root = dir, auto_refresh = false })
    local index = require("dataview.core.index")
    index.reset() -- cache included: true cold path
    local t = ms(function()
      local s = index.build_once()
      H.eq(s.parsed, N, "cold build must parse every file")
      H.eq(s.reused, 0, "cold build must not reuse")
    end)
    print("perf: cold build " .. N .. " files = " .. t .. "ms")
    H.eq(index.stats().files, N)
    H.ok(t < 30000, "cold build under 30s, took " .. t .. "ms")
  end)

  H.it("warm rebuild (index.clear keeps cache) reuses every page", function()
    local index = require("dataview.core.index")
    local t = ms(function()
      index.clear() -- documented cache-reuse path (index_spec:139)
      local s = index.build_once()
      H.eq(s.files, N)
      H.eq(s.reused, N, "all pages must come from cache, parsed=" .. s.parsed)
      H.eq(s.parsed, 0)
    end)
    print("perf: warm re-index = " .. t .. "ms (reused " .. N .. "/" .. N .. ")")
    H.ok(t < 5000, "warm re-index under 5s, took " .. t .. "ms")
  end)

  H.it(":DataviewReindex purge-reparses within budget", function()
    -- rebuild() is the reindex path: cache.clear() by contract, so every file
    -- must be parsed again (the assertion that failed when I wrongly assumed
    -- rebuild reused the cache).
    local index = require("dataview.core.index")
    local done, st
    local t0 = vim.uv.hrtime()
    index.rebuild(function(s)
      st = s
    end)
    G.wait_for(function()
      return st ~= nil
    end, 60000)
    local t = math.floor((vim.uv.hrtime() - t0) / 1e6 + 0.5)
    print("perf: reindex (async, purged) = " .. t .. "ms")
    H.eq(st.files, N)
    H.eq(st.reused, 0, "reindex purges the cache by design")
    H.eq(st.parsed, N)
    H.ok(t < 30000, "reindex under 30s, took " .. t .. "ms")
  end)

  H.it("DQL query over full index is fast", function()
    local q = require("dataview.dql.query")
    local index = require("dataview.core.index")
    local r, t
    local t0 = vim.uv.hrtime()
    r = q.run('TABLE status, priority\nFROM ""\nWHERE status = "todo"\nSORT priority DESC\nLIMIT 20', {
      pages = index.get_pages(),
    })
    t = math.floor((vim.uv.hrtime() - t0) / 1e6 + 0.5)
    print("perf: DQL query = " .. t .. "ms, rows " .. #r.rows)
    H.eq(r.type, "table")
    H.eq(#r.rows, 20)
    H.ok(t < 5000, "query under 5s, took " .. t .. "ms")
    -- monotonic sort sanity: first row priority >= last
    H.ok(tonumber(r.rows[1][2]) >= tonumber(r.rows[20][2]), "SORT DESC applied")
  end)

  H.it("DataviewJS with full page payload end-to-end", function()
    local done, res
    local t0 = vim.uv.hrtime()
    require("dataview.node.executor").execute(
      'dv.table(["n","status"], dv.pages("").where(p => p.priority >= 4).limit(10).map(p => [p.file.name, p.status]))',
      { vault_root = dir },
      function(r)
        done, res = true, r
      end
    )
    G.wait_for(function()
      return done
    end, 60000)
    local t = math.floor((vim.uv.hrtime() - t0) / 1e6 + 0.5)
    print("perf: dataviewjs full-index request = " .. t .. "ms")
    H.eq(res.type, "table", vim.inspect(res))
    H.ok(#res.rows >= 1, "rows returned")
    H.ok(t < 30000, "e2e JS query under 30s, took " .. t .. "ms")
  end)
end)
