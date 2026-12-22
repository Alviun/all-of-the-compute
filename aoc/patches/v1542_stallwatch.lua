--[[
   V-1542 (gate v1542_fix, default on; kill switch mods.aoc.v1542_fix=false; client, also in multiplayer).
   A player's log (2026-12-09) ended with a server that stopped writing at 19:15:09, without an error, while the client
   went on for nine more minutes until the process ran out of memory; nothing in the log said that or when the server
   had stopped. The client now asks the server a trivial question (aoc:v1542_alive, answered at once by
   call_handlers/v1542_handler.lua) every ASK_S seconds of real time. The asking runs on the client's render-frame trace,
   so it goes on as long as the game draws, whatever the server does. A question still unanswered after STALL_S seconds
   writes one row naming that, and its answer, when it comes, one more row with how long the server was silent; a long
   save of a big town can do the same. At most MAX_REPORTS such pairs per session. One question is out at a time;
   nothing else in the game changes.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1542'))

V.ASK_S = 10
V.STALL_S = 30
V.CHECK_S = 1
V.MAX_REPORTS = 20
-- lib.clock_us looked up once per VM: a require on every frame went through env.lua's module lookup (D4); the clock
-- itself is still read on every call
local _clock = nil
local function _now_us()
   local m = _clock
   if m == nil then
      m = require('lib.clock_us')
      _clock = m
   end
   return m.now_us()
end
V._deps = {
   now_us = _now_us,   -- V-1197: whole across the clock's wrap
   ask = function(done) return _radiant.call('aoc:v1542_alive'):done(done):fail(done) end,
   trace = function(fn) return _radiant.client.trace_render_frame():on_frame_start('aoc v1542 server watch', fn) end,
   on_ready = function(fn) radiant.events.listen_once(radiant, 'radiant:client:server_ready', fn) end,
}
local _c = { asks = 0, answers = 0, stalls = 0, recovered = 0, longest_s = 0, unreported = 0 }
V.counters = _c
local _installed, _trace = false, nil
local _pending, _last_ask, _last_check = nil, nil, nil

local function _answered(q)
   if _pending ~= q then return end
   _pending = nil
   _c.answers = _c.answers + 1
   local waited = (V._deps.now_us() - q.sent) / 1000000
   if waited > _c.longest_s then _c.longest_s = waited end
   if q.reported then
      _c.recovered = _c.recovered + 1
      log:always('V1542 the server answered the client again after %d s', math.floor(waited + 0.5))
   end
end

local function _ask(now)
   local q = { sent = now, reported = false }
   _pending, _last_ask = q, now
   _c.asks = _c.asks + 1
   local ok = pcall(V._deps.ask, function() _answered(q) end)
   if not ok and _pending == q then _pending = nil end
end

-- one rendered frame: at most one look a second
function V.on_frame()
   local now = V._deps.now_us()
   if _last_check ~= nil and now - _last_check < V.CHECK_S * 1000000 then return end
   _last_check = now
   local q = _pending
   if q ~= nil then
      local waited = (now - q.sent) / 1000000
      if not q.noticed and waited >= V.STALL_S then
         q.noticed = true
         _c.stalls = _c.stalls + 1
         if _c.stalls <= V.MAX_REPORTS then
            q.reported = true
            log:always('V1542 the server has not answered the client for %d s; if the game stays frozen, the server stopped about then (a save of a big town can also take this long)', math.floor(waited))
         else
            _c.unreported = _c.unreported + 1
         end
      end
      return
   end
   if _last_ask == nil or now - _last_ask >= V.ASK_S * 1000000 then _ask(now) end
end

function V.start()
   if _trace ~= nil then return end
   local ok, t = pcall(V._deps.trace, function() pcall(V.on_frame) end)
   if ok then _trace = t end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1542_fix', true) == false then
      log:always('PATCH v1542_fix SKIPPED (kill switch mods.aoc.v1542_fix=false)')
      return
   end
   local ok = pcall(function()
      assert(type(_host.get_realtime_us) == 'function' and _radiant.client.trace_render_frame and type(_radiant.call) == 'function')
   end)
   if not ok then
      log:always('PATCH v1542_fix SKIPPED (the client has no frame trace, realtime clock or server call)')
      return
   end
   V._deps.on_ready(function() V.start() end)
   log:always('PATCH v1542_fix INSTALLED (the client asks the server every %d s and writes a row when it has not answered for %d s)', V.ASK_S, V.STALL_S)
end

-- tests only
function V._reset()
   _installed, _trace, _pending, _last_ask, _last_check = false, nil, nil, nil, nil
   for k in pairs(_c) do _c[k] = 0 end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c7e80f16
