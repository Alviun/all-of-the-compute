
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v183cell'))

local V183Cell = {}

local _installed = false
local _pulse = nil

function V183Cell.pulse()
   local p = _pulse
   if not p then return end
   p.count = p.count + 1
   if p.count >= p.at then
      _pulse = nil
      local cont = p.cont
      local ok, err = pcall(cont)
      if not ok then
         require('lib.quiet_log').wrap(radiant.log.create_logger('v183cell')):always('V183CELL pulskontfel: %s', tostring(err))
      end
   end
end

local function _run(nonce)
   local Monitor = radiant.mods.require('stonehearth.components.building2.building_monitor')
   assert(rawget(Monitor, '_sperf_old__sleep_connected_monitor') ~= nil,
      'x2-patchen ej installerad')
   local SCM = Monitor._sleep_connected_monitor
   local V170 = require 'patches.v170_wins'
   local gs = stonehearth.game_speed
   assert(gs and type(gs.set_game_speed) == 'function', 'game_speed saknas')

   local k = { fire_1x = -1, fire_2x = -1, fire_4x = -1,
               pause_hold = -1, resume_zero = -1, pause_fire = -1,
               rearm_hold = -1, rearm_fire = -1, cancel = -1,
               teardown = -1, err = 0 }
   local function mk()
      return { fired = 0, _on_building_progress_slow = function(self)
            self.fired = self.fired + 1
         end }
   end

   local emitted = false
   local function emit()
      if emitted then return end
      emitted = true
      pcall(function() gs:set_game_speed(2, true) end)
      log:always('V183CELL RESULT nonce=%s schema=1 fire_1x=%d fire_2x=%d fire_4x=%d pause_hold=%d resume_zero=%d pause_fire=%d rearm_hold=%d rearm_fire=%d cancel=%d teardown=%d err=%d',
         nonce, k.fire_1x, k.fire_2x, k.fire_4x, k.pause_hold, k.resume_zero,
         k.pause_fire, k.rearm_hold, k.rearm_fire, k.cancel, k.teardown, k.err)
   end
   radiant.set_realtime_timer('v183 cell watchdog', 120000, emit)

   -- Linear state machine driven by real time.
   local steps = {}
   local si = 0
   local function next_step(delay_ms)
      si = si + 1
      local fn = steps[si]
      if not fn then
         return emit()
      end
      local step_i = si
      radiant.set_realtime_timer('v183 step ' .. si, delay_ms, function()
         log:always('V183CELL steg %d kor', step_i)
         local ok, err = pcall(fn)
         if not ok then
            k.err = k.err + 1
            log:always('V183CELL stegfel %d: %s', step_i, tostring(err))
            emit()
         end
      end)
   end

   local m1, m2, m4, mp, mr, mc, mt

   steps[1] = function()
      gs:set_game_speed(1, true)
      m1 = mk(); SCM(m1, 500)
      next_step(3000)
   end
   steps[2] = function()
      k.fire_1x = (m1.fired == 1 and m1._connection_timer == nil) and 1 or 0
      gs:set_game_speed(2, true)
      m2 = mk(); SCM(m2, 500)
      next_step(2500)
   end
   steps[3] = function()
      k.fire_2x = (m2.fired == 1) and 1 or 0
      gs:set_game_speed(4, true)
      m4 = mk(); SCM(m4, 500)
      next_step(2500)
   end
   steps[4] = function()
      k.fire_4x = (m4.fired == 1) and 1 or 0
      -- Pause leg: arm 500 simulation milliseconds, then pause immediately.
      -- Radiant timers stop at speed 0; the client pulse drives resume.
      -- Resume is driven by the client's RPC pulse during the diagnostic boot.
      gs:set_game_speed(2, true)
      mp = mk(); SCM(mp, 500)
      gs:set_game_speed(0, true)
      _pulse = { count = 0, at = 6, cont = function()
         k.pause_hold = (mp.fired == 0) and 1 or 0
         gs:set_game_speed(2, true)
         radiant.on_game_loop_once('v183 resume check', function()
            k.resume_zero = (mp.fired == 0) and 1 or 0
         end)
         -- pause_fire: 500 simulation milliseconds completes within about one second at 2x.
         _pulse = { count = 0, at = 3, cont = function()
            k.pause_fire = (mp.fired == 1) and 1 or 0
            mr = mk(); SCM(mr, 4000)
            _pulse = { count = 0, at = 1, cont = function()
               SCM(mr, 8000)
               _pulse = { count = 0, at = 2, cont = function()
                  k.rearm_hold = (mr.fired == 0) and 1 or 0
                  _pulse = { count = 0, at = 5, cont = function()
                     k.rearm_fire = (mr.fired == 1) and 1 or 0
                     mc = mk(); SCM(mc, 400)
                     if mc._connection_timer then
                        mc._connection_timer:destroy()
                        mc._connection_timer = nil
                     end
                     _pulse = { count = 0, at = 2, cont = function()
                        k.cancel = (mc.fired == 0) and 1 or 0
                        mt = mk(); SCM(mt, 300)
                        if mt._connection_timer then
                           mt._connection_timer:destroy()
                           mt._connection_timer = nil
                        end
                        _pulse = { count = 0, at = 2, cont = function()
                           k.teardown = (mt.fired == 0) and 1 or 0
                           emit()
                        end }
                     end }
                  end }
               end }
            end }
         end }
      end }
   end

   next_step(100)
end

function V183Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v183_cell', false) ~= true then
      log:always('PATCH v183_cell SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v183_nonce', 'none'))
   log:always('PATCH v183_cell ARMED nonce=%s', nonce)
   radiant.set_realtime_timer('v183 cell start', 30000, function()
      log:always('V183CELL starttimer FYRAD')
      local ok, err = pcall(_run, nonce)
      if not ok then
         log:always('V183CELL korfel: %s', tostring(err))
         log:always('V183CELL RESULT nonce=%s schema=1 fire_1x=-1 fire_2x=-1 fire_4x=-1 pause_hold=-1 resume_zero=-1 pause_fire=-1 rearm_hold=-1 rearm_fire=-1 cancel=-1 teardown=-1 err=1', nonce)
      end
   end)
end

return V183Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6a8c5193
