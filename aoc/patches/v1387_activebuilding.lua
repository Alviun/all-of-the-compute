--[[
   V-1387 A mode switch marks only the buildings whose outline really turns on or off (gate v1387_fix, default on;
   kill switch mods.aoc.v1387_fix=false; client; stock and ACE).

   Every switch between normal and build mode calls BuildingService:set_widgets_visible
   (building_client_service.lua:392), which calls ClientBuilding:set_widgets_visible (client_building.lua:106) for
   every building: set_active(false) when leaving build mode, set_active(self._active) when entering it. Stock
   ActiveBuilding:set_active (components/building2/active_building.lua:20-23) stores the value and runs
   mark_changed() even when it is already stored, so the outline renderer (renderers/building2/
   active_building_renderer.lua:25) runs _update_shape for every inactive building on every switch: a player colour
   lookup and a region comparison that change nothing (Codex G-1366: ten buildings, one active, two round trips: 40
   marks, 4 real changes). The component's other setters (set_building_status, set_player_id :30-42) already skip an
   unchanged value; this gives set_active the same check.

   Fix: when the new value is a boolean already stored, return without writing; every other call (a real change, an
   unexpected value type) runs the original. The only trace consumer of this datastore in stock, ACE and AOC is that
   renderer, which reads is_active, support_region, building_status and player_id; none of them changes on a skipped
   call, so it draws the same.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1387'))
local _installed = false
local _c = { same = 0, changed = 0, other = 0, delivered = 0 }
V.counters = _c
V.CLASS = 'stonehearth.components.building2.active_building'
V.PIN = { 'stonehearth/components/building2/active_building.lua', 20, 23, '1d61fb5c:209' }

function V._pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V._wrap(old)
   return function(self, active, ...)
      if type(active) == 'boolean' then
         local sv = self._sv
         if sv and sv.is_active == active then
            _c.same = _c.same + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               pcall(function() log:always('V1387 DELIVERED #1 a building whose outline state did not change was not marked changed') end)
            end
            return
         end
         _c.changed = _c.changed + 1
      else
         _c.other = _c.other + 1
      end
      return old(self, active, ...)
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'the ActiveBuilding class is missing')
   assert(rawget(C, '_aoc_v1387') == nil, 'already patched')
   local ok, why = V._pinned(C.set_active, V.PIN)
   assert(ok, 'set_active is not the stock body: ' .. tostring(why))
   C._aoc_v1387 = true
   C.set_active = V._wrap(C.set_active)
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1387_fix', true) == false then
      log:always('PATCH v1387_fix SKIPPED (kill switch mods.aoc.v1387_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1387', _c) end) end
   log:always('PATCH v1387_fix %s', ok and 'INSTALLED (a mode switch marks only the buildings whose outline turns on or off)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f34cb78d
