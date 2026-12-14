--[[
   Host seconds since the last game loop without a clock read every server step (final-review lead L7, 2026-12-10;
   used by V-1221 and V-1362, each under its own switch).

   radiant.get_realtime() is the realtime tracker's now: radiant.tick_realtime adds the host's elapsed
   _host:get_realtime() once per game loop (radiant/modules/timer.lua:5-25) and nothing moves it between loops, so it is
   the time of the last loop on the tracker's own scale. The first CALIB_LOOPS calls of on_loop in this VM read both
   clocks and keep the smallest difference as the offset between the scales: exact when the tracker ticked before the
   caller's loop listener, at most one loop interval late when it ticks after. idle_s() then reads the host clock once.
   A host clock that steps back (timeGetTime wraps after 49.7 days of uptime; V-995 keeps the tracker going) gives a
   negative idle: the caller treats it as unknown and the offset is calibrated again on the next loops.
]]

local LC = {}

LC.CALIB_LOOPS = 8
LC._deps = {
   host_rt = function() return _host:get_realtime() end,
   rt = function() return radiant.get_realtime() end,
}
LC.counters = { calib_reads = 0, recalibrations = 0 }

local _offset, _calib = nil, 0

local function _num(f)
   local ok, v = pcall(f)
   if ok and type(v) == 'number' then return v end
   return nil
end

-- every game loop: reads the two clocks only on the first CALIB_LOOPS loops after a (re)calibration
function LC.on_loop()
   if _calib >= LC.CALIB_LOOPS then return end
   _calib = _calib + 1
   local h, r = _num(LC._deps.host_rt), _num(LC._deps.rt)
   LC.counters.calib_reads = LC.counters.calib_reads + 1
   if h and r and (_offset == nil or h - r < _offset) then _offset = h - r end
end

-- host seconds since the last game loop; nil before the first loop of this VM, without a clock, or after the host
-- clock stepped back (which starts a new calibration)
function LC.idle_s()
   if _offset == nil then return nil end
   local h, r = _num(LC._deps.host_rt), _num(LC._deps.rt)
   if not (h and r) then return nil end
   local idle = h - (_offset + r)
   if idle < -1 then
      _offset, _calib = nil, 0
      LC.counters.recalibrations = LC.counters.recalibrations + 1
      return nil
   end
   return idle
end

-- tests only
function LC._reset()
   _offset, _calib = nil, 0
   LC.counters.calib_reads, LC.counters.recalibrations = 0, 0
end

return LC
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 293a7345
