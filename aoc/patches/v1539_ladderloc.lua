--[[
   V-1539 a figure with no place in the world is not standing on a ladder (gate v1539_fix, default on; kill switch
   mods.aoc.v1539_fix=false; server, with and without ACE; MPGate first).

   radiant.entities.is_standing_on_ladder (radiant/modules/entities.lua:1419-1437) subtracts one block from the
   entity's world grid location (:1421). An entity that stands nowhere (removed from the world, carried, being moved)
   has none, and the subtraction fails («no matching overload found ... sub(Point3, Point3)»). Thirteen actions ask it
   before they think: the game's cower, ranged attack, chase, targetable checks, the pets' and fighters' ladder
   actions, and ACE's summon attack, compelled cower and swept-off (seen once in the game's cower_action.lua:14 in a
   two-player boot, cells_fix_20261208_154300).

   Fix: a wrapper on the function: without a world grid location the answer is false (not on a ladder); every other
   call runs the game's body.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1539'))
local _installed = false
local _c = { no_location = 0, delegated_mp = 0, cell_no_location = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'entities', 'is_standing_on_ladder', { 'radiant/modules/entities.lua' }, 1419, 1437, 'c515a5ee:848' }

function V._make(old, grid_location_of)
   return function(entity, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(entity, ...)
      end
      if grid_location_of(entity) == nil then
         if V._cell_active then
            _c.cell_no_location = _c.cell_no_location + 1
         else
            _c.no_location = _c.no_location + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V1539 DELIVERED #1 a figure with no place in the world was asked about a ladder: not on one')
            end
         end
         return false
      end
      return old(entity, ...)
   end
end

function V._install(E, matches)
   if type(E) ~= 'table' then error('radiant.entities missing', 0) end
   if rawget(E, '_aoc_v1539') ~= nil then error('already patched', 0) end
   local fn = rawget(E, 'is_standing_on_ladder')
   local ok, got = matches(fn, V.PIN)
   if not ok then error('is_standing_on_ladder is not the game\'s pinned body: ' .. tostring(got), 0) end
   rawset(E, '_aoc_v1539', true)
   rawset(E, 'is_standing_on_ladder', V._make(fn, function(e) return E.get_world_grid_location(e) end))
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1539_fix', true) == false then
      log:always('PATCH v1539_fix SKIPPED (kill switch mods.aoc.v1539_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.entities, require('patches.v098_lazy_matmap').matches) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1539', _c) end) end
   log:always('PATCH v1539_fix %s', ok and 'INSTALLED (a figure with no place in the world is not standing on a ladder; MP runs the game\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2f2aec6f
