--[[
   V-445 weather-renderer midnight monotonizer (gate v445_fix,
   default OFF; G-589's narrow form, client only).

   All seven deadline-driven weather renderers discard the monotonic
   elapsed time and feed seconds-since-midnight into _update_time,
   storing _next_spawn_time = now + interval. A deadline created near
   midnight can exceed 86,400 while the next callback resets now to
   ~0, so the deadline becomes unreachable until the renderer is
   replaced (normal weather switches at 04:30; overrides keep the
   controller for days). Six renderers also stop their 200 ms
   failed-placement retry over the wrap; meteor keeps unreachable
   anchor expirations. SkyRenderer is the in-tree positive control:
   it adds a day on negative delta (sky_renderer_service.lua:295).

   Fix per the locked contract -- no activate-body clone, no clock/
   datastore change, RNG/placement/effect order untouched:
     1. after the stock initializer: local epoch fields nil/0;
     2. in the _update_time wrap, a midnight wrap is recognized ONLY
        when the previous raw value lies in the final hour and the
        new one in the first hour; then day_offset += seconds/day;
     3. the raw value is stored and the original body is delegated
        EXACTLY ONCE with now + day_offset;
     4. any other backward jump is a fresh local epoch (the last raw
        value resets, no day is ever invented) -- stock-equivalent
        fail-open;
     5. unknown body shape or missing calendar constants skip that
        renderer loudly; absent ACE classes are normal skips when
        ACE itself is absent.

   Existing live instances resolve methods on the class table, so
   the wrap also heals a renderer created before install; a live
   instance first seen mid-flight starts at offset 0 (fresh epoch).
]]

local V445 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v445'))
local _installed = false

local _c = { classes_wrapped = 0, skips = 0, updates = 0,
             midnight_wraps = 0, backward_jumps = 0, err = 0 }
V445.counters = _c

-- G-593 point 2: every target binds to its EXACT normalized source
-- suffix -- a generic '_renderer' match would accept a foreign
-- wrapper living in any renderer-named file.
local _TARGETS = {
   { path = 'stonehearth.data.weather.windy.windy_renderer', ace = false, name = 'windy',
     suffix = 'stonehearth/data/weather/windy/windy_renderer.lua' },
   { path = 'stonehearth_ace.data.weather.windy_chilly.windy_chilly_renderer', ace = true, name = 'windy_chilly',
     suffix = 'stonehearth_ace/data/weather/windy_chilly/windy_chilly_renderer.lua' },
   { path = 'stonehearth_ace.data.weather.windy_springtime.windy_springtime_renderer', ace = true, name = 'windy_springtime',
     suffix = 'stonehearth_ace/data/weather/windy_springtime/windy_springtime_renderer.lua' },
   { path = 'stonehearth_ace.data.weather.under_siege.under_siege_renderer', ace = true, name = 'under_siege',
     suffix = 'stonehearth_ace/data/weather/under_siege/under_siege_renderer.lua' },
   { path = 'stonehearth_ace.data.weather.sandy_drifts.sandy_drifts_renderer', ace = true, name = 'sandy_drifts',
     suffix = 'stonehearth_ace/data/weather/sandy_drifts/sandy_drifts_renderer.lua' },
   { path = 'stonehearth_ace.data.weather.snow.snow_drifts_renderer', ace = true, name = 'snow_drifts',
     suffix = 'stonehearth_ace/data/weather/snow/snow_drifts_renderer.lua' },
   { path = 'stonehearth_ace.data.weather.event_meteor_shower.event_meteor_shower_renderer', ace = true, name = 'meteor_shower',
     suffix = 'stonehearth_ace/data/weather/event_meteor_shower/event_meteor_shower_renderer.lua' },
}

local function _wrap_class(cls, name, suffix)
   assert(type(cls) == 'table', name .. ': klass saknas')
   assert(rawget(cls, '_sperf_v445') == nil, name .. ': already wrapped')
   local old_init = cls.initialize
   local old_update = cls._update_time
   assert(type(old_init) == 'function' and type(old_update) == 'function',
      name .. ': initialize/_update_time saknas')
   -- Shape guard: the deadline field must be owned by this exact
   -- body pair; a foreign body skips the class.
   -- G-602-class law (C-536-domen): short_src truncates and a tail
   -- heuristic is not an exact owner. d.source carries the FULL
   -- path; normalize and require the exact per-class suffix.
   local d = debug.getinfo(old_update, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#suffix) == suffix,
      name .. ': _update_time foreign: ' .. tostring(d.source))

   cls.initialize = function(self, ...)
      local r = old_init(self, ...)
      self._aoc_v445_last = nil
      self._aoc_v445_offset = 0
      return r
   end

   cls._update_time = function(self, now, ...)
      local monotonic = now
      local ok = pcall(function()
         _c.updates = _c.updates + 1
         if type(now) ~= 'number' then return end
         local tc = self._time_constants
         if type(tc) ~= 'table'
               or type(tc.seconds_per_minute) ~= 'number'
               or type(tc.minutes_per_hour) ~= 'number'
               or type(tc.hours_per_day) ~= 'number' then
            return   -- no constants: delegate raw, never invent time
         end
         local sph = tc.seconds_per_minute * tc.minutes_per_hour
         local spd = sph * tc.hours_per_day
         if self._aoc_v445_offset == nil then
            -- Live instance from before install: fresh local epoch.
            self._aoc_v445_offset = 0
            self._aoc_v445_last = nil
         end
         local prev = self._aoc_v445_last
         if prev ~= nil and now < prev then
            if prev >= spd - sph and now < sph then
               -- Final hour -> first hour: a real midnight wrap.
               self._aoc_v445_offset = self._aoc_v445_offset + spd
               _c.midnight_wraps = _c.midnight_wraps + 1
               log:always('V445 MIDNIGHT wrap #%d prev=%d now=%d offset=%d',
                  _c.midnight_wraps, prev, now, self._aoc_v445_offset)
            else
               -- Non-midnight backward jump: FRESH local epoch --
               -- G-593 point 1: the accumulated offset must reset,
               -- otherwise a jump after a real midnight keeps
               -- delegating the old monotone epoch instead of the
               -- contract's fail-open raw epoch. The next legitimate
               -- final-hour->first-hour wrap then counts correctly
               -- from zero again.
               self._aoc_v445_offset = 0
               _c.backward_jumps = _c.backward_jumps + 1
            end
         end
         self._aoc_v445_last = now
         monotonic = now + self._aoc_v445_offset
      end)
      if not ok then
         _c.err = _c.err + 1
         monotonic = now   -- fail open to raw stock value
      end
      return old_update(self, monotonic, ...)
   end

   cls._sperf_v445 = true
end

local function _install()
   local ace_present = rawget(_G, 'stonehearth_ace') ~= nil
   local wrapped, skipped = {}, {}
   for _, t in ipairs(_TARGETS) do
      if t.ace and not ace_present then
         -- Normal skip: ACE absent, its classes cannot exist.
         skipped[#skipped + 1] = t.name .. '(ace-absent)'
      else
         local ok, err = pcall(function()
            local cls = radiant.mods.require(t.path)
            _wrap_class(cls, t.name, t.suffix)
         end)
         if ok then
            _c.classes_wrapped = _c.classes_wrapped + 1
            wrapped[#wrapped + 1] = t.name
         else
            _c.skips = _c.skips + 1
            skipped[#skipped + 1] = t.name
            log:always('V445 SKIP class=%s err=%s', t.name, tostring(err))
         end
      end
   end
   log:always('PATCH v445_fix INSTALLED (midnattsmonotonisering; wrapped=%d [%s] skipped=[%s])',
      _c.classes_wrapped, table.concat(wrapped, ','), table.concat(skipped, ','))
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      log:always('V445FIX FINAL classes=%d skips=%d updates=%d midnight_wraps=%d backward_jumps=%d err=%d',
         _c.classes_wrapped, _c.skips, _c.updates,
         _c.midnight_wraps, _c.backward_jumps, _c.err)
   end)
end

function V445.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   -- Default ON since R-445/FIX (G-742): seven exact-body cells plus the real
   -- midnight carrier in the player lane (`V445 MIDNIGHT wrap #1 prev=86394
   -- now=0 offset=86400`, session 4, 0 error blocks). Explicit false = kill switch.
   if radiant.util.get_config('v445_fix', true) ~= true then
      log:always('PATCH v445_fix SKIPPED (gate off)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v445_fix SKIPPED err=' .. tostring(err))
   end
end

return V445
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 631ae290
