--[[
   V-689 (gate v689_death_effect, default ON after its fix/control cells 190952/191356; kill switch
   mods.aoc.v689_death_effect=false). A kill whose target has no world position (a golem that ACE's undeployment took
   out of the world an instant before the lethal hit: Ottoman 175345) completes, and stock RunDeathEffect:run
   (run_death_effect_action.lua:8-20) then places its effect proxy at the dead entity's world grid location; with none,
   place_entity throws. Without a location the effect is skipped: there is nothing to show it at. Everything else in the
   death sequence is stock. SP only: once MPGate latches, the original runs. One bounded DELIVERED row.

   The first half of V-689 (v689_fix: ACE's _get_nearby_units indexed a nil sphere centre and aborted the kill) is
   retired: ACE 0.9.6.22 guards both centres itself (ace_combat_service.lua:302-303), so every such kill now reaches
   this death effect in every game.
]]

local MPGate = require 'lib.mp_gate'

local V689 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v689'))
local _installed = false

-- Entity ids a cell drives: their death effects book cell_skipped only, never the receipt.
V689._cell_ids = {}

function V689.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

function V689._matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V689.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

V689.PIN_DEATH = { 'ai/actions/run_death_effect_action.lua', 8, 20, '48f8264b:902' }
local _d = { calls = 0, skipped = 0, delegated_mp = 0, cell_skipped = 0, delivered = 0, receipt_err = 0 }
V689.death_counters = _d

function V689.make_death_wrapper(orig)
   return function(self, ai, entity, args)
      if MPGate.latched() then
         _d.delegated_mp = _d.delegated_mp + 1
         return orig(self, ai, entity, args)
      end
      _d.calls = _d.calls + 1
      if entity and entity:is_valid() and radiant.entities.get_world_grid_location(entity) == nil then
         if V689._cell_ids[entity:get_id()] == true then
            _d.cell_skipped = _d.cell_skipped + 1
            return
         end
         _d.skipped = _d.skipped + 1
         if _d.delivered == 0 then
            _d.delivered = 1
            if not pcall(function()
               log:always('V689 DELIVERED #1 death effect of %s skipped: it died with no world position (stock place_entity would throw)', tostring(entity))
            end) then _d.receipt_err = _d.receipt_err + 1 end
         end
         return
      end
      return orig(self, ai, entity, args)
   end
end

function V689.arm_death(RDE)
   assert(type(RDE) == 'table', 'RunDeathEffect missing')
   assert(rawget(RDE, '_aoc_v689_death') == nil, 'already patched')
   local orig = rawget(RDE, 'run')
   local ok, why = V689._matches(orig, V689.PIN_DEATH)
   assert(ok, 'RunDeathEffect.run is not the pinned stock body: ' .. tostring(why))
   V689.death_orig = orig
   V689.death_wrapper = V689.make_death_wrapper(orig)
   rawset(RDE, 'run', V689.death_wrapper)
   rawset(RDE, '_aoc_v689_death', true)
end

function V689.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v689_death_effect SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v689_death_effect', true) == false then
      log:always('PATCH v689_death_effect SKIPPED (kill switch mods.aoc.v689_death_effect=false)')
      return
   end
   local ok, err = pcall(function()
      V689.arm_death(radiant.mods.require('stonehearth.ai.actions.run_death_effect_action'))
   end)
   log:always('PATCH v689_death_effect %s', ok and 'INSTALLED (death effect skipped for an entity that died with no world position; MP delegates)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then pcall(function() require('lib.perf_counters').register('v689d', _d) end) end
end

return V689
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c9b94830
