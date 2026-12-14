--[[
   V-1519 A trapping ground does not spawn an animal where it would be lifted onto a tree crown (gate v1519_fix, default
   on; kill switch mods.aoc.v1519_fix=false; server, MPGate first; the game's trapping grounds, with and without ACE).

   A trapping ground spawns its animal at the end of a direct path from a trap towards a random point 15 blocks away
   (_get_spawn_location -> _get_actual_spawn_location, trapping_grounds_component.lua:586-607; ACE keeps both and retries
   up to five times when no spot comes back, ace_trapping_grounds_component.lua:230-236). radiant.terrain.place_entity
   then moves the animal to _physics:get_standable_point(animal, spot), the first place above the spot where its own
   shape fits: under a low tree crown, for a deer, that is on top of the crown. The animal stands there, and when the
   trapper kills it its loot is spilled up there too (Alviun's New State of Sumter, 2026-12-03: a deer pelt 24 blocks
   above the ground on a large oak beside a trap).

   Fix: the spot _get_actual_spawn_location returns is checked the way place_entity will place the animal. Lifted two
   blocks or more, no spot is returned for this try: ACE tries another random point (up to its five tries), the game
   without ACE skips this spawn as it does when no spot is found. One block (a step or a slope) or none is kept.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1519'))
local _installed = false
local _c = { checks = 0, refused = 0, max_lift = 0, delegated_mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.LIFT = 2   -- a lift of this many blocks or more is refused; one block is a step or a slope

local SRC = 'components/trapping/trapping_grounds_component'

local function _pin(fn, name, lo, hi)
   if type(fn) ~= 'function' then error(name .. ' missing', 0) end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('\\', '/')
   if not (src:find(SRC, 1, true) and d.linedefined == lo and d.lastlinedefined == hi) then
      error(name .. ' is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   return fn
end

-- how far place_entity would lift `spawned` from `spot`
function V.lift(spawned, spot)
   local sp = _physics:get_standable_point(spawned, spot)
   return sp and (sp.y - spot.y) or 0
end

function V._wrap(TG)
   if type(TG) ~= 'table' then error('TrappingGroundsComponent missing', 0) end
   if rawget(TG, '_aoc_v1519') ~= nil then error('already patched', 0) end
   local old = _pin(TG._get_actual_spawn_location, '_get_actual_spawn_location', 603, 607)
   _pin(TG._get_spawn_location, '_get_spawn_location', 586, 590)
   TG._aoc_v1519 = true
   V._old = old
   TG._get_actual_spawn_location = function(self, trap, proposed, spawned, ...)
      local spot = old(self, trap, proposed, spawned, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return spot
      end
      if spot == nil or spawned == nil then return spot end
      _c.checks = _c.checks + 1
      local ok, lift = pcall(V.lift, spawned, spot)
      if not ok then
         _c.faults = _c.faults + 1
         log:always('V1519 fault while checking a spawn spot (the game\'s spot used): %s', tostring(lift))
         return spot
      end
      if lift >= V.LIFT then
         _c.refused = _c.refused + 1
         if lift > _c.max_lift then _c.max_lift = lift end
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V1519 DELIVERED #1 a trapping ground did not spawn %s where it would have been lifted %d blocks',
               tostring(spawned.get_uri and spawned:get_uri() or spawned), lift)
         end
         return nil
      end
      return spot
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1519_fix', true) == false then
      log:always('PATCH v1519_fix SKIPPED (kill switch mods.aoc.v1519_fix=false)')
      return
   end
   local ok, err = pcall(V._wrap, radiant.mods.require('stonehearth.components.trapping.trapping_grounds_component'))
   if ok then pcall(function() require('lib.perf_counters').register('v1519', _c) end) end
   log:always('PATCH v1519_fix %s', ok and 'INSTALLED (a trapping ground does not spawn an animal where it would be lifted onto a tree crown; MP runs the game\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0f50ba74
