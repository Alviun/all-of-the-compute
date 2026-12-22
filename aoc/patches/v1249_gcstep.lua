--[[
   V-1249 (gate v1249_fix, default on in the 64-bit game; kill switch mods.aoc.v1249_fix=false; server). The engine
   runs the Lua collector from the leftover time of every loop (FUN_180c74010: lua_gc(L, LUA_GCSTEP, 5) until the
   deadline) and starts the next cycle as soon as one ends, so a cycle is always in progress. Inside a cycle every
   kilobyte the scripts allocate runs one collector step in the middle of the work, sized by the step multiplier (the
   engine sets 400): 21.4 % of the server thread's work on the 105-citizen town was such steps, three quarters of
   them the sweep (2026-11-20), while the leftover time already did four fifths of all collection.

   With the module on, the step multiplier is STEPMUL (100) instead while the heap is steady: a step in the middle of
   the work does a quarter as much, and the collection moves to the leftover time. Measured on that town in five
   windows of four minutes (2026-11-20): the steps inside the work were 14.6, 14.4 and 17.0 % of the work with the
   engine's 400 and 5.5 and 5.9 % with 100; in the calm windows the heap was the same (669-722 MB against 664-731).
   In the first minutes after the load the thread was 95 % busy with almost no leftover time, the heap swung 40 %
   with the engine's own step, and with the small step it peaked higher (1 087 MB against 861).

   Since 1.1.0 the small step is 70 (Alviun 2026-12-16, chosen with Codex from a search over 40..100 on two towns at
   speed 1 and 3, G-1501..G-1513): with little leftover time 59 and below let the heap climb to a trip and paid it back
   in loops of 100 ms and more, 60..70 held; 70 keeps a margin over that limit for slower PCs and gave nearly all of the
   gain (in-work collection 8.3 % of the work at 100, 6.4 % at 70, Rhekholm at speed 3; 6.5 % -> 3.1 % at 40, speed 1).

   So the small step is only used while the heap is steady. A watch reads the heap every POLL_MS and keeps the last
   RING readings (a minute). The small step is set when the highest of them is within STABLE_PCT of the lowest; it
   is put back when a reading stands TRIP_PCT above the lowest, and then the engine's value stays for a hold that
   doubles with every trip in a row (HOLD_S up to HOLD_MAX_S) before steadiness is asked for again. Each poll also
   checks that the multiplier is still the one set here: something else setting it is respected and the module
   stands down for the session. MP runs the engine's value. The 32-bit game, where the Lua heap has little
   headroom, keeps the engine's value unless mods.aoc.v1249_32bit=true.

   set_mode('small' | 'stock' | 'auto') switches at run time whatever the gate says (the A/B windows force a mode),
   and window() gives the heap readings since the last window_reset(). One bounded `V1249 DELIVERED #1` outside a
   cell.

   V-1293 (gate v1249_moving, default off; mods.aoc.v1249_moving=true turns it on; needs v1249_fix). The watch
   above keeps the game's step for the whole time the heap moves, and that is the minutes after a load and every
   busy stretch: on the 105-citizen town the steps inside the work were 13.7 % of the work in the first two minutes
   after the load, and 30 % of the work in the loops that were late on their own (2026-11-23). With the switch on
   the small step is set as soon as MIN_POLLS readings exist, steady or not, and stays until a reading stands
   MOVING_TRIP_PCT over the LOWEST reading since it was set (the last minute's low would follow a slow rise and
   never trip); then the game's step is back for the same hold as before. Forced in the first minutes after a load
   the small step let the heap peak at 1 087 MB against 861 MB (2026-11-20): the trip bounds that.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1249'))
local _installed = false
local _c = { applied = 0, restored = 0, polls = 0, trips = 0, overridden = 0, off = 0, delivered = 0, moving_applied = 0 }
V.counters = _c
V._cell_active = false

V.STEPMUL = 70
-- the multiplier the engine sets; a step below 100 is only taken over from this value (G-1501:
-- never lower a multiplier another mod or a player set)
V.ENGINE_STEPMUL = 400
V.POLL_MS = 2000
V.RING = 30
V.STABLE_PCT = 12
V.TRIP_PCT = 20
V.HOLD_S = 120
V.HOLD_MAX_S = 960
V.CALM_S = 600      -- a small-step stretch this long without a trip ends the row of trips
V.MIN_POLLS = 5
V.moving = false            -- V-1293: the small step also while the heap moves
-- what a trip compares with (Alviun 2026-12-02, "vi byter till cpu sidan"): 'top' = the top of the steady band the small
-- step was set in; 'low' = the last minute's lowest reading (the form until 0.99.0; control bit v1249_trip_ref=low)
V.trip_ref = 'top'
V.MOVING_TRIP_PCT = 50

V._deps = {
   gc = function(what, arg) return collectgarbage(what, arg) end,
   interval = function(reason, ms, fn) return radiant.set_realtime_interval(reason, ms, fn) end,
   now = function() return radiant.get_realtime() end,
   -- sizeof(size_t) of the running game, from the header of a function dump: 4 in the 32-bit build
   size_t = function() return string.dump(function() end):byte(9) end,
}

local _mode = 'stock'       -- 'stock', 'small' (forced) or 'auto' (the watch decides)
local _stock = nil          -- the multiplier found when the small one was first set
local _small_set = false    -- the small multiplier is in effect
local _hold_until = nil     -- after a trip: the time before which the engine's value stays
local _row = 0              -- trips in a row
local _small_since = nil
local _latched_off = false
local _timer = nil
local _anchor = nil         -- V-1293: the lowest reading since the small step was set
local _band_top = nil       -- the highest reading of the steady minute the small step was set in (the trip's reference)
local _ring, _ring_n, _ring_i = {}, 0, 0
local _win = { polls = 0 }

local function _heap_mb()
   return V._deps.gc('count') / 1024
end

local function _ring_clear()
   _ring, _ring_n, _ring_i = {}, 0, 0
end

local function _ring_push(v)
   _ring_i = _ring_i % V.RING + 1
   _ring[_ring_i] = v
   if _ring_n < V.RING then _ring_n = _ring_n + 1 end
end

local function _ring_range()
   local lo, hi = nil, nil
   for i = 1, _ring_n do
      local v = _ring[i]
      if lo == nil or v < lo then lo = v end
      if hi == nil or v > hi then hi = v end
   end
   return lo, hi
end

local function _put_back()
   _anchor = nil
   if not _small_set then return end
   _small_set = false
   _small_since = nil
   local prev = V._deps.gc('setstepmul', _stock)
   -- owner-exact: a multiplier someone else set meanwhile is theirs
   if prev ~= V.STEPMUL then
      V._deps.gc('setstepmul', prev)
      _c.overridden = _c.overridden + 1
   end
   _c.restored = _c.restored + 1
end

local function _set_small(heap)
   if _small_set then return true end
   local prev = V._deps.gc('setstepmul', V.STEPMUL)
   if type(prev) ~= 'number' or prev <= V.STEPMUL or (V.STEPMUL < 100 and prev ~= V.ENGINE_STEPMUL) then
      -- nothing to gain, not readable, or (below 100) not the engine's own value: leave what was there and stand down
      if type(prev) == 'number' then V._deps.gc('setstepmul', prev) end
      _latched_off = true
      _c.off = _c.off + 1
      log:always('V1249 OFF for this session: the step multiplier found is %s, not %s %d', tostring(prev),
         V.STEPMUL < 100 and 'the game\'s own, needed below' or 'above', V.STEPMUL)
      return false
   end
   _stock = prev
   _small_set = true
   _small_since = V._deps.now()
   _c.applied = _c.applied + 1
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1249 DELIVERED #1 the collector\'s step inside the work is %d instead of the game\'s %d; the Lua heap is %.0f MB', V.STEPMUL, prev, heap or _heap_mb())
   end
   return true
end

-- one reading of the heap: the window's numbers, and the watch
function V.poll()
   local okh, heap = pcall(_heap_mb)
   if not okh or type(heap) ~= 'number' then return end
   _c.polls = _c.polls + 1
   local w = _win
   w.polls = w.polls + 1
   if _small_set then
      _c.polls_small = (_c.polls_small or 0) + 1
      w.small = (w.small or 0) + 1
   end
   w.first = w.first or heap
   w.last = heap
   w.sum = (w.sum or 0) + heap
   if w.min == nil or heap < w.min then w.min = heap end
   if w.max == nil or heap > w.max then w.max = heap end

   if _mode == 'stock' or _latched_off then return end
   if MPGate.latched() then
      _put_back()
      return
   end
   _ring_push(heap)
   local lo, hi = _ring_range()
   if _small_set then
      -- still the multiplier set here?
      local cur = V._deps.gc('setstepmul', V.STEPMUL)
      if cur ~= V.STEPMUL then
         V._deps.gc('setstepmul', cur)
         _small_set = false
         _latched_off = true
         _c.overridden = _c.overridden + 1
         _c.off = _c.off + 1
         log:always('V1249 OFF for this session: the step multiplier was set to %s by something else', tostring(cur))
         return
      end
      if _mode ~= 'auto' then return end      -- a forced mode never trips
      local now = V._deps.now()
      if _row > 0 and _small_since and now - _small_since >= V.CALM_S then _row = 0 end
      local trip, low
      if V.moving then
         -- V-1293: against the lowest reading since the small step was set
         if _anchor == nil or heap < _anchor then _anchor = heap end
         low = _anchor
         trip = heap > low * (1 + V.MOVING_TRIP_PCT / 100)
      elseif V.trip_ref == 'low' then
         low = lo
         trip = _ring_n >= V.MIN_POLLS and heap > lo * (1 + V.TRIP_PCT / 100)
      else
         -- against the top of the steady band the small step was set in, not the minute's low: the small step makes each
         -- collector cycle longer, so the heap's peaks rise over the trough by more than TRIP_PCT without the heap
         -- growing (2026-12-02: trips 12 s after the set at 645 MB over a low of 526); the bound stays TRIP_PCT
         low = _band_top or lo
         trip = _ring_n >= V.MIN_POLLS and heap > low * (1 + V.TRIP_PCT / 100)
      end
      if trip then
         _c.trips = _c.trips + 1
         _win.trips = (_win.trips or 0) + 1
         _row = _row + 1
         local hold = math.min(V.HOLD_S * 2 ^ (_row - 1), V.HOLD_MAX_S)
         _put_back()
         _ring_clear()
         _hold_until = now + hold
         log:always('V1249 the Lua heap is %.0f MB over a low of %.0f MB: the game\'s step is back for %d s (trip %d)', heap, low, hold, _c.trips)
      end
      return
   end
   if _mode == 'small' then
      _set_small(heap)
      return
   end
   -- auto, the engine's value in effect: the small step when the heap has been steady for a full ring
   if _hold_until ~= nil then
      if V._deps.now() < _hold_until then return end
      _hold_until = nil
      _ring_clear()
      _ring_push(heap)
      return
   end
   if V.moving then
      -- V-1293: steady or not, once a few readings exist; the trip above watches the heap from here
      if _ring_n >= V.MIN_POLLS and _set_small(heap) then
         _anchor = math.min(lo, heap)
         _c.moving_applied = _c.moving_applied + 1
      end
      return
   end
   if _ring_n >= V.RING and hi <= lo * (1 + V.STABLE_PCT / 100) then
      if _set_small(heap) then _band_top = hi end
   end
end

local function _start_timer()
   if _timer then return end
   _timer = V._deps.interval('aoc v1249 gc step', V.POLL_MS, function() pcall(V.poll) end)
end

-- the heap readings without touching the multiplier (the A/B's windows of the game's own value)
function V.start_watch()
   _start_timer()
end

-- 'small' and 'stock' force a mode (no trips); 'auto' lets the watch decide
function V.set_mode(mode)
   assert(mode == 'small' or mode == 'stock' or mode == 'auto', 'mode is small, stock or auto')
   _mode = mode
   _hold_until = nil
   if mode == 'stock' then
      _put_back()
      return true
   end
   _start_timer()
   if _latched_off or MPGate.latched() then return false end
   if mode == 'auto' then
      _put_back()
      _ring_clear()
      _row = 0
      return true
   end
   return _set_small()
end

function V.mode() return _mode end

-- the small multiplier at run time, 40..399 (G-1501's windows of 100 against 40 in one session): while the small step
-- is in effect and still the one set here it is changed in place (the band top, trips, holds and the MP latch stay);
-- otherwise the next set uses it. Below 100 only when the value found at the set was the engine's own.
function V.set_stepmul(n)
   n = math.floor(tonumber(n) or 0)
   if n < 40 or n > 399 then return false end
   if _small_set then
      if n < 100 and _stock ~= V.ENGINE_STEPMUL then return false end
      local prev = V._deps.gc('setstepmul', n)
      if prev ~= V.STEPMUL then
         -- not ours any more: leave it (the next poll stands down)
         V._deps.gc('setstepmul', prev)
         return false
      end
   end
   V.STEPMUL = n
   return true
end

-- the trip's reference at run time ('top' or 'low'): the A/B windows of the two rules in one session
function V.set_trip_ref(ref)
   assert(ref == 'top' or ref == 'low', 'trip reference is top or low')
   V.trip_ref = ref
   return true
end

function V.window_reset()
   _win = { polls = 0 }
end

function V.window()
   local w = _win
   return { mode = _mode, small = _small_set and 1 or 0, polls = w.polls, heap_first = w.first or 0, heap_last = w.last or 0,
            heap_min = w.min or 0, heap_max = w.max or 0, heap_mean = w.polls > 0 and (w.sum / w.polls) or 0,
            polls_small = w.small or 0, trips = w.trips or 0, trip_ref = V.trip_ref }
end

function V.state()
   return { mode = _mode, small = _small_set and 1 or 0, stock = _stock or 0, stepmul = V.STEPMUL, applied = _c.applied,
            restored = _c.restored, polls = _c.polls, trips = _c.trips, overridden = _c.overridden, off = _c.off,
            latched_off = _latched_off and 1 or 0, delivered = _c.delivered, row = _row, holding = _hold_until and 1 or 0,
            moving = V.moving and 1 or 0, moving_applied = _c.moving_applied, anchor = _anchor or 0,
            trip_ref = V.trip_ref, band_top = _band_top or 0, polls_small = _c.polls_small or 0 }
end

function V._reset()
   _installed = false
   _mode, _stock, _small_set, _hold_until, _latched_off, _timer = 'stock', nil, false, nil, false, nil
   _row, _small_since = 0, nil
   _ring_clear()
   _win = { polls = 0 }
   for k in pairs(_c) do _c[k] = 0 end
   V.STEPMUL, V.TRIP_PCT, V.STABLE_PCT = 70, 20, 12
   V.moving, V.MOVING_TRIP_PCT, _anchor = false, 50, nil
   V.trip_ref, _band_top = 'top', nil
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1249_fix SKIPPED (patches disabled -- baseline mode)')
      log:always('PATCH v1249_moving SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1249_fix', true) == false then
      log:always('PATCH v1249_fix SKIPPED (kill switch mods.aoc.v1249_fix=false)')
      log:always('PATCH v1249_moving SKIPPED (the small collector step is off; that row names why)')
      return
   end
   local oks, sizet = pcall(V._deps.size_t)
   if not (oks and sizet == 8) and radiant.util.get_config('v1249_32bit', false) ~= true then
      log:always('PATCH v1249_fix SKIPPED (32-bit game: the Lua heap has little headroom; mods.aoc.v1249_32bit=true turns it on)')
      log:always('PATCH v1249_moving SKIPPED (the small collector step is off; that row names why)')
      return
   end
   local ok, err = pcall(function()
      local m = math.floor(tonumber(radiant.util.get_config('v1249_stepmul', V.STEPMUL)) or V.STEPMUL)
      assert(m >= 40 and m <= 399, 'step multiplier ' .. tostring(m) .. ' is outside 40..399')
      local t = tonumber(radiant.util.get_config('v1249_trip_pct', V.TRIP_PCT)) or V.TRIP_PCT
      assert(t >= 5 and t <= 100, 'trip percentage ' .. tostring(t) .. ' is outside 5..100')
      V.STEPMUL, V.TRIP_PCT = m, t
      V.STABLE_PCT = math.min(V.STABLE_PCT, t * 0.6)
      local ref = radiant.util.get_config('v1249_trip_ref', V.trip_ref)
      assert(ref == 'top' or ref == 'low', 'trip reference ' .. tostring(ref) .. ' is not top or low')
      V.trip_ref = ref
      assert(type(V._deps.gc('count')) == 'number', 'the heap size is not readable')
   end)
   if not ok then
      log:always('PATCH v1249_fix SKIPPED err=%s', tostring(err))
      log:always('PATCH v1249_moving SKIPPED (the small collector step is off; that row names why)')
      return
   end
   if radiant.util.get_config('v1249_moving', false) == true then
      local mt = tonumber(radiant.util.get_config('v1249_moving_trip_pct', V.MOVING_TRIP_PCT)) or V.MOVING_TRIP_PCT
      if mt >= 10 and mt <= 100 then
         V.moving, V.MOVING_TRIP_PCT = true, mt
         log:always('PATCH v1249_moving INSTALLED (the small collector step is also used while the Lua heap moves; the game\'s is back when the heap stands %d %% over its lowest reading since)', mt)
      else
         log:always('PATCH v1249_moving SKIPPED (trip percentage %s is outside 10..100)', tostring(mt))
      end
   else
      log:always('PATCH v1249_moving SKIPPED (default off; mods.aoc.v1249_moving=true turns it on)')
   end
   pcall(function() MPGate.subscribe('v1249', function() pcall(_put_back) end) end)
   pcall(function() require('lib.perf_counters').register('v1249', _c) end)
   V.set_mode('auto')
   log:always('PATCH v1249_fix INSTALLED (the collector\'s step inside the work is %d instead of the game\'s while the Lua heap is steady; the game\'s is back when the heap stands %d %% over %s; MP runs the game\'s)',
      V.STEPMUL, V.TRIP_PCT, V.trip_ref == 'low' and 'the last minute\'s low' or 'the top of the steady band')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5d21ff86
