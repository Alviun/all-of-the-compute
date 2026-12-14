--[[
   V-379 (gate v379_fix, default OFF -- combat-gate behavior change,
   Codex pre-GO owns default-on; cell gate v379_cell): both stock and
   ACE run_to_siege_object query combat state for a NEVER-SET
   self._entity (stock run_to_siege_object.lua:8-13; ACE
   basic_run_to_siege_object.lua:8-13). nil -> false, so the action's
   own combat gate never blocks and siege-breakers can start the
   drop/path/attack chain mid-combat despite the explicit guard.

   Fix: line-locked replica of start_thinking whose ONLY change is
   `entity` (the real parameter) in the two combat queries. The
   file-local class is reached statically through the compound-action
   factory's `_base_action` (compound_action_factory.lua:38) -- no
   upvalue access needed (sandbox lesson). Both live variants are
   patched when present; a missing/drifted variant is skipped loudly
   and the other still lands.
]]

local V379 = {}
-- V-747 (own switch mods.aoc.v747_fix, default on; CR-893): the game keeps ONE siege filter per faction
-- (ai_service.lua filter_from_key) but its closure asked are_entities_hostile(entity, item) for the figure that
-- happened to make it. Once that figure died its player id is '' (hostile to nobody), so every later siege breaker of
-- the faction found no door, tower or trap for the rest of the session. The filter now asks for the faction it is kept
-- for: are_player_ids_hostile(player_id, owner of the item), the same relation lookup for a living figure.
V379.v747 = false

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v379'))
local _installed = false
local _c = { thinks = 0, gated = 0, passed = 0, err = 0 }
V379.counters = _c

local PATHS = {
   { key = 'ace', path = 'stonehearth_ace.ai.actions.siege.basic_run_to_siege_object',
     src = 'basic_run_to_siege_object' },
   { key = 'stock', path = 'stonehearth.ai.actions.siege.run_to_siege_object',
     src = 'run_to_siege_object' },
}

