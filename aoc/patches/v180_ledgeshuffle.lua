--[[
   V-180 A player unit's combat-idle sidestep stays on the level the unit stands on (gate v180_fix, default on; kill
   switch mods.aoc.v180_fix=false; SP only via lib.mp_gate).
   Alviun saw a footman walk away from a melee fight; the ledge carrier (2026-11-02, tools/cells/v180ledge.ps1)
   reproduced it: footmen fighting on a raised platform got sidestep destinations 2-4 blocks below the edge, and a
   footman under combat:idle -> go_toward_location -> follow_path stepped out over the edge of a 4-block platform one
   block from a living goblin (cells_control_20261102_132659). With the guard no such departure occurred
   (cells_fix_20261102_133352); the soldiers that still left were knocked out or chasing their patrol leader, which
   are other branches and are not changed here.

   Stock CombatIdleShuffle:_calculate_destination (combat_idle_shuffle_action.lua:103-110) rotates a 1.5-block step and
   hands it to radiant.terrain.get_standable_point, which moves a point in the air beside a ledge down to the ground
   below (or a point inside a wall up onto it). _choose_destination (:52-101) accepts it when it is no more crowded,
   and the ground below an edge is empty, so the drop is preferred. ACE overrides only _no_shuffle.

   Fix: a wrapper on _calculate_destination returns nil for a destination two or more blocks above or below the grid
   position of a unit that belongs to a non-NPC player, exactly as stock returns nil for a point with no standable
   spot; _choose_destination then tries its remaining angles and, with none left, the unit does not shuffle this think.
   Destinations on the same level or one block up/down (ordinary uneven ground) are unchanged. Units of NPC players
   (monsters, their leash and anti-kiting moves) always get the stock destination. MPGate first; MP runs the shipped
   body.
]]

local MPGate = require 'lib.mp_gate'

local V180L = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v180l'))
local _installed = false
local _c = { calls = 0, rejected = 0, cell_rejected = 0, npc_kept = 0, delegated_mp = 0, faults = 0, delivered = 0 }
V180L.counters = _c
V180L.MAX_DY = 1          -- a sidestep may go one block up or down, never further
V180L._cell_active = false

local function _pin(fn, name, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find('ai/actions/combat/combat_idle_shuffle_action', 1, true)
      and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- true when dest lies more than MAX_DY blocks above or below the entity's grid position
function V180L.too_far(entity, dest)
   if not dest then return false end
   local at = entity:add_component('mob'):get_world_grid_location()
   return at ~= nil and math.abs(dest.y - at.y) > V180L.MAX_DY
end

-- true when the unit belongs to a player whose population is not an NPC faction (read directly: PlayerService:is_npc
-- logs a warning for a player without a population)
function V180L.player_unit(entity)
   local pid = radiant.entities.get_player_id(entity)
   if pid == nil or pid == '' then return false end
   local pop = stonehearth.population:get_population(pid)
   return pop ~= nil and pop:is_npc() ~= true
end

function V180L._wrap(S)
   assert(type(S) == 'table', 'CombatIdleShuffle missing')
   assert(rawget(S, '_aoc_v180l') == nil, 'already patched')
   local old = _pin(S._calculate_destination, '_calculate_destination', 103, 110)
   _pin(S._choose_destination, '_choose_destination', 52, 101)
   S._aoc_v180l = true
   S._aoc_v180l_old = old
   S._calculate_destination = function(self, entity, start_location, direction, angle, distance)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, entity, start_location, direction, angle, distance)
      end
      local dest = old(self, entity, start_location, direction, angle, distance)
      _c.calls = _c.calls + 1
      local ok, far = pcall(V180L.too_far, entity, dest)
      if not ok then
         _c.faults = _c.faults + 1
         return dest
      end
      if not far then return dest end
      local okp, mine = pcall(V180L.player_unit, entity)
      if not okp then
         _c.faults = _c.faults + 1
         return dest
      end
      if not mine then
         _c.npc_kept = _c.npc_kept + 1
         return dest
      end
      if V180L._cell_active then
         _c.cell_rejected = _c.cell_rejected + 1
      else
         _c.rejected = _c.rejected + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V180L DELIVERED #1 a combat sidestep off a ledge or up a wall was not taken (destination %s from %s)',
               tostring(dest), tostring(entity:add_component('mob'):get_world_grid_location()))
         end
      end
      return nil
   end
end

function V180L.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v180_fix', true) == false then
      log:always('PATCH v180_fix SKIPPED (kill switch mods.aoc.v180_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V180L._wrap(radiant.mods.require('stonehearth.ai.actions.combat.combat_idle_shuffle_action'))
   end)
   log:always('PATCH v180_fix %s', ok and 'INSTALLED (a player unit\'s combat-idle sidestep stays within one block of its level; NPC units and MP run the shipped body)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v180l', _c) end)
   end
end

return V180L
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2a0ae53e
