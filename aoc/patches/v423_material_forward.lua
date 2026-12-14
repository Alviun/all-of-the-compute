--[[
   RETIRED (R-423/BOM, G-724 2026-09-03): not registered in aoc_server.lua.
   Every observed call carried NO_MATERIAL and is intercepted by R-442; the
   remaining real-material path (legacy Build1 fabricators, at most one check
   per material per game hour) is below the materiality floor. Kept for the
   source dossier only.

   V-423: Town's missing-material check scans the whole request backmap.

   Stock Town:_check_inventory_has_building_material (town.lua:1323-1390) is
   called for every newly registered material (:1204) and by a '1h' calendar
   interval per active material (:1295-1300). When the ResourceMaterialTracker
   lacks the material, the missing branch walks EVERY backmap entry and does a
   linear table_indexof over each request's material array (:1332-1349): N
   sequential registrations of one material cost 1+...+N visits and every poll
   costs O(M x N). Town's own forwardmap
   `_build_task_requests[mode][material][entity_id] = true` (:1187,1201) is
   written before the check and holds exactly the request-ID set the backmap
   scan finds (research/V423_V442_TOWN_MATERIAL_SOURCE_READBACK_2026-08-28.md).

   Form: an exact-body replica of the stock method in which ONLY the missing
   branch's candidate enumeration changes -- the union over modes of the
   forwardmap bucket for the material replaces the backmap walk. Per-entity
   work (entity lookup, read-only build_util.get_building_for, stuck-table and
   building_statuses writes), the present branch, the effect start/stop loop
   and the untracked-cleanup loop are stock verbatim. No new state, listener,
   timer, sorting or saved field.

   Composition: installs on the exact stock body (source suffix + line lock);
   registers itself as the V-442 cooperative probe so v442_nomaterial (which
   wraps the same method for the NO_MATERIAL sentinel) accepts the replica as
   its bound underlying function. Any other live body is a loud SKIP.
   Gate: mods.aoc.v423_fix, default OFF (G-722 HOLD: the offline cell passes
   and R290 installed it, but the Ottoman window had no build tasks, so the
   live carrier/ordering evidence is still open; explicit true enables).
]]

local V423 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v423'))
local _installed = false

local STOCK_SUFFIX = 'services/server/town/town.lua'
local STOCK_FIRST = 1323
local STOCK_LAST = 1390

V423.counters = {
   v423_calls = 0,            -- checks run through the replica
   v423_present = 0,          -- material present: stock present-branch
   v423_missing = 0,          -- material missing: forwardmap enumeration
   v423_forward_hits = 0,     -- request ids found through the forwardmap
   v423_backmap_size_sum = 0, -- backmap entries stock would have walked (sum over missing checks)
   v423_buildings = 0,        -- stuck buildings recorded
}

