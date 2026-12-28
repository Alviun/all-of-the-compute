--[[
   V-1736 Weather that only counts by day (gate v1736_fix, default on; kill switch mods.aoc.v1736_fix=false; server;
   ACE; MPGate first).

   1. Animals. ACE sends a pasture animal to its bed while the weather harms it out in the open
      (pasture_animal_sleep_in_bed_in_bad_weather_action.lua:32-78). Hot and stagnant days harm it by day only
      (sunny_hot.json: "time": "day"), and the weather itself reads that time before it puts anything on the animal
      (ace_weather_state.lua:151-172), but the action takes the harm's name and drops its time. So through the whole
      night after a hot day, and before its noon, animals that were not tired could go to bed for a heat that was not
      there.
      Fix: a harm whose time is not now does not send the animal to bed. The action's own ten-minute look goes on, so
      the bed is there when the time comes. Weather that harms at all hours, and an animal's ordinary sleep, are ACE's.
      Pets have the same action in ACE's files, but nothing gives it to them.

   2. The clock (page half: ui/perf_probe/v1736_daynote.js). The picture of today's weather lists what it may change
      into. A day changes once (ace_weather_state.lua:68: no second draw after a change), but the list stayed after the
      change had come. changed_today() says whether today's weather is such a change: the weather before it had been
      aiming at it. Nothing is stored, and what a day is going to do is never told.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1736'))
local _installed = false
local _c = { not_now = 0, to_ace = 0, delivered = 0, asked = 0, changed = 0 }
V.counters = _c
V.on = false

V.PIN = { 'pasture_animal_sleep', '_rethink', { 'stonehearth_ace/ai/actions/pasture_animal/pasture_animal_sleep_in_bed_in_bad_weather_action.lua' }, 32, 78, 'bb45f7ca:1725' }

-- does the weather put this harm on an animal at this time? The reading of ACE's _apply_buffs.
local function _now(harm)
   if type(harm) == 'string' then return true end
   local cal = stonehearth.calendar
   if harm.time == 'day' then return cal:is_daytime() == true end
   if harm.time == 'night' then return not cal:is_daytime() end
   if type(harm.time) == 'number' and type(harm.end_time) == 'number' then
      local hour = cal:get_time_and_date().hour
      return harm.time < hour and hour < harm.end_time
   end
   return false
end
V._now = _now

-- true: something harms an animal out there now; 'later': only at other times of the day; nil: nothing at all
function V.harm(harms)
   local later
   for _, harm in ipairs(harms or {}) do
      local uri = type(harm) == 'table' and harm.debuff or harm
      local json = radiant.resources.load_json(uri)
      if json and json.axis == 'debuff' then
         if _now(harm) then return true end
         later = 'later'
      end
   end
   return later
end

local function _incapacitated(entity)
   local ic = entity:get_component('stonehearth:incapacitation')
   return ic and ic:is_incapacitated()
end

function V._install_animals(cls)
   local body = rawget(cls, '_rethink')
   local ok, why = require('patches.v098_lazy_matmap').matches(body, V.PIN)
   assert(ok, '_rethink is not the body of ACE 0.9.6.23: ' .. tostring(why))
   V._body = body
   cls._rethink = function(self, ...)
      local entity = self._entity
      if MPGate.latched() or not entity or not entity:is_valid() or _incapacitated(entity) then
         return body(self, ...)
      end
      local weather = stonehearth.weather:get_current_weather()
      if not weather or V.harm(weather:get_unsheltered_animal_debuffs()) ~= 'later' then
         _c.to_ace = _c.to_ace + 1
         return body(self, ...)
      end
      _c.not_now = _c.not_now + 1
      if not self._recheck_timer then   -- ACE's own look, kept through the hours in between; stop_thinking ends it
         self._recheck_timer = stonehearth.calendar:set_interval("bad weather bed timer", '10m', function()
            self:_rethink()
         end)
      end
      if self._ready then
         self._ready = false
         self._ai:clear_think_output()
      end
      if _c.delivered < 3 then
         _c.delivered = _c.delivered + 1
         log:always('V1736 DELIVERED #%d an animal is not sent to bed for a weather that harms at other hours', _c.delivered)
      end
   end
end

-- has today's weather already changed? { changed, uri }
function V.changed_today()
   _c.asked = _c.asked + 1
   local sv = V.on and stonehearth.weather and stonehearth.weather._sv
   local cur, last = sv and sv.current_weather_state, sv and sv.last_weather_state
   if not cur or not cur._sv then return { changed = false } end
   local changed = last ~= nil and last._sv ~= nil and last._sv._target_dynamic_weather ~= nil
      and last._sv._target_dynamic_weather == cur._sv.uri and cur._sv._dynamic_weather_timer == nil
   if changed then _c.changed = _c.changed + 1 end
   return { changed = changed, uri = cur._sv.uri }
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1736_fix SKIPPED (ACE absent)')
      return
   end
   if radiant.util.get_config('v1736_fix', true) == false then
      log:always('PATCH v1736_fix SKIPPED (kill switch mods.aoc.v1736_fix=false)')
      return
   end
   V.on = true
   local ok, err = pcall(function()
      local f = radiant.mods.load_script('stonehearth_ace:actions:pasture_animal:sleep_in_bed_in_bad_weather')
      local cls = type(f) == 'table' and rawget(f, '_base_action')
      assert(type(cls) == 'table', 'the action has no class')
      V._install_animals(cls)
   end)
   pcall(function() require('lib.perf_counters').register('v1736', _c) end)
   log:always('PATCH v1736_fix %s', ok and 'INSTALLED (animals go to bed for a weather only at the hours it harms; the clock knows a day that has changed)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file acedbd00
