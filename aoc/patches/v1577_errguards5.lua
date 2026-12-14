--[[
   Two ACE errors from the voluntary diagnostics (the overview of 2026-12-12 after 0.99.7), each ended by a narrow guard
   outside a pinned body with its own kill switch (default on); server, MPGate first; ACE only. Every other call
   reaches the body unchanged; a pin that does not match leaves that body alone (SKIPPED with the reason).

   V-1577 v1577_fix  ACE's water component reads stonehearth.weather:get_current_weather():is_rain() in evaporate
          (monkey_patches/ace_water_component.lua:329-343), in _grow_region (:660-746, at :663) and in
          _subtract_wetting_volume (:748-755, at :749: the first wet block of a new body, water_component.lua:200,
          and every block the growth wets). These three are all of ACE's unchecked reads of the weather.
          WeatherService:get_current_weather (weather_service.lua:78-80) answers nil until the weather is initialised:
          the service waits for the seasons (:40-47), and _switch_to clears the field before the next weather is made
          (ace_weather_service.lua:49-60). Evaporation under the hydrology tick (1e651012) and growth under a water
          sponge's tick (b4d772ee) then stop with "attempt to index a nil value", at every tick while there is no
          weather. ACE's own AceWeatherService:is_rain (:139-142) answers no rain without a weather; the water code
          does not use it. With no current weather the three bodies now run with a weather that is not rain: for the
          length of the call the weather service's instance answers a stand-in from get_current_weather (set with
          rawset, the earlier raw value put back, also when the body raises; the body's own error is raised again
          with its traceback). The evaporate slot of the class is V-1222's (its wrapper is the only one V-1097
          accepts there), so this guard sits inside it: V-1222's install hands ACE's pinned body through
          inner_evaporate below. Without V-1222 only the growth is guarded. The two growth slots have no other
          wrapper; inside a guarded _grow_region the inner body sees the stand-in and runs unguarded.
   V-1578 v1578_fix  ACE's buff script equip_during_buff (data/buffs/scripts/equip_during_buff.lua:38-43) asks the
          equipment component to put back what the buff swapped out. AceEquipmentComponent:reset_cached
          (monkey_patches/ace_equipment_component.lua:290-312) equips the kept old item without checking that the
          entity still exists; equip_item reads its id (:89) and the engine raises "invalid reference in native
          get_id" (46c392be; 9830a107 is the outer frame in the buff's destroy). The rest of the reset never runs: the
          cached record stays and the buff's temporary equipment stays on. A cached record of the key whose old item
          is no longer a valid entity now has it cleared first, so the body takes its own branch for "no old item"
          (the temporary equipment comes off and is destroyed, the record is cleared).
]]

local MPGate = require 'lib.mp_gate'

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1577'))

local _installed = false
local _c = { no_weather_evaporate = 0, no_weather_grow = 0, no_weather_wet = 0, old_item_gone = 0, mp = 0, faults = 0,
             delivered_1577 = 0, delivered_1578 = 0 }
G.counters = _c
G._cell_active = false

G.PIN = {
   v1577_evaporate = { 'stonehearth_ace/monkey_patches/ace_water_component.lua', 329, 343, 'be1c5512:566' },
   v1577_grow = { 'stonehearth_ace/monkey_patches/ace_water_component.lua', 660, 746, 'e47a169b:3901' },
   v1577_wet = { 'stonehearth_ace/monkey_patches/ace_water_component.lua', 748, 755, 'b34e9866:545' },
   v1578 = { 'stonehearth_ace/monkey_patches/ace_equipment_component.lua', 290, 312, '01c311f3:958' },
}

G._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   weather = function() return stonehearth.weather end,
}

-- what the three water bodies ask a weather: is it rain?
G.NO_WEATHER = { is_rain = function() return false end }
local function _stand_in() return G.NO_WEATHER end

-- the weather service when it has no current weather, else false
local function _without_weather()
   local ws = G._deps.weather()
   if type(ws) == 'table' and ws:get_current_weather() == nil then return ws end
   return false
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = G._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
G._pinned = _pinned

local function _delivered(n, text, ...)
   if G._cell_active or _c['delivered_' .. n] ~= 0 then return end
   _c['delivered_' .. n] = 1
   local args = { ... }
   pcall(function() log:always('V' .. n .. ' DELIVERED #1 ' .. text, unpack(args)) end)
end

local function _mp()
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return true
   end
   return false
end

------------------------------------------------------------------------------------------------------------ V-1577
-- counter: the name of the counter for this body
function G.wrap_no_weather(orig, counter, what)
   return function(self, ...)
      if _mp() then return orig(self, ...) end
      local ok, ws = pcall(_without_weather)
      if not (ok and ws) then return orig(self, ...) end
      _c[counter] = _c[counter] + 1
      _delivered(1577, 'a water body\'s %s ran without a current weather as with no rain instead of the error at ace_water_component.lua', what)
      local args, n = { ... }, select('#', ...)
      local prev = rawget(ws, 'get_current_weather')
      rawset(ws, 'get_current_weather', _stand_in)
      local res = { xpcall(function() return orig(self, unpack(args, 1, n)) end, debug.traceback) }
      rawset(ws, 'get_current_weather', prev)
      if not res[1] then error(res[2], 0) end
      return unpack(res, 2, table.maxn(res))
   end