local function _patch_one(spec)
   local factory = radiant.mods.require(spec.path)
   assert(type(factory) == 'table', spec.key .. '-fabriken saknas')
   local RTS = rawget(factory, '_base_action')
   assert(type(RTS) == 'table', spec.key .. ': _base_action saknas i fabriken')
   assert(rawget(RTS, '_sperf_v379') == nil, spec.key .. ': already patched')
   local old = RTS.start_thinking
   assert(type(old) == 'function', spec.key .. ': start_thinking saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find(spec.src, 1, true)
      and d.linedefined == 8 and d.lastlinedefined == 31,
      spec.key .. ': start_thinking driftad: ' .. tostring(d.short_src)
         .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   RTS._sperf_v379 = true
   RTS._sperf_v379_old = old
   local MPG = require 'lib.mp_gate'

   -- Verbatim replica of :8-31; the ONLY change is entity in the two
   -- combat-state queries. SP-only: a latched multiplayer session runs stock.
   RTS.start_thinking = function(self, ai, entity, args)
      if MPG.latched() then return old(self, ai, entity, args) end
      _c.thinks = _c.thinks + 1
      local assaulting = stonehearth.combat:get_assaulting(entity)
      local defending = stonehearth.combat:get_defending(entity)
      if assaulting or defending then
         _c.gated = _c.gated + 1
         -- One bounded receipt per VM at the first real delivery: stock queried
         -- the wrong entity here and never gated.
         if _c.gated == 1 then log:always('V379 DELIVERED #1 siege gate held for an entity in combat (entity-bound query)') end
         return -- don't interrupt if entity is in combat
      end
      _c.passed = _c.passed + 1

      local player_id = radiant.entities.get_player_id(entity)
      local filter_fn = stonehearth.ai:filter_from_key('stonehearth:run_to_siege', player_id, function(item)
            local is_hostile
            if V379.v747 then
               is_hostile = stonehearth.player:are_player_ids_hostile(player_id, radiant.entities.get_player_id(item))
            else
               is_hostile = stonehearth.player:are_entities_hostile(entity, item)
            end
            if not is_hostile then
               return false
            end
            local entity_data = radiant.entities.get_entity_data(item, 'stonehearth:siege_object')
            local attributes_component = item:get_component('stonehearth:attributes')
            if not entity_data or not attributes_component then
               return false -- not a siege object
            end
            local health = radiant.entities.get_health(item)
            return health and health > 0 -- is it killable
         end)

      ai:set_think_output({ filter_fn = filter_fn })
   end
   return RTS
end

local _patched = {}

local function _install()
   local any = false
   for _, spec in ipairs(PATHS) do
      local ok, r = pcall(_patch_one, spec)
      if ok then
         _patched[spec.key] = r
         any = true
         log:always('V379 %s-varianten patchad', spec.key)
      else
         log:always('V379 %s-varianten SKIPPAD: %s', spec.key, tostring(r))
      end
   end
   assert(any, 'ingen variant kunde patchas')
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local RTS = _patched.ace or _patched.stock
   if not RTS then
      log:always('V379CELL FAIL fails=[fixen inte installerad (v379_fix=true kravs)]')
      return
   end
   local saved_as = stonehearth.combat.get_assaulting
   local saved_df = stonehearth.combat.get_defending
   local saved_ff = stonehearth.ai.filter_from_key
   local saved_pid = radiant.entities.get_player_id
   local ok, err = pcall(function()
      local seen_args = {}
      local in_combat = false
      stonehearth.combat.get_assaulting = function(_, e)
         seen_args[#seen_args + 1] = e
         return in_combat
      end
      stonehearth.combat.get_defending = function(_, e)
         seen_args[#seen_args + 1] = e
         return false
      end
      stonehearth.ai.filter_from_key = function() return function() return true end end
      radiant.entities.get_player_id = function() return 'p1' end
      local outputs = 0
      local fake_ai = { set_think_output = function() outputs = outputs + 1 end }
      local me = { name = 'siegebreaker' }

      -- Arm 1: the queries receive the REAL entity, never self._entity.
      local g0, p0 = _c.gated, _c.passed
      RTS.start_thinking({}, fake_ai, me, {})
      check(seen_args[1] == me and seen_args[2] == me,
         'arm1: combatfragorna far riktiga entityn')
      check(outputs == 1 and _c.passed == p0 + 1,
         'arm1b: utanfor strid passerar gaten och tanker')

      -- Arm 2: in combat -> the gate now actually blocks.
      in_combat = true
      RTS.start_thinking({}, fake_ai, me, {})
      check(outputs == 1 and _c.gated == g0 + 1,
         'arm2: i strid blockerar gaten (ingen think-output)')
   end)
   stonehearth.combat.get_assaulting = saved_as
   stonehearth.combat.get_defending = saved_df
   stonehearth.ai.filter_from_key = saved_ff
   radiant.entities.get_player_id = saved_pid
   if not ok then
      log:always('V379CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V379CELL %s arms=3 (riktig entity + aktiv gate + passage)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V379.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want_fix = radiant.util.get_config('v379_fix', true) == true
   local want_cell = radiant.util.get_config('v379_cell', false) == true
   local want_747 = radiant.util.get_config('v747_fix', true) ~= false
   if not want_fix and not want_cell then
      log:always('PATCH v379_fix SKIPPED (kill switch mods.aoc.v379_fix=false)')
      log:always('PATCH v747_fix SKIPPED (V-379\'s copy of the siege think is not installed)')
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      log:always('PATCH v379_fix %s%s',
         ok and 'INSTALLED (siege-combatgate far riktiga entityn)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      V379.v747 = ok and want_747
      log:always('PATCH v747_fix %s', V379.v747 and 'INSTALLED (the siege filter asks for its faction, not for the figure that made it)'
         or not ok and 'SKIPPED (V-379\'s copy of the siege think is not installed)'
         or 'SKIPPED (kill switch mods.aoc.v747_fix=false)')
      if ok then
         pcall(function()
            require('lib.perf_counters').register('v379', _c)
         end)
      end
   else
      log:always('PATCH v747_fix SKIPPED (V-379\'s copy of the siege think is not installed)')
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v379 cell', 37000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V379CELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V379
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4f44765f
