-- In-memory page cache: cache[path] = { mtime, size, page }.
-- Bypassed entirely when config.cache.enabled == false.
local cfg = require("dataview.config")

local M = {}

---@class DataviewCacheEntry
---@field mtime integer unix seconds
---@field size integer bytes
---@field page table parsed Page

---@type table<string, DataviewCacheEntry>
local store = {}

local stats = { hits = 0, misses = 0 }

--- Whether the cache is enabled by configuration.
---@return boolean
function M.enabled()
  return cfg.get().cache.enabled == true
end

--- Look up a cached page. Counts hits/misses regardless of enablement.
---@param path string vault-relative path (forward slashes)
---@return DataviewCacheEntry|nil entry
function M.get(path)
  local entry = store[path]
  if entry then
    stats.hits = stats.hits + 1
    return entry
  end
  stats.misses = stats.misses + 1
  return nil
end

--- Store a parsed page (with its parse warnings). No-op when disabled.
---@param path string
---@param mtime integer
---@param size integer
---@param page table
---@param warnings string[]|nil
function M.set(path, mtime, size, page, warnings)
  if not M.enabled() then
    return
  end
  store[path] = { mtime = mtime, size = size, page = page, warnings = warnings }
end

--- Remove one entry.
---@param path string
function M.remove(path)
  store[path] = nil
end

--- Drop everything.
function M.clear()
  store = {}
  stats.hits = 0
  stats.misses = 0
end

---@return integer
function M.count()
  local n = 0
  for _ in pairs(store) do
    n = n + 1
  end
  return n
end

---@return { hits: integer, misses: integer, entries: integer, enabled: boolean }
function M.stats()
  return { hits = stats.hits, misses = stats.misses, entries = M.count(), enabled = M.enabled() }
end

return M
