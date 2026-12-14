--[[
   V-435 census + scaling fixture (G-556). Two gates, default OFF:

     v435_census   record-only wraps on the REAL pasture action class
                   (reached through the compound factory's
                   _base_action): start/stop_thinking activations,
                   _rethink count and raw-clock wall, ready
                   set/clear transitions and live recheck timers.
                   Positive activation control per G-556: zeros are
                   only readable when activations>0.
     v435_scale    DISPOSABLE worlds only: spawns
                   stonehearth_ace:rabbit:pasture (the collar rides
                   the uri via added_equipment) staged 1/50/200, then
                   drives the REAL weather chain with
                   set_weather_override: rain (deterministic debuff
                   positive), >=5 real 10m-rechecks inside the rain
                   window, cloudy:chilly (all-buff negative control),
                   nil restore. A census row per phase.

     v435_night    with v435_scale: wait for calendar night (21:00-03:59)
                   before the matrix; C-530's daytime run gave 8
                   activations of 200 because the real gate is an
                   active sleep intention.

   Remaining legs stay named, not claimed: collar remove, save/F5,
   malformed-3P negative, and the stock-A/A vs transient
   shared-classification shadow with separate netto (the fix-form
   question). Pet uri is NOT a carrier (G-556) and is not counted.
]]

local V435 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v435'))
local _installed = false

local _c = { activations = 0, deactivations = 0, rethinks = 0,
             wall_s = 0, ready_sets = 0, ready_clears = 0,
             timers_live = 0, err = 0 }

local _clock, _clock_name = nil, 'none'

local RABBIT_URI = 'stonehearth_ace:rabbit:pasture'
local RAIN = 'stonehearth:weather:rain'
local CHILLY = 'stonehearth_ace:weather:cloudy:chilly'

local function _us(s) return math.floor(s * 1000000 + 0.5) end

local function _row(tag, phase, animals)
   log:always('V435CENSUS %s phase=%s animals=%d activations=%d deactivations=%d rethinks=%d wall_us=%d ready_sets=%d ready_clears=%d timers_live=%d err=%d',
      tag, phase or 'none', animals or -1, _c.activations, _c.deactivations,
      _c.rethinks, _us(_c.wall_s), _c.ready_sets, _c.ready_clears,
      _c.timers_live, _c.err)
end

local function _install_census()
   local ok = pcall(function()
      local SP = require 'lib.sub_profiler'
      local now, name = SP.pick_clock()
      if now then _clock, _clock_name = now, name end
   end)
   if not ok then _clock, _clock_name = nil, 'none' end
   assert(_clock, 'no raw clock')

   local F = radiant.mods.require('stonehearth_ace.ai.actions.pasture_animal.pasture_animal_sleep_in_bed_in_bad_weather_action')
   assert(type(F) == 'table', 'compound factory saknas')
   local cls = rawget(F, '_base_action')
   assert(type(cls) == 'table', '_base_action saknas pa factoryn')
   assert(rawget(cls, '_sperf_v435c') == nil, 'already censused')
   for _, name in ipairs({ 'start_thinking', 'stop_thinking', '_rethink' }) do
      local fn = cls[name]
      assert(type(fn) == 'function', name .. ' saknas')
      local d = debug.getinfo(fn, 'S')
      assert(tostring(d.short_src):find('sleep_in_bed_in_bad_weather', 1, true),
         name .. ' foreign: ' .. tostring(d.short_src))
   end
   cls._sperf_v435c = true

   local old_start = cls.start_thinking
   cls.start_thinking = function(self, ...)
      _c.activations = _c.activations + 1
      return old_start(self, ...)
   end
   local old_stop = cls.stop_thinking
   cls.stop_thinking = function(self, ...)
      _c.deactivations = _c.deactivations + 1
      return old_stop(self, ...)
   end
   local old_rethink = cls._rethink
   cls._rethink = function(self, ...)
      _c.rethinks = _c.rethinks + 1
      local ready0 = self._ready == true
      local timer0 = self._recheck_timer ~= nil
      local t0 = _clock()
      local r = old_rethink(self, ...)
      _c.wall_s = _c.wall_s + (_clock() - t0)
      local ready1 = self._ready == true
      if ready1 and not ready0 then _c.ready_sets = _c.ready_sets + 1 end
      if ready0 and not ready1 then _c.ready_clears = _c.ready_clears + 1 end
      local timer1 = self._recheck_timer ~= nil
      if timer1 and not timer0 then _c.timers_live = _c.timers_live + 1 end
      if timer0 and not timer1 then _c.timers_live = _c.timers_live - 1 end
      return r
   end

   log:always('PATCH v435_census INSTALLED (pasture-vaderaction census; clock=%s)', _clock_name)
   _row('SUMMARY', 'install', 0)
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      _row('FINAL', 'complete', -1)
   end)