local function _stock_body(fn)
   local d = debug.getinfo(fn, 'S')
   if type(d) ~= 'table' then return false, 'no debug info' end
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   if src:sub(-#STOCK_SUFFIX) ~= STOCK_SUFFIX then
      return false, 'live body is not the stock one (' .. tostring(d.source) .. ')'
   end
   if d.linedefined ~= STOCK_FIRST or d.lastlinedefined ~= STOCK_LAST then
      return false, string.format('stock body moved (lines %s-%s, expected %d-%d)',
         tostring(d.linedefined), tostring(d.lastlinedefined), STOCK_FIRST, STOCK_LAST)
   end
   return true
end

function V423.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default OFF (G-722 HOLD): R290 installed it with calls=0 -- no live
   -- carrier yet. Flips ON only after the active-Build2 material fixture cell.
   if radiant.util.get_config('v423_fix', false) ~= true then
      return
   end
   local ok, err = pcall(function()
      local Town = radiant.mods.require('stonehearth.services.server.town.town')
      assert(type(Town) == 'table', 'Town class is missing')
      assert(rawget(Town, '_aoc_v423') == nil, 'already patched')
      assert(rawget(Town, '_sperf_v442') == nil, 'v442_nomaterial already wrapped the check -- v423 must install first')
      local stock = rawget(Town, '_check_inventory_has_building_material')
      assert(type(stock) == 'function', '_check_inventory_has_building_material is missing or inherited')
      local stock_ok, why = _stock_body(stock)
      if not stock_ok then error(why) end
      -- town.lua's `require 'lib.build_util'` resolves inside the stonehearth
      -- mod; from AOC the same module is reached through radiant.mods.require.
      local build_util = radiant.mods.require('stonehearth.lib.build_util')
      assert(type(build_util) == 'table' and type(build_util.get_building_for) == 'function', 'build_util.get_building_for missing')

      local c = V423.counters
      local function replica(self, building_material)
         c.v423_calls = c.v423_calls + 1
         local inventory = stonehearth.inventory:get_inventory(self._sv.player_id)

         local building_statuses = {}

         if inventory then
            local basic_inventory_tracker = inventory:get_item_tracker('stonehearth:resource_material_tracker')
            if not basic_inventory_tracker:get_tracking_data():contains(building_material) then
               -- we have run out of this material! back check if we should warn any buildings that need this material!
               c.v423_missing = c.v423_missing + 1
               -- V-423 seam: the forwardmap bucket for this material, over
               -- every mode, is exactly the request-ID set the stock backmap
               -- walk produces (each id is registered once per mode).
               local backmap = self._build_task_request_backmap
               if backmap then
                  for _ in pairs(backmap) do c.v423_backmap_size_sum = c.v423_backmap_size_sum + 1 end
               end
               local forward = self._build_task_requests
               if forward then
                  for _, by_material in pairs(forward) do
                     local ids = by_material[building_material]
                     if ids then
                        for entity_id in pairs(ids) do
                           c.v423_forward_hits = c.v423_forward_hits + 1
                           -- if this building requires this material
                           local entity = radiant.entities.get_entity(entity_id)
                           local building = entity and build_util.get_building_for(entity)
                           if building then
                              local building_id = building:get_id()
                              if not self._buildings_with_stuck_materials[building_id] then
                                 self._buildings_with_stuck_materials[building_id] = {entity = building, materials = {}, effect = nil}
                                 c.v423_buildings = c.v423_buildings + 1
                              end

                              self._buildings_with_stuck_materials[building_id].materials[building_material] = true
                              building_statuses[building_id] = {entity = building, stuck = true}
                           end
                        end
                     end
                  end
               end
            else
               c.v423_present = c.v423_present + 1
               -- if any buildings WERE stuck on this material before, remove it
               for building_id, materials_data in pairs(self._buildings_with_stuck_materials) do
                  if materials_data.materials[building_material] then
                     materials_data.materials[building_material] = nil
                  end
                  if not next(materials_data.materials) then
                     building_statuses[building_id] = {entity = materials_data.entity, stuck = false}
                  end
               end
            end
         end

         --
         for building_id, building_data in pairs(building_statuses) do
            local building = building_data.entity

            if building_data.stuck then
               if not self._buildings_with_stuck_materials[building_id].effect then
                  self._buildings_with_stuck_materials[building_id].effect = radiant.effects.run_effect(building, 'stonehearth:effects:attention_effect', nil, nil, { playerColor = stonehearth.presence:get_color_integer(self._sv.player_id) })
               end
            else
               if self._buildings_with_stuck_materials[building_id].effect then
                  self._buildings_with_stuck_materials[building_id].effect:stop()
                  self._buildings_with_stuck_materials[building_id].effect = nil
               end

               self._buildings_with_stuck_materials[building_id] = nil
            end
         end

         for building_id, data in pairs(self._buildings_with_stuck_materials) do
            if not building_statuses[building_id] then
               -- This building's status is no longer being tracked
               if self._buildings_with_stuck_materials[building_id].effect then
                  self._buildings_with_stuck_materials[building_id].effect:stop()
                  self._buildings_with_stuck_materials[building_id].effect = nil
               end
            end
         end
      end

      Town._aoc_v423 = true
      Town._check_inventory_has_building_material = replica
      -- V-442 cooperation: v442_nomaterial accepts a bound probe whose wrapper
      -- is the live slot function and whose underlying function is stock.
      Town._sperf_v442_probe = { wrapper = replica, under = stock }
   end)
   if ok then
      log:always('PATCH v423_material_forward INSTALLED (missing-material check enumerates the forwardmap bucket instead of walking the backmap)')
      if radiant.util.get_config('benchmark', false) == true then
         pcall(function()
            radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function() V423.report() end)
         end)
      end
   else
      log:always('PATCH v423_material_forward SKIPPED err=%s', tostring(err))
   end
end

function V423.report()
   local c = V423.counters
   log:always('V423 counters calls=%d present=%d missing=%d forward_hits=%d backmap_entries_avoided=%d buildings=%d',
      c.v423_calls, c.v423_present, c.v423_missing, c.v423_forward_hits, c.v423_backmap_size_sum, c.v423_buildings)
end

return V423
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 863a394a
