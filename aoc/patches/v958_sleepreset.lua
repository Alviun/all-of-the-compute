--[[
   V-958 A sleep action that stops before the citizen fell asleep no longer counts as a whole sleep (kill switch
   v958_fix=false; server, MPGate first; with and without ACE).

   The stop of every sleep action calls SleepinessObserver:finish_sleeping (sleep_in_bed_adjacent_action.lua:35-49,
   sleep_in_current_bed_action.lua:45-55, sleep_on_ground_adjacent_action.lua:15-18, ACE's two stop bodies), also when
   the action stops before start_sleeping ran: the yawn was interrupted, the bed was taken, the citizen was called
   away. _update_sleepiness (sleepiness_observer.lua:241-264) then measures from _sv.started_sleeping_time, which
   start_sleeping sets and nothing clears, so it still holds the start of the PREVIOUS sleep, about a day ago: the
   rested ratio is 1, sleepiness drops to rested, the slept thoughts are added and stonehearth:finished_sleeping fires.
   Stock's own comment (:242) reads the field as "nil when the action never ran".

   Fix, in finish_sleeping:
     - once the shipped body has run, the start time is cleared, so a later stop without a sleep finds nil and stock's
       own early return applies (sleepiness untouched, no thoughts, no event);
     - with ACE, whose start_sleeping sets _sv.asleep and whose finish_sleeping clears it
       (ace_sleepiness_observer.lua:42-54), a stop that finds a start time but no asleep flag is a stop without a
       sleep: the stale start time is cleared before the shipped body runs. This covers the first such stop after a
       save made without the fix.
   A sleep in progress across a save keeps its start time and its flag (no finish runs), so resume_sleeping (:203-220)
   continues it as shipped. Citizens whose sleep was cut off before it began now stay tired and sleep again.
]]

local MPGate = require 'lib.mp_gate'

local V958 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v958'))
local _installed = false
local _c = { finished = 0, cleared = 0, unslept = 0, stale = 0, mp = 0, faults = 0, delivered = 0 }
V958.counters = _c
V958._cell_active = false

local CLASS = 'stonehearth.ai.observers.sleepiness_observer'
local STOCK = 'ai/observers/sleepiness_observer'
local ACE = 'monkey_patches/ace_sleepiness_observer'
-- release-949 sleepiness_observer.lua; ACE 0.9.6.22 ace_sleepiness_observer.lua
local PINS = {
   _update_sleepiness = { STOCK, 241, 264 },
   resume_sleeping = { STOCK, 203, 220 },
}
local FINISH_STOCK = { STOCK, 222, 238 }
local FINISH_ACE = { ACE, 49, 54 }

-- observers whose start time this module cleared in this session (a nil start time alone can also be a citizen that
-- never slept)
local _cleared = setmetatable({}, { __mode = 'k' })

local function _is(fn, pin)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source):gsub('\\', '/'):find(pin[1], 1, true) ~= nil and d.linedefined == pin[2] and d.lastlinedefined == pin[3]
end

local function _receipt(what)
   if V958._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V958 DELIVERED #1 a sleep action stopped before the citizen fell asleep and gave no rest (%s); stock counts the time since the previous sleep as a whole sleep', what) end)
end

-- before the shipped body: true when this stop comes without a sleep
local function _before(self, ace)
   local sv = self._sv
   if sv.started_sleeping_time == nil then
      if _cleared[self] then
         _c.unslept = _c.unslept + 1
         _receipt('no start time')
      end
      return
   end
   if ace and sv.asleep ~= true then
      -- a start time without ACE's asleep flag is the previous sleep's
      sv.started_sleeping_time = nil
      _cleared[self] = true
      self.__saved_variables:mark_changed()
      _c.stale = _c.stale + 1
      _receipt('stale start time')
   end
end

local function _after(self)
   local sv = self._sv
   if sv.started_sleeping_time ~= nil then
      sv.started_sleeping_time = nil
      _cleared[self] = true
      self.__saved_variables:mark_changed()
      _c.cleared = _c.cleared + 1
   end
end

function V958._wrap(orig, ace)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      _c.finished = _c.finished + 1
      if not pcall(_before, self, ace) then _c.faults = _c.faults + 1 end
      local a, b = orig(self, ...)
      if not pcall(_after, self) then _c.faults = _c.faults + 1 end
      return a, b
   end
end

function V958._install(C)
   assert(type(C) == 'table', 'SleepinessObserver missing')
   assert(rawget(C, '_aoc_v958') == nil, 'already patched')
   for name, pin in pairs(PINS) do
      assert(_is(C[name], pin), name .. ' is not the stock body')
   end
   local finish = C.finish_sleeping
   local ace = _is(finish, FINISH_ACE)
   assert(ace or _is(finish, FINISH_STOCK), 'finish_sleeping is neither the stock nor the ACE body')
   if ace then
      assert(_is(rawget(C, '_ace_old_finish_sleeping'), FINISH_STOCK), 'ACE finish_sleeping does not wrap the stock body')
      assert(type(C.is_asleep) == 'function', 'ACE is_asleep missing')
   end
   C._aoc_v958 = true
   C.finish_sleeping = V958._wrap(finish, ace)
   return ace
end

function V958.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v958_fix', true) == false then
      log:always('PATCH v958_fix SKIPPED (kill switch mods.aoc.v958_fix=false)')
      return
   end
   local ok, r = pcall(function() return V958._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v958', _c) end) end
   log:always('PATCH v958_fix %s', ok and ('INSTALLED (a sleep action stopped before the citizen fell asleep gives no rest; ' .. (r and 'ACE' or 'stock') .. ' finish_sleeping; MP keeps stock)')
      or ('SKIPPED err=' .. tostring(r)))
end

return V958
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a12eb359
