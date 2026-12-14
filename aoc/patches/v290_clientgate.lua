--[[
   V-290 presence update call gate (client-local, gate mods.aoc.v290_client_gate, default ON since its fix/control cells
   2026-10-11 (C-720; kill switch mods.aoc.v290_client_gate=false); Alviun chose "throttle
   to vanilla 30/s" 2026-10-10, relayed to Codex for the build/test pre-GO).

   PresenceClientService:_start_call_timer (presence_client_service.lua:39-66) asks for a 33 ms interval, but the
   native NonPersistentTimer stores whole seconds (census 1290: sub-second intervals get duration 0), so the callback
   runs on every client loop (C989: ~565 fires per 2 s) instead of its requested ~30/s.

   Seam: only the pinned _start_call_timer. For the duration of that one synchronous call radiant.set_realtime_interval
   is swapped for a filter that gates exactly the first ("presence server update call", 33, fn) creation; every other
   interval goes to the original unchanged, and the global is restored when the call returns (CAS: only while it still
   holds our filter). The native handle is returned unchanged, so self._call_timer, its destroy and ACE's limited 500 ms
   timer stay stock. A timer that already exists at install is left stock (no takeover).

   Gate (per wrapped callback): the first fire runs; afterwards a fire runs only when radiant.get_realtime() (seconds)
   has advanced >= 0.033 s since the last run, phase-locked (last += period); a gap >= 2 periods re-anchors (one run,
   no catch-up burst). The callback only sends dirty groups and clears their flags when it runs, so a skipped fire
   leaves every flag for the next run and the settled final presence after a flush is unchanged; intermediate states
   and the exact RPC sequence are not (stock setters may replace a dirty value between flushes) -- this is the chosen
   throttling. Extra age is the 33 ms target period plus the delay to the next native fire (a hitch can add more).
   A multiplayer presence datastore (self._sv.is_multiplayer == true) runs every fire stock; before that flag is
   known this does not prove startup 2P parity. A
   clock that is not a finite number or runs backwards, or a fault in the gate itself, latches this callback to stock
   for the rest of the session. A throwing original propagates as stock. No CPU or frame claim.
]]

local V290G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v290g'))

local PERIOD = 0.033
local REASON, DELAY_MS = 'presence server update call', 33
local CLASS_PATH = 'stonehearth.services.client.presence_client.presence_client_service'
V290G.PIN = { 'services/client/presence_client/presence_client_service.lua', 39, 66, 'b79d8ba3:1646' }

local _installed = false
local _c = { calls = 0, wrapped = 0, fires = 0, runs = 0, skips = 0, reanchors = 0, latched = 0, mp = 0, swap_kept = 0, other_intervals = 0, preexisting = 0, delivered = 0 }
V290G._cell_active = false
V290G.counters = _c

function V290G.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V290G.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V290G._matches = _matches

local function _finite(x)
   return type(x) == 'number' and x == x and x ~= math.huge and x ~= -math.huge
end

local function _is_mp(svc)
   local sv = type(svc) == 'table' and rawget(svc, '_sv')
   return type(sv) == 'table' and sv.is_multiplayer == true
end

local function _realtime() return radiant.get_realtime() end

-- One gate decision. `st` is the gate's own state ({ clock, last, stock }), made once per gate: the callback fires on
-- every client loop, and a closure made per fire was new garbage each time.
local function _decide(st, svc)
   if _is_mp(svc) then return 'mp' end
   local now = st.clock()
   if not _finite(now) then return 'latch' end
   if st.last == nil then st.last = now; return 'run' end
   local d = now - st.last
   if d < 0 then return 'latch' end
   if d < PERIOD then return 'skip' end
   if d >= 2 * PERIOD then st.last = now; _c.reanchors = _c.reanchors + 1 else st.last = st.last + PERIOD end
   return 'run'
end

-- The gated callback: returns the original's result when it runs, nothing when it skips.
function V290G.gate(fn, svc, clock)
   local st = { clock = clock or _realtime, last = nil, stock = false }
   return function(...)
      _c.fires = _c.fires + 1
      if st.stock then return fn(...) end
      local ok, run = pcall(_decide, st, svc)
      if not ok or run == 'latch' then
         st.stock = true
         _c.latched = _c.latched + 1
         return fn(...)
      end
      if run == 'mp' then _c.mp = _c.mp + 1; return fn(...) end
      if run == 'skip' then
         _c.skips = _c.skips + 1
         if _c.delivered == 0 and not V290G._cell_active then
            _c.delivered = 1   -- one bounded receipt: the first fire the gate held back to the requested period
            pcall(function() log:always('V290 DELIVERED #1 presence update call held to its 33 ms period (native fire %d, run %d)', _c.fires, _c.runs) end)
         end
         return
      end
      _c.runs = _c.runs + 1
      return fn(...)
   end
end

function V290G.make_wrapper(orig)
   return function(self, ...)
      _c.calls = _c.calls + 1
      local real = radiant.set_realtime_interval
      local captured = false
      local filter
      filter = function(reason, delay_ms, fn, ...)
         if not captured and reason == REASON and delay_ms == DELAY_MS and type(fn) == 'function' then
            captured = true
            _c.wrapped = _c.wrapped + 1
            return real(reason, delay_ms, V290G.gate(fn, self), ...)
         end
         _c.other_intervals = _c.other_intervals + 1
         return real(reason, delay_ms, fn, ...)
      end
      radiant.set_realtime_interval = filter
      local res = { pcall(orig, self, ...) }
      if rawequal(radiant.set_realtime_interval, filter) then
         radiant.set_realtime_interval = real
      else
         _c.swap_kept = _c.swap_kept + 1   -- someone replaced it meanwhile: theirs stays
      end
      if not res[1] then error(res[2], 0) end
      return unpack(res, 2, table.maxn(res))
   end
end

function V290G.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v290_client_gate SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v290_client_gate', true) == false then
      log:always('PATCH v290_client_gate SKIPPED (kill switch mods.aoc.v290_client_gate=false)')
      return
   end
   local ok, err = pcall(function()
      local C = radiant.mods.require(CLASS_PATH)
      assert(type(C) == 'table', 'PresenceClientService missing')
      assert(rawget(C, '_aoc_v290g') == nil, 'already patched')
      local orig = rawget(C, '_start_call_timer')
      local okp, why = _matches(orig, V290G.PIN)
      assert(okp, '_start_call_timer is not the pinned stock body: ' .. tostring(why))
      V290G.orig = orig
      V290G.wrapper = V290G.make_wrapper(orig)
      C._start_call_timer = V290G.wrapper
      C._aoc_v290g = true
   end)
   local svc = stonehearth and stonehearth.presence_client
   if ok and type(svc) == 'table' and rawget(svc, '_call_timer') ~= nil then
      _c.preexisting = 1   -- created before install: stays stock, no takeover
   end
   log:always('PATCH v290_client_gate %s', ok and ('INSTALLED (presence update call 33 ms gated to its requested period; client-local' .. (_c.preexisting == 1 and '; existing timer left stock)' or ')'))
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v290g', _c) end)
      V290G._row = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('v290g row', 10000, function()
         log:always('V290GATE calls=%d wrapped=%d fires=%d runs=%d skips=%d reanchors=%d latched=%d mp=%d other_intervals=%d swap_kept=%d preexisting=%d',
            _c.calls, _c.wrapped, _c.fires, _c.runs, _c.skips, _c.reanchors, _c.latched, _c.mp, _c.other_intervals, _c.swap_kept, _c.preexisting)
      end) or nil
   end
end

return V290G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1b3af4b4
