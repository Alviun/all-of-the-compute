--[[
   V-1018 read-only census (gate v1018_census, default off; server, ACE only; no product change).

   RestockDirector:_get_next_restockable_item (ACE restock_director.lua:611-694) pops queued items until one has a
   storage; _eval_item_for_restocking (:696-740) scans every storage of every matching filter for an item that is not
   failed, reconsidering or covered. The queues may hold the same item several times (:64), and an item without a
   storage is only marked failed AFTER the loop, so a duplicate popped in the same selection gets the whole scan again.
   This counts, in a real town:
     selections   calls of _get_next_restockable_item
     evals        calls of _eval_item_for_restocking inside them, and their wall time (host clock)
     scans        evals of an item that is valid and not failed, reconsidering or covered (the ones that scan)
     dups         scans of an (item, pass) pair already scanned in the same selection, and their wall time
   Rows: V1018CENSUS every 60 real seconds (cumulative). Both methods are wrapped pass-through, outermost.
]]

local HC = require 'lib.host_clock'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1018c'))
local _installed = false
local _c = { selections = 0, evals = 0, scans = 0, dups = 0, eval_us = 0, dup_us = 0, sel_us = 0, dup_selections = 0, max_dups = 0,
   found = 0, faults = 0 }
V.counters = _c
local _sel = nil   -- the running selection: { seen = { key -> true }, dups = n }

function V._install(RD)
   assert(type(RD) == 'table', 'RestockDirector missing')
   assert(rawget(RD, '_aoc_v1018c') == nil, 'already patched')
   local next_item, eval = RD._get_next_restockable_item, RD._eval_item_for_restocking
   assert(type(next_item) == 'function' and type(eval) == 'function', 'restock selection methods missing')
   RD._aoc_v1018c = true
   RD._get_next_restockable_item = function(self, ...)
      local outer = _sel
      local s = { seen = {}, dups = 0 }
      _sel = s
      local t0 = HC.now_us()
      local ok, a, b, c = pcall(next_item, self, ...)
      _sel = outer
      _c.selections = _c.selections + 1
      _c.sel_us = _c.sel_us + (HC.elapsed_us(t0) or 0)
      if s.dups > 0 then
         _c.dup_selections = _c.dup_selections + 1
         if s.dups > _c.max_dups then _c.max_dups = s.dups end
      end
      if not ok then error(a, 0) end
      if a ~= nil then _c.found = _c.found + 1 end
      return a, b, c
   end
   RD._eval_item_for_restocking = function(self, item, is_primary, temp_failed)
      local s = _sel
      if s == nil then return eval(self, item, is_primary, temp_failed) end
      local key
      local okk = pcall(function()
         if item:is_valid() then
            local id = item:get_id()
            if not self._failed_items[id] and not self._reconsidering_items[id] and not self._covered_items[id] then
               key = id * 2 + (is_primary and 1 or 0)
            end
         end
      end)
      if not okk then _c.faults = _c.faults + 1 end
      local t0 = HC.now_us()
      local a, b = eval(self, item, is_primary, temp_failed)
      local dt = HC.elapsed_us(t0) or 0
      _c.evals = _c.evals + 1
      _c.eval_us = _c.eval_us + dt
      if key ~= nil then
         _c.scans = _c.scans + 1
         if s.seen[key] then
            _c.dups = _c.dups + 1
            _c.dup_us = _c.dup_us + dt
            s.dups = s.dups + 1
         else
            s.seen[key] = true
         end
      end
      return a, b
   end
end

local function _report()
   log:always('V1018CENSUS selections=%d found=%d evals=%d scans=%d dups=%d dup_selections=%d max_dups_in_one=%d selection_ms=%.1f eval_ms=%.1f dup_ms=%.1f clock=%s res_us=%s faults=%d',
      _c.selections, _c.found, _c.evals, _c.scans, _c.dups, _c.dup_selections, _c.max_dups, _c.sel_us / 1000, _c.eval_us / 1000, _c.dup_us / 1000,
      tostring(HC.available()), tostring(HC.resolution_us()), _c.faults)
end
V._report = _report

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1018_census', false) ~= true then return end
   local ok, err = pcall(function()
      HC.certify()
      V._install(radiant.mods.require('stonehearth.services.server.inventory.restock_director'))
      radiant.set_realtime_interval('aoc v1018 census report', 60000, function() pcall(_report) end)
   end)
   log:always('PATCH v1018_census %s', ok and 'INSTALLED (read-only: duplicate storage scans inside one restock selection)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 20028e8f
