--[[
   V-1222 A water sponge on wet ground while it rains (gate v1222_fix, default on; kill switch mods.aoc.v1222_fix=false;
   server, with ACE; MP runs stock via lib.mp_gate).

   ACE's WaterComponent:evaporate(amount) (ace_water_component.lua:329-343) answers 0 while it rains, and the water
   sponge reads its answer as the volume it did not remove (water_sponge_component.lua:508-517:
   evaporate(volume / wetting_volume) * wetting_volume). The sponge therefore counts everything as removed although
   the rain branch removes nothing: its container gains water nobody took, every hydrology tick while it rains.
   (0.9.6.21b returned nothing there and raised nil arithmetic inside the hydrology tick; 0.9.6.22 took the
   `return 0` of commit 4870a49, which ends the error and leaves the phantom water.)

   Fix: a call with an amount while it rains still runs ACE's body (it stamps _last_evaporation_time and removes
   nothing), then answers the amount: nothing was removed. A call without an amount (the game's own evaporation) is
   ACE's. The 0.9.6.22 evaporate body is pinned and so is the sponge body that reads the answer; any other shape
   stays ACE's.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1222'))

local WATER = 'stonehearth.components.water.water_component'
local SPONGE = 'stonehearth_ace.components.water_tools.water_sponge_component'
local EVAP_SRC = 'stonehearth_ace/monkey_patches/ace_water_component.lua'
V.PINS_EVAPORATE = {
   -- ACE 0.9.6.22 (`return 0` in rain); V-1097 pins the wrapper below by its lines (v1097_world.lua PIN_V1222)
   steam = { EVAP_SRC, 329, 343, 'be1c5512:566' }, steam_23b = { EVAP_SRC, 329, 343, 'fa4f7ffb:521' },  -- 23b: weather:is_rain(), nil-safe; still 0 in rain
}
V.PIN_SPONGE = { 'stonehearth_ace/components/water_tools/water_sponge_component.lua', 508, 517, '81374523:616' }

local _installed, _wrapped = false, false
local _c = { rain_calls = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.shape = nil

local function _is_rain()
   local st = stonehearth.weather:get_current_weather()
   return st ~= nil and st:is_rain() == true
end

function V._wrap(orig)
   return function(self, amount, ...)
      if amount == nil or MPGate.latched() then
         if amount ~= nil then _c.mp = _c.mp + 1 end
         return orig(self, amount, ...)
      end
      local ok, rain = pcall(_is_rain)
      if not ok then
         _c.faults = _c.faults + 1
         return orig(self, amount, ...)
      end
      if not rain then
         return orig(self, amount, ...)
      end
      -- ACE's rain branch stamps the evaporation time and removes nothing (the pinned body)
      orig(self, amount, ...)
      _c.rain_calls = _c.rain_calls + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         log:always('V1222 DELIVERED #1 a water sponge on wet ground in rain left the water in place without an error')
      end
      return amount
   end
end

-- ACE's pinned body through V-1577's guard (patches/v1577_errguards5.lua inner_evaporate); the body itself when that
-- module cannot answer
function V._inner(orig)
   local ok, fn = pcall(function() return require('patches.v1577_errguards5').inner_evaporate(orig) end)
   return (ok and type(fn) == 'function') and fn or orig
end

function V._install(C, S)
   assert(type(C) == 'table', 'WaterComponent missing')
   assert(type(S) == 'table', 'WaterSpongeComponent missing')
   assert(rawget(C, '_aoc_v1222') == nil, 'already patched')
   local ok_s, why_s = TIG._matches(rawget(S, '_try_remove_water'), V.PIN_SPONGE)
   assert(ok_s, '_try_remove_water is not the pinned ACE body: ' .. tostring(why_s))
   local orig = rawget(C, 'evaporate')
   local shape, why = nil, nil
   for name, pin in pairs(V.PINS_EVAPORATE) do
      local ok, w = TIG._matches(orig, pin)
      if ok then shape = name else why = w end
   end
   assert(shape, 'evaporate is not a pinned ACE body: ' .. tostring(why))
   C._aoc_v1222 = true
   C.evaporate = V._wrap(V._inner(orig))   -- V-1577's guard for a missing weather sits inside this wrapper (the slot stays this fix's)
   V.shape = shape
   return shape
end

function V.state()
   local out = { installed = _wrapped and 1 or 0, shape = tostring(V.shape) }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1222_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1222_fix', true) == false then
      log:always('PATCH v1222_fix SKIPPED (kill switch mods.aoc.v1222_fix=false)')
      return
   end
   local ok, res = pcall(function() return V._install(radiant.mods.require(WATER), radiant.mods.require(SPONGE)) end)
   _wrapped = ok
   if ok then
      pcall(function() require('lib.perf_counters').register('v1222', _c) end)
      log:always('PATCH v1222_fix INSTALLED (a water sponge on wet ground in rain leaves the water in place instead of an error; ACE body %s; MP runs stock)', tostring(res))
   else
      log:always('PATCH v1222_fix SKIPPED err=%s', tostring(res))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 22976843
