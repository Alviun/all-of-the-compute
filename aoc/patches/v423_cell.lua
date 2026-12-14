--[[
   RETIRED with V-423 (R-423/BOM, G-724 2026-09-03): not registered in
   aoc_server.lua; kept for the dossier only.

   V-423 live cell (gate mods.aoc.v423_cell, default OFF; disposable worlds):
   set-parity of the replaced missing-material enumeration against stock's own
   backmap scan on the NATURAL carrier (the village benchmark builds houses,
   so Town registers real materials and polls them hourly).

   For every call that goes through the V-423 replica the cell recomputes,
   read-only and side-effect free, exactly what stock's first loop would have
   collected from the backmap (`pairs(backmap)` + `table_indexof` +
   `get_entity` + `get_building_for`, town.lua:1332-1349) and compares that
   building-id set with the set the replica marked. It also tracks the counters
   (calls/missing/forward_hits/backmap-avoided) and the stuck/effect digest
   after each call. Any set mismatch is logged as FAIL with the material.
   V423CELL rows are benchmark telemetry only.
]]

local V423Cell = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v423'))
local _installed = false
local _c = { calls = 0, missing = 0, present = 0, set_equal = 0, set_diff = 0, stock_ids = 0, replica_ids = 0,
             effects_started = 0, effects_stopped = 0, err = 0 }
V423Cell.counters = _c

local function _stock_candidates(town, material, build_util)
   local ids = {}
   for entity_id, build_request in pairs(town._build_task_request_backmap) do
      if build_request and build_request.materials then
         if radiant.util.table_indexof(build_request.materials, material) > 0 then
            local entity = radiant.entities.get_entity(entity_id)
            local building = entity and build_util.get_building_for(entity)
            if building then
               ids[building:get_id()] = true
            end
         end
      end
   end
   return ids
end

local function _stuck_digest(town)
   local parts = {}
   for bid, d in pairs(town._buildings_with_stuck_materials or {}) do
      local mats = {}
      for m in pairs(d.materials or {}) do mats[#mats + 1] = tostring(m) end
      table.sort(mats)
      parts[#parts + 1] = tostring(bid) .. ':' .. table.concat(mats, '+') .. ':' .. (d.effect and 'fx' or 'nofx')
   end
   table.sort(parts)
   return table.concat(parts, ',')
end

function V423Cell.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v423_cell', false) ~= true then return end
   local ok, err = pcall(function()
      local Town = radiant.mods.require('stonehearth.services.server.town.town')
      assert(rawget(Town, '_aoc_v423') == true, 'v423_fix is not installed -- the cell needs the replica live')
      local build_util = radiant.mods.require('stonehearth.lib.build_util')
      assert(type(build_util.get_building_for) == 'function', 'build_util missing')
      local V423 = require 'patches.v423_material_forward'
      -- Wrap the live slot (the replica, or v442's wrapper around it): compute
      -- stock's candidate set BEFORE the call, diff the replica's marks AFTER.
      local live = Town._check_inventory_has_building_material
      Town._check_inventory_has_building_material = function(self, material, ...)
         local before = {}
         for bid in pairs(self._buildings_with_stuck_materials or {}) do before[bid] = true end
         local inv = stonehearth.inventory:get_inventory(self._sv.player_id)
         local missing = false
         if inv then
            local trk = inv:get_item_tracker('stonehearth:resource_material_tracker')
            missing = not trk:get_tracking_data():contains(material)
         end
         local expect = missing and _stock_candidates(self, material, build_util) or nil
         local fx_before = 0
         for _, d in pairs(self._buildings_with_stuck_materials or {}) do if d.effect then fx_before = fx_before + 1 end end
         local r = live(self, material, ...)
         _c.calls = _c.calls + 1
         if missing then
            _c.missing = _c.missing + 1
            local got = {}
            for bid, d in pairs(self._buildings_with_stuck_materials or {}) do
               if d.materials and d.materials[material] then got[bid] = true end
            end
            local eq, n_e, n_g = true, 0, 0
            for bid in pairs(expect) do n_e = n_e + 1; if not got[bid] then eq = false end end
            for bid in pairs(got) do n_g = n_g + 1; if not expect[bid] then eq = false end end
            _c.stock_ids = _c.stock_ids + n_e
            _c.replica_ids = _c.replica_ids + n_g
            if eq then _c.set_equal = _c.set_equal + 1 else
               _c.set_diff = _c.set_diff + 1
               log:always('V423CELL FAIL set mismatch material=%s stock=%d replica=%d digest=%s', tostring(material), n_e, n_g, _stuck_digest(self))
            end
         else
            _c.present = _c.present + 1
         end
         local fx_after = 0
         for _, d in pairs(self._buildings_with_stuck_materials or {}) do if d.effect then fx_after = fx_after + 1 end end
         if fx_after > fx_before then _c.effects_started = _c.effects_started + (fx_after - fx_before) end
         if fx_before > fx_after then _c.effects_stopped = _c.effects_stopped + (fx_before - fx_after) end
         if _c.calls <= 12 or _c.calls % 25 == 0 then
            local fc = V423.counters
            log:always('V423CELL call=%d material=%s missing=%s set_equal=%d set_diff=%d fix_calls=%d fix_missing=%d forward_hits=%d backmap_avoided=%d digest=%s',
               _c.calls, tostring(material), tostring(missing), _c.set_equal, _c.set_diff,
               fc.v423_calls, fc.v423_missing, fc.v423_forward_hits, fc.v423_backmap_size_sum, _stuck_digest(self))
         end
         return r
      end
      if radiant.util.get_config('benchmark', false) == true then
         radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
            local fc = V423.counters
            local verdict = (_c.calls > 0 and _c.missing > 0 and fc.v423_forward_hits > 0 and _c.set_diff == 0 and _c.err == 0) and 'PASS' or 'FAIL'
            log:always('V423CELL FINAL %s calls=%d missing=%d present=%d set_equal=%d set_diff=%d stock_ids=%d replica_ids=%d effects_started=%d effects_stopped=%d fix_calls=%d fix_forward_hits=%d fix_backmap_avoided=%d fix_buildings=%d err=%d',
               verdict, _c.calls, _c.missing, _c.present, _c.set_equal, _c.set_diff, _c.stock_ids, _c.replica_ids,
               _c.effects_started, _c.effects_stopped, fc.v423_calls, fc.v423_forward_hits, fc.v423_backmap_size_sum, fc.v423_buildings, _c.err)
         end)
      end
   end)
   if ok then log:always('V423CELL INSTALLED (set-parity shadow on the live material check)')
   else log:always('V423CELL SKIPPED err=%s', tostring(err)) end
end

return V423Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3701f882
