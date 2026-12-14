--[[
   V-995 "Dinolover's time travel phenomenon" (named after the player whose town found it): realtime timers stop for good
   once the engine's realtime clock steps back (gate v995_fix, default on since its fix/control cells c177b/c177 and
   default boot c178; kill switch mods.aoc.v995_fix=false; server, MPGate first; stock radiant, ACE not required).

   radiant.tick_realtime (radiant/modules/timer.lua:5-17) adds the difference of two _host:get_realtime() reads to the
   saved realtime TimeTracker (radiant/server.lua:79, bucket 0.05 s). When the engine's core.timer finds QPC unreliable
   it falls back to timeGetTime(), a 32-bit millisecond counter that wraps every 2^32 ms (49.7 days of uptime); the
   delta is then about -4,294,967 s. _now ends up far below _last_bucket_processed: set_now
   (time_tracker_controller.lua:54-108) never reaches that bucket and set_timer queues every new timer into it
   (:138-152), so no radiant.set_realtime_timer fires for another 49.7 days of play. The state is saved, so every later
   load of the town is broken too. FindPathToEntity starts its pathfinder from such a timer (find_path_to_entity.lua:52),
   so goto_entity never becomes ready: crafters, builders and haulers idle while farmers (find_path_to_entity_type, no
   timer) keep working. A player's save had _now=-4259864.87 s and _last_bucket_processed=656190 (32809.5 s).

   Fix, on the realtime tracker only: a negative delta counts as no time, and when _now is more than one bucket behind
   _last_bucket_processed (a save made after such a step) _now resumes at the bucket after it. Timers queued after the
   step fire on that tick; timers queued before it keep their expiry. tools/save_realtime_repair.py makes the same repair
   offline on a save file. set_now may be stock or V-702's replica of it (same bucket walk); c177's first fix leg was
   SKIPPED because the pin accepted only stock.

   The client (CR-783, Codex G-1417): radiant/client.lua:68-69 makes the client VM its own realtime tracker, ticked by
   the same timer.lua, and on the installed x64 engine every clock source reaches Lua as its low 32 bits, so the same
   step back drops the client's queued realtime timers, new visibility regions and hover effects in the session where
   the PC's uptime passes 2^32 ms. The same wrapper is installed there; a client-local module, so no MP gate.
]]

local MPGate = require 'lib.mp_gate'

local V995 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v995'))
local floor = math.floor
local _installed = false
local _ctx = nil
local _c = { negative = 0, resumed = 0, mp = 0, faults = 0, delivered = 0 }
V995.counters = _c
V995._cell_active = false

local SRC = 'radiant/controllers/time_tracker_controller.lua'
local PINS = { increment_now = { 129, 132 }, set_now = { 54, 108 }, set_timer = { 154, 181 } }

local function _shape(fn, lines)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if src:sub(-#SRC) == SRC and d.linedefined == lines[1] and d.lastlinedefined == lines[2] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

-- set_now is stock or V-702's replica (v702_dispatch.lua _set_now), which keeps stock's bucket walk from
-- _last_bucket_processed to floor(now / _bucket_size); the resume relies on nothing else
local function _set_now_ok(fn)
   local ok, why = _shape(fn, PINS.set_now)
   if ok then return true end
   local okr, v702 = pcall(function() local m = require 'patches.v702_dispatch'; return m end)
   if okr and type(v702) == 'table' and fn ~= nil and rawequal(fn, rawget(v702, '_set_now')) then return true end
   return false, why
end

local function _receipt(what, ...)
   local msg = string.format(what, ...)
   if V995._cell_active then
      pcall(function() log:always('V995 CELL %s', msg) end)
   elseif _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V995 DELIVERED #1 %s', msg) end)
   end
end

-- the realtime tracker's increment; every other tracker (game state, calendar) advances through set_now
function V995._increment(orig, self, delta)
   if _ctx ~= 'client' and MPGate.latched() then
      _c.mp = _c.mp + 1
      return orig(self, delta)
   end
   local rsv = rawget(radiant, '_sv')
   if rsv and self == rawget(rsv, 'time_tracker') then
      local sv = rawget(self, '_sv')
      if type(delta) == 'number' and delta < 0 then
         _c.negative = _c.negative + 1
         _receipt('the realtime clock stepped back %.0f s; counted as no time so realtime timers keep firing', -delta)
         delta = 0
      end
      local now, bs, lbp = rawget(sv, '_now'), rawget(sv, '_bucket_size'), rawget(sv, '_last_bucket_processed')
      if type(now) == 'number' and type(bs) == 'number' and bs > 0 and type(lbp) == 'number'
            and floor((now + delta) / bs) < lbp - 1 then
         _c.resumed = _c.resumed + 1
         local behind = lbp * bs - now
         rawset(sv, '_now', (lbp + 1) * bs)
         delta = 0
         _receipt('the saved realtime clock was %.1f days behind its timers; resumed so queued realtime timers fire again',
            behind / 86400)
      end
   end
   return orig(self, delta)
end

function V995._install(C)
   assert(type(C) == 'table', 'TimeTracker class missing')
   assert(rawget(C, '_aoc_v995') == nil, 'already patched')
   for _, name in ipairs({ 'increment_now', 'set_timer' }) do
      local ok, why = _shape(rawget(C, name), PINS[name])
      assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   local ok, why = _set_now_ok(rawget(C, 'set_now'))
   assert(ok, 'set_now is neither the pinned stock body nor V-702\'s replica: ' .. tostring(why))
   local orig = rawget(C, 'increment_now')
   rawset(C, '_aoc_v995', true)
   rawset(C, 'increment_now', function(self, delta)
      local ok, res = pcall(V995._increment, orig, self, delta)
      if ok then return res end
      _c.faults = _c.faults + 1
      if _c.faults == 1 then pcall(function() log:always('V995 fault, stock increment used: %s', tostring(res)) end) end
      return orig(self, delta)
   end)
end

local function _try_install()
   local rsv = rawget(radiant, '_sv')
   local tr = type(rsv) == 'table' and rawget(rsv, 'time_tracker') or nil
   if not tr then return false, 'no realtime tracker yet' end
   V995._install(getmetatable(tr))
   return true
end

local function _report(ok, err)
   if ok then pcall(function() require('lib.perf_counters').register('v995', _c) end) end
   log:always('PATCH v995_fix %s', ok and 'INSTALLED (a realtime clock that stepped back no longer stops realtime timers)'
      or ('SKIPPED err=' .. tostring(err)))
end

function V995.install(ctx)
   if _installed or (ctx ~= 'server' and ctx ~= 'client') then return end
   _installed = true
   _ctx = ctx
   if radiant.util.get_config('v995_fix', true) == false then
      log:always('PATCH v995_fix SKIPPED (kill switch mods.aoc.v995_fix=false)')
      return
   end
   if radiant.util.get_config('v995_cell_book', false) == true then V995._cell_active = true end
   local ok, res, why = pcall(_try_install)
   if ok and res == false then
      -- radiant creates or restores its tracker in its own init; if that has not happened yet, try on the first game loop
      radiant.on_game_loop_once('v995 install', function()
         local ok2, res2, why2 = pcall(_try_install)
         _report(ok2 and res2 == true, ok2 and why2 or res2)
      end)
      return
   end
   _report(ok and res == true, ok and why or res)
end

return V995
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7efd0164
