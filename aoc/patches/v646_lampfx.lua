--[[
   V-646 / V-657 (gate v646_fix, default on; kill switch mods.aoc.v646_fix=false; SP/MP via lib.mp_gate): a lamp whose
   light_effect alias is in no manifest throws on every lighting. ACE's two copper lanterns (effects:moonbell_garden /
   effects:moonbell_wall) and the Mountain Folk mason pedestal (stonehearth:effects:mountain_folk:mason:pedestal_flame,
   light_policy always_on, so already at creation) reach ACE's light_on (ace_lamp_component.lua:234-252), whose
   run_effect (:241-243) fails in EffectTracks (effect_tracks.lua:41) after the engine's "no alias named" row; the rest
   of light_on -- the warmth buff, the light_changed event, mark_changed -- never runs, while is_lit is already true.
   Fix: before ACE's light_on, a lamp whose light effect does not load gets an empty running effect (stop is a no-op),
   so light_on skips only run_effect and completes as for a lamp without a light effect; light_off and destroy stop the
   empty effect as they stop a real one. Lamps whose effect loads, and the choice of a replacement light, are untouched:
   the lamp still shows no flame. Unknown body: SKIPPED.
]]

local MPGate = require 'lib.mp_gate'
local RF = require 'lib.runtime_fault'

local V646 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v646'))
local _installed = false
local _c = { skipped = 0, checked = 0, mp = 0, delivered = 0 }
V646.counters = _c
V646._cell_active = false

V646.PIN = { 'monkey_patches/ace_lamp_component.lua', 234, 252 }
local NO_EFFECT = { stop = function() end }
V646.NO_EFFECT = NO_EFFECT
local _missing = {}   -- alias -> true (does not load) / false (loads); aliases are fixed for the session

local function _effect_missing(alias)
   local m = _missing[alias]
   if m == nil then
      m = radiant.resources.load_json(alias, true, false) == nil
      _missing[alias] = m
   end
   return m
end
V646._effect_missing = _effect_missing

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local LC = radiant.mods.require('stonehearth.components.lamp.lamp_component')
   assert(type(LC) == 'table', 'LampComponent missing')
   assert(rawget(LC, '_aoc_v646') == nil, 'already patched')
   local old = LC.light_on
   assert(type(old) == 'function', 'light_on missing')
   local d = debug.getinfo(old, 'S')
   local src = tostring(d.source or d.short_src):gsub('\\', '/')
   local p = V646.PIN
   assert(src:find(p[1], 1, true) and d.linedefined == p[2] and d.lastlinedefined == p[3],
      'light_on is not ACE\'s body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   LC._aoc_v646 = true
   LC.light_on = function(self, ...)
      if not MPGate.latched() then
         local fx = self._sv.light_effect
         if fx and not self._running_effect then
            local ok, missing = pcall(_effect_missing, fx)
            if not ok then
               RF.once('v646.effect_check', missing)
            elseif missing then
               self._running_effect = NO_EFFECT
               _c.skipped = _c.skipped + 1
               if _c.delivered == 0 and not V646._cell_active then
                  _c.delivered = 1
                  log:always('V646 DELIVERED #1 a lamp with the missing light effect %s lit without the effect error', tostring(fx))
               end
            end
         end
      else
         _c.mp = _c.mp + 1
      end
      return old(self, ...)
   end
end

function V646.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v646_fix', true) == false then
      log:always('PATCH v646_fix SKIPPED (kill switch mods.aoc.v646_fix=false)')
      return
   end
   if radiant.util.get_config('v645_census', false) == true then
      log:always('PATCH v646_fix SKIPPED (v645_census owns light_on)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v646_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v646', _c) end)
   log:always('PATCH v646_fix INSTALLED (a lamp whose light effect is in no manifest lights without the effect error and finishes light_on)')
end

return V646
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aa55a55f
