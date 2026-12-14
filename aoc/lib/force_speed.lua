-- Harness support for holding a loaded save at a requested game speed.
-- The interval is required because ACE applies its load-paused state after
-- services initialize. The benchmark world controls its own speed instead.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('forcespeed'))

local ForceSpeed = {}

local _started = false
local _interval = nil
local _applied = 0
-- A harness cell holds another speed for a while inside one boot (aoc:drive_v1960 hold_speed: a frame-time ladder's
-- paused and fast sides); nil = the configured speed.
local _override = nil

function ForceSpeed.start()
   if _started then
      return
   end

   -- Keep this frame: get_config derives the caller module from the stack.
   local speed = radiant.util.get_config('force_speed', 0)
   if type(speed) ~= 'number' or speed <= 0 then
      return
   end
   _started = true

   log:always('FORCESPEED armed target=%s (save pair; benchmark worlds use benchmark_speed)', tostring(speed))

   local ticks = 0
   _interval = radiant.set_realtime_interval('sperf force_speed', 3000, function()
      ticks = ticks + 1
      -- Log early failures so an armed-but-inactive run cannot look healthy.
      if ticks <= 5 then
         local gs_t, cur_t = 'nil', 'nil'
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         pcall(function()
            local gs = stonehearth.game_speed
            gs_t = type(gs)
            if gs and gs._sv then cur_t = tostring(gs._sv.curr_speed) end
         end)
         log:always('FORCESPEED tick=%d game_speed=%s curr_speed=%s target=%s',
            ticks, gs_t, cur_t, tostring(speed))
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, err = pcall(function()
         -- Services are proxy fields; rawget(stonehearth, 'game_speed') is nil.
         local gs = stonehearth.game_speed
         local cur = gs and gs._sv and gs._sv.curr_speed
         local want = _override or speed
         if cur == want then
            return   -- The target speed is already active.
         end

         -- Prefer the public service path.
         if gs ~= nil and type(gs.set_game_speed) == 'function' then
            gs:set_game_speed(want, true)
            _applied = _applied + 1
            log:always('FORCESPEED set %s -> %s via service (attempt %d)', tostring(cur), tostring(want), _applied)
            return
         end

         -- Fall back to the engine route used by both service implementations.
         _radiant.call('radiant:game:set_game_speed', want)
         _applied = _applied + 1
         log:always('FORCESPEED set -> %s via radiant:game:set_game_speed (attempt %d)', tostring(want), _applied)
      end)
      if not ok then
         log:always('FORCESPEED error: %s', tostring(err))
      end
   end)
end

-- The live probe calls this after save load; it is idempotent.
local _target = nil
local _checked_config = false
local _ready_logged = false

function ForceSpeed.enforce()
   if not _checked_config then
      _checked_config = true
      -- Keep the caller frame for config namespace resolution.
      local v = radiant.util.get_config('force_speed', 0)
      if type(v) == 'number' and v > 0 then
         _target = v
         log:always('FORCESPEED enforcement active, target=%s (started by probe RPC)', tostring(v))
      end
   end
   if _target == nil then
      return
   end

   local gs = stonehearth.game_speed
   local cur = gs and gs._sv and gs._sv.curr_speed
   local want = _override or _target
   if cur == want then
      -- Emit readiness once even when the save already runs at the target speed.
      if not _ready_logged then
         _ready_logged = true
         log:always('FORCESPEED ready current=%s target=%s', tostring(cur), tostring(want))
      end
      return
   end

   if gs ~= nil and type(gs.set_game_speed) == 'function' then
      gs:set_game_speed(want, true)
      _applied = _applied + 1
      log:always('FORCESPEED set %s -> %s via service (attempt %d)', tostring(cur), tostring(want), _applied)
      return
   end

   -- Same engine route used by vanilla and ACE.
   _radiant.call('radiant:game:set_game_speed', want)
   _applied = _applied + 1
   log:always('FORCESPEED set -> %s via radiant:game:set_game_speed (attempt %d)', tostring(want), _applied)
end

-- Holds speed v (0 = paused) instead of the configured one until called with nil, and applies it at once; returns the
-- speed the service then reports. Only while a speed is being forced at all (a harness boot).
function ForceSpeed.hold(v)
   if not _started and _target == nil then
      return nil
   end
   _override = v
   local gs = stonehearth.game_speed
   local want = _override
   if want == nil then
      want = _target
      if want == nil then
         -- Keep this frame: get_config derives the caller module from the stack.
         local cfg = radiant.util.get_config('force_speed', 0)
         want = cfg
      end
   end
   if gs ~= nil and type(gs.set_game_speed) == 'function' and gs._sv and gs._sv.curr_speed ~= want then
      gs:set_game_speed(want, true)
      _applied = _applied + 1
   end
   return gs and gs._sv and gs._sv.curr_speed
end

function ForceSpeed.stats()
   return { applied = _applied }
end

return ForceSpeed
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8c616bb8
