--[[
   V-839 (core; gate mods.aoc.v839_fix, default on since its fix/control cells, kill switch mods.aoc.v839_fix=false;
   SP-only via lib.mp_gate). Alviun 2026-10-27:
   hearthlings who fight can empty their backpack in the middle of a battle.

   DropCarryingWhenIdle (drop_carrying_when_idle_action.lua:3-28) does stonehearth:idle at priority 1, above the plain
   idle (0): whenever a hearthling with something carried or in its backpack falls into stonehearth:idle it walks a
   few steps per item and drops the whole backpack (drop_backpack_contents_on_ground_action.lua; ACE puts an idle
   breath first, ace_drop_carrying_when_idle_action.lua). In a fight a soldier's top level falls back to idle for a
   moment between attacks, and that moment is spent emptying the backpack.

   Fix: its start_thinking gives no think output while the hearthling has a live combat target
   (combat_state:get_primary_target()); the plain idle runs instead and the next attack is not held up. A think that
   finished before the target appeared still runs, and a patrol also starts by emptying the backpack
   (patrol_action.lua:93), so DropBackpackContentsOnGround.run itself (drop_backpack_contents_on_ground_action.lua:7-28)
   returns without dropping while a live target exists, whoever calls it. Out of combat both bodies run unchanged, so
   the backpack is still emptied once the fight is over. MP keeps stock. Carrier (CR-92, v180 fight with 3 logs per
   soldier): control legs emptied backpacks mid-fight through stonehearth:top > stonehearth:idle and once through
   stonehearth:work > patrol. Other fixes keep a backpack through V839.add_hold at the same two points (V-909, 2026-11-05)
   instead of wrapping these bodies a second time.
]]

local MPGate = require 'lib.mp_gate'

local V839 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v839'))
local _installed = false
local _c = { skipped = 0, run_skipped = 0, mp = 0 }
V839.counters = _c

local _active = false

local function _fighting(entity)
   local cs = entity:get_component('stonehearth:combat_state')
   local t = cs and cs:get_primary_target()
   return t ~= nil and t:is_valid()
end

-- Other fixes hold the backpack through this same seam instead of wrapping it again (V-909: fixtures a builder
-- stashed for its next placements). A hold is predicate(entity) -> true to keep the whole backpack, read under pcall
-- at the same two points as combat; a fault reads as no hold.
local _holds = {}
_c.held = 0
function V839.add_hold(name, fn)
   if type(name) == 'string' and type(fn) == 'function' then _holds[name] = fn end
end
function V839.is_active() return _active end
local function _held(entity)
   for _, fn in pairs(_holds) do
      local ok, keep = pcall(fn, entity)
      if ok and keep == true then return true end
   end
   return false
end

-- true when the installed fix will keep this entity's backpack (the V-838 census books such a call as prevented)
function V839.would_skip(entity)
   if not _active or MPGate.latched() then return false end
   local ok, fighting = pcall(_fighting, entity)
   return ok and fighting == true
end

local function _install()
   local D = radiant.mods.require('stonehearth.ai.actions.drop_carrying_when_idle_action')
   assert(type(D) == 'table' and type(D.start_thinking) == 'function', 'DropCarryingWhenIdle.start_thinking missing')
   assert(rawget(D, '_aoc_v839') == nil, 'already patched')
   local d = debug.getinfo(D.start_thinking, 'S')
   assert(tostring(d.short_src):find('drop_carrying_when_idle_action', 1, true) and d.linedefined == 17 and d.lastlinedefined == 28,
      'start_thinking is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local B = radiant.mods.require('stonehearth.ai.actions.drop_backpack_contents_on_ground_action')
   assert(type(B) == 'table' and type(B.run) == 'function', 'DropBackpackContentsOnGround.run missing')
   local dr = debug.getinfo(B.run, 'S')
   assert(tostring(dr.short_src):find('drop_backpack_contents_on_ground_action', 1, true) and dr.linedefined == 7 and dr.lastlinedefined == 28,
      'DropBackpackContentsOnGround.run is not the stock body: ' .. tostring(dr.short_src) .. ':' .. tostring(dr.linedefined))
   local orig = D.start_thinking
   local orig_run = B.run
   D._aoc_v839 = true
   B.run = function(self, ai, entity, args, ...)
      if not MPGate.latched() then
         local ok, fighting = pcall(_fighting, entity)
         if ok and fighting then
            _c.run_skipped = _c.run_skipped + 1
            return
         end
         if _held(entity) then
            _c.held = _c.held + 1
            return
         end
      end
      return orig_run(self, ai, entity, args, ...)
   end
   D.start_thinking = function(self, ai, entity, args, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ai, entity, args, ...)
      end
      local ok, fighting = pcall(_fighting, entity)
      if ok and fighting then
         _c.skipped = _c.skipped + 1
         return
      end
      if _held(entity) then
         _c.held = _c.held + 1
         return
      end
      return orig(self, ai, entity, args, ...)
   end
end

function V839.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v839_fix', true) == false then
      log:always('PATCH v839_fix SKIPPED (kill switch mods.aoc.v839_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v839_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   _active = true
   pcall(function() require('lib.perf_counters').register('v839', _c) end)
   log:always('PATCH v839_fix INSTALLED (a hearthling with a live combat target does not stop to empty its backpack; out of combat stock; MP keeps stock)')
end

return V839
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 75f58af2