end

-- V-1222's install hands ACE's evaporate through here before it wraps it: the class slot stays V-1222's. Anything
-- but the pinned body, the kill switch or baseline mode: the body as it came.
G._evaporate_inner = false
function G.inner_evaporate(orig)
   if radiant.util.get_config('patches_enabled', true) == false or radiant.util.get_config('v1577_fix', true) == false then return orig end
   if not _pinned(orig, G.PIN.v1577_evaporate) then return orig end
   G._evaporate_inner = true
   return G.wrap_no_weather(orig, 'no_weather_evaporate', 'evaporation')
end

-- both growth slots or neither
function G.install_water(WC)
   assert(type(WC) == 'table' and rawget(WC, '_aoc_v1577') == nil, 'WaterComponent missing or already patched')
   local ok, why = _pinned(rawget(WC, '_grow_region'), G.PIN.v1577_grow)
   assert(ok, '_grow_region is not the pinned body: ' .. tostring(why))
   ok, why = _pinned(rawget(WC, '_subtract_wetting_volume'), G.PIN.v1577_wet)
   assert(ok, '_subtract_wetting_volume is not the pinned body: ' .. tostring(why))
   rawset(WC, '_aoc_v1577', true)
   WC._grow_region = G.wrap_no_weather(rawget(WC, '_grow_region'), 'no_weather_grow', 'growth')
   WC._subtract_wetting_volume = G.wrap_no_weather(rawget(WC, '_subtract_wetting_volume'), 'no_weather_wet', 'first wet block')
end

------------------------------------------------------------------------------------------------------------ V-1578
function G.wrap_reset_cached(orig)
   return function(self, key, ...)
      if not _mp() then
         local ok = pcall(function()
            local cached = self._sv.cached_equipment
            if type(cached) ~= 'table' then return end
            for slot, item in pairs(cached) do
               if type(item) == 'table' and item.key == key and item.old ~= nil then
                  local old = item.old
                  local okv, valid = pcall(function() return old:is_valid() end)
                  if not (okv and valid) then
                     item.old = nil
                     _c.old_item_gone = _c.old_item_gone + 1
                     _delivered(1578, 'a buff ended whose swapped-out item (slot %s) no longer exists: the buff\'s own equipment came off instead of the error "invalid reference in native get_id"',
                        tostring(slot))
                  end
               end
            end
         end)
         if not ok then _c.faults = _c.faults + 1 end
      end
      return orig(self, key, ...)
   end
end

function G.install_equipment(EC)
   assert(type(EC) == 'table' and rawget(EC, '_aoc_v1578') == nil, 'EquipmentComponent missing or already patched')
   local ok, why = _pinned(rawget(EC, 'reset_cached'), G.PIN.v1578)
   assert(ok, 'reset_cached is not the pinned body: ' .. tostring(why))
   rawset(EC, '_aoc_v1578', true)
   EC.reset_cached = G.wrap_reset_cached(rawget(EC, 'reset_cached'))
end

---------------------------------------------------------------------------------------------------------- install
local KEYS = { 'v1577_fix', 'v1578_fix' }

local function _one(key, what, fn)
   if radiant.util.get_config(key, true) == false then
      log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', key, key)
      return
   end
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED (%s)', key, what)
   else
      log:always('PATCH %s SKIPPED err=%s', key, tostring(err))
   end
end

local function _req(path) return radiant.mods.require(path) end

function G.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function G._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function G.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, key in ipairs(KEYS) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', key) end
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      for _, key in ipairs(KEYS) do
         if radiant.util.get_config(key, true) == false then
            log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', key, key)
         else
            log:always('PATCH %s SKIPPED (ACE not present)', key)   -- both bodies are ACE's
         end
      end
      return
   end
   if radiant.util.get_config('v1577_fix', true) == false then
      log:always('PATCH v1577_fix SKIPPED (kill switch mods.aoc.v1577_fix=false)')
   else
      local ok, err = pcall(function() G.install_water(_req('stonehearth.components.water.water_component')) end)
      if ok then
         log:always('PATCH v1577_fix INSTALLED (a water body grows without a current weather as with no rain instead of an error; evaporation: %s)',
            G._evaporate_inner and 'guarded inside the wrapper of V-1222' or 'not guarded (V-1222 is not installed on the pinned body)')
      else
         log:always('PATCH v1577_fix SKIPPED err=%s', tostring(err))
      end
   end
   _one('v1578_fix', 'a buff whose swapped-out item no longer exists ends without an error and takes its own equipment off', function()
      G.install_equipment(_req('stonehearth.components.equipment.equipment_component'))
   end)
   pcall(function() require('lib.perf_counters').register('v1577', _c) end)
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1c1f7d02
