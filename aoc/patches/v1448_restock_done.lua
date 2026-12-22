--[[
   V-1448 A restock search that its source storage already completed starts no further storage search (gate v1448_fix,
   default on; kill switch mods.aoc.v1448_fix=false; server; MPGate first). The game without ACE only: ACE 0.9.6.23
   returns once the source storage has run the done callback (nearby_item_search.lua:72-74 in 0.9.6.23b), so with ACE
   the fix stands aside as not needed (1.1.0; the pin of ACE 0.9.6.21b-0.9.6.22's body is gone).

   NearbyItemSearch:_exhausted_ground_item_finder (the game's services/server/inventory/nearby_item_search.lua:36-69,
   ACE's :39-73 before 0.9.6.23) first takes items from the source storage itself; when that fills the quota, _add_result has already
   run _done_searching (the done callback and _cleanup), and the method still goes on to start a native finder for
   nearby public storages. That finder outlives the cleanup, and its first find runs _add_result again on the finished
   search: one more item is appended to the results table that the restock director stored as the published errand's
   extra_items (restock_director.lua:816-845, AOC's V-567 copy the same), not covered and not in the storage lease.

   Fix: while the game's method runs, the search's own _search is shadowed for that call only; when the quota is
   already full there, the storage stage returns no finder, which is what the game's _cleanup leaves anyway. Any other
   case goes to the class's _search (with every wrapper on it) unchanged. Only the game's and ACE's own method (span
   and body hash) is wrapped.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1448'))
local _installed = false
local _c = { calls = 0, skipped = 0, passed = 0, mp = 0, delivered = 0, cell_skipped = 0 }
V.counters = _c
V._cell_active = false
V.PINS = {
   { 'nearby_item_search.lua', 36, 69, '8cff7677:1812' },   -- the game's own, without ACE
}

function V._pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   for _, p in ipairs(V.PINS) do
      if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V._wrap(C, old)
   local function storage_stage(self, src_entity, filter_fn, found_cb, exhausted_cb)
      local results, max = rawget(self, '_results'), rawget(self, '_max_results')
      if type(results) == 'table' and type(max) == 'number' and #results >= max then
         if V._cell_active then
            _c.cell_skipped = _c.cell_skipped + 1
         else
            _c.skipped = _c.skipped + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               pcall(function() log:always('V1448 DELIVERED #1 a restock search filled by its own storage started no further storage search') end)
            end
         end
         return nil
      end
      _c.passed = _c.passed + 1
      return C._search(self, src_entity, filter_fn, found_cb, exhausted_cb)
   end
   return function(self)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self)
      end
      _c.calls = _c.calls + 1
      -- The game's method calls self:_search once, for the storage stage; the shadow lives for this call only (a body
      -- that throws leaves it on its broken search, which runs this method once)
      rawset(self, '_search', storage_stage)
      old(self)
      rawset(self, '_search', nil)
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'NearbyItemSearch missing')
   assert(rawget(C, '_aoc_v1448_installed') == nil, 'already patched')
   local ok, why = V._pinned(C._exhausted_ground_item_finder)
   assert(ok, '_exhausted_ground_item_finder is not the pinned body: ' .. tostring(why))
   assert(type(C._search) == 'function', '_search missing')
   rawset(C, '_aoc_v1448_installed', true)
   C._exhausted_ground_item_finder = V._wrap(C, C._exhausted_ground_item_finder)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1448_fix', true) == false then
      log:always('PATCH v1448_fix SKIPPED (kill switch mods.aoc.v1448_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') ~= nil then
      log:always('PATCH v1448_fix SKIPPED (not needed with ACE: ACE 0.9.6.23 starts no storage search once the source storage filled the quota)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.services.server.inventory.nearby_item_search'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1448', _c) end) end
   log:always('PATCH v1448_fix %s', ok and 'INSTALLED (a restock search filled by its own storage starts no further storage search)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0bc7292b
