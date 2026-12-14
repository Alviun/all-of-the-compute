--[[
   V-1407 A fighter or target without a place in the world gets no shuffle step instead of an error (gate v1407_fix,
   default on; kill switch mods.aoc.v1407_fix=false; server; MPGate first).

   The game's CombatIdleShuffle:_choose_destination (stonehearth/ai/actions/combat/combat_idle_shuffle_action.lua:52-101)
   reads the fighter's grid place, the fighter's place and the target's place and works with them without asking
   whether they exist. A fighter or target that left the world in the middle of a fight (dead, removed) gives nil, and
   `target_location - entity_location` threw "No matching overload ... __sub(Point3, Point3)" (Ottoman's town bench
   2026-11-27, leg1_on.log:5278; the think step was dropped and the fighter chose again).

   Fix: the same three reads first, through the same mob getters in the same order (add_component, as the game's body
   does); when one of them is nil the call returns no destination, which the game's own start_thinking already handles
   as "nothing to shuffle to": no terrain query, no random draw, no think output. Otherwise the game's body runs
   unchanged, so its places, draws and output stay the same; a getter that throws still throws. Only the game's own
   function (file, span and body hash) is wrapped; another mod's version is left alone.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1407'))
local _installed = false
local _c = { calls = 0, guarded = 0, mp = 0, delivered = 0, cell_guarded = 0 }
V.counters = _c
V._cell_active = false
V.PIN = { 'stonehearth/ai/actions/combat/combat_idle_shuffle_action.lua', 52, 101, '98872513:1733' }

function V._pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V._wrap(old)
   return function(self, entity, target)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, entity, target)
      end
      _c.calls = _c.calls + 1
      local mob = entity:add_component('mob')
      local grid = mob:get_world_grid_location()
      local here = mob:get_world_location()
      local there = target:add_component('mob'):get_world_location()
      if grid == nil or here == nil or there == nil then
         if V._cell_active then
            _c.cell_guarded = _c.cell_guarded + 1
         else
            _c.guarded = _c.guarded + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               pcall(function() log:always('V1407 DELIVERED #1 a fighter or target without a place got no shuffle step instead of an error') end)
            end
         end
         return nil
      end
      return old(self, entity, target)
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'CombatIdleShuffle missing')
   assert(rawget(C, '_aoc_v1407_installed') == nil, 'already patched')
   local ok, why = V._pinned(C._choose_destination, V.PIN)
   assert(ok, '_choose_destination is not the game\'s body: ' .. tostring(why))
   rawset(C, '_aoc_v1407_installed', true)
   C._choose_destination = V._wrap(C._choose_destination)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1407_fix', true) == false then
      log:always('PATCH v1407_fix SKIPPED (kill switch mods.aoc.v1407_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.ai.actions.combat.combat_idle_shuffle_action'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1407', _c) end) end
   log:always('PATCH v1407_fix %s', ok and 'INSTALLED (a fighter or target without a place gets no shuffle step instead of an error)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f848a325
