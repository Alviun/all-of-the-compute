--[[
   V-557 Glory ends at its last wave instead of hanging in an empty wave 512 (gate v557_fix, default on; kill switch
   mods.aoc.v557_fix=false; server, with ACE; MPGate first).

   ACE's GloryTownBonus (data/town_bonuses/glory_town_bonus.lua, the stonehearth path ACE overrides) starts at level 1
   and spawns the waves whose bit is set in the level (WAVES masks 1..256). After 511 completed waves the level is 512:
   no mask matches, spawn_next_wave (:139-158) swaps Spawn for Abandon and stores an empty current_wave, no member can
   die, so no callback ever ends it; Abandon (:160-183) walks the empty table and leaves it; a load keeps the empty
   table and activate (:122-132) puts Abandon back. The hearth is stuck for good.

   Alviun's choice (G-1080, 2026-10-09): the content ends there, no more enemies or rewards. Fix:
     * spawn_next_wave at a level with no wave left spawns nothing and takes the Spawn command off the hearth;
     * the death callback that completes wave 511 lets ACE do everything (level 512, its bulletin, Spawn back), then
       takes Spawn off that hearth;
     * a save already holding the empty wave at 512+ is released at load (no wave, Abandon off), and at load Spawn is
       taken off the town's own hearth at 512+ (the commands component restores the hearth's base commands).
   Every level below 512 and every wave with members is ACE's. MP runs ACE's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v557'))
local _installed = false
local _c = { refused = 0, ended = 0, released = 0, spawn_removed = 0, delegated_mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local LAST_LEVEL = 512    -- 1 + the sum of every WAVES mask (1..256)
local SPAWN = 'stonehearth:commands:spawn_glory_wave'
local ABANDON = 'stonehearth:commands:abandon_glory_wave'
local BONUS = 'stonehearth:town_bonus:glory'

local function delivered(what)
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V557 DELIVERED #1 %s', what)
   end
end

local function done(bonus)
   local level = bonus._sv.glory_level
   return type(level) == 'number' and level >= LAST_LEVEL
end

local function drop(entity, uri)
   if not (entity and entity:is_valid()) then return false end
   local commands = entity:get_component('stonehearth:commands')
   if not (commands and commands:has_command(uri)) then return false end
   commands:remove_command(uri)
   return true
end

-- The town's own hearth, only while this bonus is the town's glory bonus.
local function own_hearth(bonus)
   local town = stonehearth.town:get_town(bonus._sv.player_id)
   if not (town and town:get_town_bonus(BONUS) == bonus) then return nil end
   return town:get_hearth()
end

local function pin(Class, name, lo, hi)
   local fn = Class[name]
   if type(fn) ~= 'function' then error(name .. ' missing', 0) end
   local d = debug.getinfo(fn, 'S')
   if not (tostring(d.source):gsub('\\', '/'):find('data/town_bonuses/glory_town_bonus', 1, true) and d.linedefined == lo and d.lastlinedefined == hi) then
      error(name .. ' is not the expected ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   return fn
end

function V._wrap(G)
   if type(G) ~= 'table' then error('GloryTownBonus missing', 0) end
   if rawget(G, '_aoc_v557') ~= nil then error('already patched', 0) end
   local old_activate = pin(G, 'activate', 122, 132)
   local old_spawn = pin(G, 'spawn_next_wave', 139, 158)
   local old_died = pin(G, '_on_wave_member_died', 229, 250)
   G._aoc_v557 = true

   G.spawn_next_wave = function(self, source_entity, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_spawn(self, source_entity, ...)
      end
      if self._sv.current_wave or not done(self) then
         return old_spawn(self, source_entity, ...)
      end
      _c.refused = _c.refused + 1
      if drop(source_entity, SPAWN) then _c.spawn_removed = _c.spawn_removed + 1 end
      delivered('the last glory wave was done: no empty wave, the Spawn command taken off')
      return false
   end

   G._on_wave_member_died = function(self, entity, ...)
      local hearth = self._sv.summon_source_entity
      local r = old_died(self, entity, ...)
      if not MPGate.latched() and self._sv.current_wave == nil and done(self) then
         _c.ended = _c.ended + 1
         if drop(hearth, SPAWN) then _c.spawn_removed = _c.spawn_removed + 1 end
         delivered('the last glory wave was completed: the Spawn command taken off the hearth')
      end
      return r
   end

   G.activate = function(self, ...)
      if MPGate.latched() or not done(self) then
         return old_activate(self, ...)
      end
      local wave = self._sv.current_wave
      if type(wave) == 'table' and next(wave) == nil then
         -- the empty wave of an older save: no member can end it
         local hearth = self._sv.summon_source_entity
         self._sv.current_wave = nil
         self._sv.summon_source_entity = nil
         self.__saved_variables:mark_changed()
         drop(hearth, ABANDON)
         _c.released = _c.released + 1
         delivered('an empty glory wave 512 from an older save was released')
      end
      local r = old_activate(self, ...)
      if self._sv.current_wave == nil then
         radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
            local ok, err = pcall(function()
               if done(self) and self._sv.current_wave == nil and drop(own_hearth(self), SPAWN) then
                  _c.spawn_removed = _c.spawn_removed + 1
               end
            end)
            if not ok then _c.faults = _c.faults + 1; log:error('V557 hearth command check failed: %s', tostring(err)) end
         end)
      end
      return r
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v557_fix', true) == false then
      log:always('PATCH v557_fix SKIPPED (kill switch mods.aoc.v557_fix=false)')
      return
   end
   local ok, err = pcall(function() V._wrap(radiant.mods.require('stonehearth.data.town_bonuses.glory_town_bonus')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v557', _c) end) end
   log:always('PATCH v557_fix %s', ok and 'INSTALLED (glory ends at its last wave: no empty wave 512, Spawn taken off the hearth, an older save\'s empty wave released at load; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d965cd15