end

--------------------------------------------------------------------
-- Scaling fixture.
--------------------------------------------------------------------
local _animals = {}

local function _spawn(n, done)
   local BATCH = 20
   local function step()
      local ok, err = pcall(function()
         local made = 0
         while #_animals < n and made < BATCH do
            local i = #_animals
            local a = radiant.entities.create_entity(RABBIT_URI, { owner = 'player_1' })
            radiant.terrain.place_entity(a,
               _radiant.csg.Point3(30 + (i % 15) * 2, 1, 60 + math.floor(i / 15) * 2))
            _animals[#_animals + 1] = a
            made = made + 1
         end
      end)
      if not ok then
         _c.err = _c.err + 1
         log:always('V435SCALE spawnfel: %s', tostring(err))
         done()
         return
      end
      if #_animals < n then
         radiant.set_realtime_timer('v435 spawn', 400, step)
      else
         done()
      end
   end
   step()
end

local function _weather(uri)
   local ok, err = pcall(function()
      stonehearth.weather:set_weather_override(uri)
   end)
   if not ok then
      _c.err = _c.err + 1
      log:always('V435SCALE vaderfel(%s): %s', tostring(uri), tostring(err))
   end
end

local function _run_scale()
   -- phase sequence: spawn 1 -> rain -> spawn 50 -> spawn 200 ->
   -- hold rain long enough for >=5 real 10m rechecks -> chilly
   -- (negative) -> restore nil. Rows after every phase.
   _spawn(1, function()
      _row('SUMMARY', 'spawn1', #_animals)
      _weather(RAIN)
      radiant.set_realtime_timer('v435 p2', 8000, function()
         _row('SUMMARY', 'rain1', #_animals)
         _spawn(50, function()
            _row('SUMMARY', 'spawn50', #_animals)
            _spawn(200, function()
               _row('SUMMARY', 'spawn200', #_animals)
               -- Rain hold: ~150 s realtime covers >=5 in-game
               -- 10-minute rechecks at speed 2.
               radiant.set_realtime_timer('v435 hold', 150000, function()
                  _row('SUMMARY', 'rain_hold', #_animals)
                  _weather(CHILLY)
                  radiant.set_realtime_timer('v435 chilly', 15000, function()
                     _row('SUMMARY', 'chilly', #_animals)
                     _weather(nil)
                     radiant.set_realtime_timer('v435 restore', 5000, function()
                        _row('SUMMARY', 'restored', #_animals)
                        log:always('V435SCALE KLAR animals=%d', #_animals)
                     end)
                  end)
               end)
            end)
         end)
      end)
   end)
end

function V435.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v435_census', false) == true then
      local ok, err = pcall(_install_census)
      if not ok then
         log:always('PATCH v435_census SKIPPED err=' .. tostring(err))
         return
      end
      if radiant.util.get_config('v435_scale', false) == true then
         local function start()
            local ok2, err2 = pcall(_run_scale)
            if not ok2 then
               log:always('V435SCALE FAIL korfel=' .. tostring(err2))
            end
         end
         if radiant.util.get_config('v435_night', false) == true then
            -- Night cohort (C-530: the real gate is an active sleep intention), so
            -- the matrix starts only once the calendar reads 21:00-03:59.
            local poll
            poll = radiant.set_realtime_interval('v435 night wait', 5000, function()
               local h = -1
               pcall(function() h = stonehearth.calendar:get_time_and_date().hour end)
               if h >= 21 or (h >= 0 and h < 4) then
                  poll:destroy()
                  log:always('V435SCALE night start hour=%d', h)
                  start()
               end
            end)
         else
            radiant.set_realtime_timer('v435 scale start', 25000, start)
         end
      end
   end
end

return V435
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 71d7429b
