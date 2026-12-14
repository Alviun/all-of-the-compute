--[[
   Microsecond wall clock for read-only censuses (V-701).

   radiant.get_realtime() is TimeTracker:get_now() (radiant timer.lua:22-25), advanced only by the game-loop callback
   (tick_realtime :5-17): two reads around synchronous work return the same tick and time it as 0. This uses the
   host's _host:get_realtime_us() instead and certifies once, with a bounded spin, that it advances; the smallest step
   seen there is reported as the observed resolution (a census reports it beside its walls; it is not a calibration).

   Fault contract (G-1035): every read is protected. A read that throws, returns a non-number or goes backwards makes
   timing unavailable for the rest of the session (available() false, reason() names it); now_us() and elapsed_us()
   then return nil and never throw, so a caller keeps its original call, returns and errors and reports -1 walls.
   No frame-clock or os.clock fallback is used as a wall.
]]

local M = {}

local SPIN_LIMIT = 200000
local RES_STEPS = 5     -- observed steps used for the resolution estimate
local _state = nil      -- nil until certify(); then 'ok' or a reason string
local _res = nil        -- smallest observed step in microseconds

local function _host()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then return h end
   return nil
end

-- One protected read: a number, or nil.
local function _read(h)
   local ok, v = pcall(h.get_realtime_us, h)
   if ok and type(v) == 'number' and v == v then return v end
   return nil
end

-- Certifies the host clock (once per VM); returns true when it advanced within the spin bound.
function M.certify()
   if _state ~= nil then return _state == 'ok' end
   local h = _host()
   if not h then _state = 'no host clock' return false end
   local a = _read(h)
   if a == nil then _state = 'host clock unreadable' return false end
   local prev, steps, res = a, 0, nil
   for _ = 1, SPIN_LIMIT do
      local b = _read(h)
      if b == nil then _state = 'host clock unreadable' return false end
      if b < prev then _state = 'host clock went backwards' return false end
      if b > prev then
         local d = b - prev
         if res == nil or d < res then res = d end
         steps = steps + 1
         prev = b
         if steps >= RES_STEPS then break end
      end
   end
   if steps == 0 then _state = 'host clock did not advance' return false end
   _res = res
   _state = 'ok'
   return true
end

function M.available()
   return _state == 'ok'
end

function M.reason()
   return _state or 'not certified'
end

-- Smallest observed step in microseconds, or -1 while unavailable.
function M.resolution_us()
   if _state ~= 'ok' or _res == nil then return -1 end
   return _res
end

-- Current host time in microseconds, or nil while unavailable; a failed read makes timing unavailable.
function M.now_us()
   if _state ~= 'ok' then return nil end
   local h = _host()
   if not h then _state = 'host clock vanished' return nil end
   local v = _read(h)
   if v == nil then _state = 'host clock failed' return nil end
   return v
end

-- Microseconds since t0 (rounded, never negative), or nil when t0 is nil or the clock failed or went backwards.
function M.elapsed_us(t0)
   if t0 == nil then return nil end
   local t1 = M.now_us()
   if t1 == nil then return nil end
   if t1 < t0 then _state = 'host clock went backwards' return nil end
   return math.floor(t1 - t0 + 0.5)
end

-- For tests: forget the certification.
function M._reset()
   _state = nil
   _res = nil
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1d8f3810
