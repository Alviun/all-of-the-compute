--[[
   V-702 (gate mods.aoc.v702_fix, default on since its fix/control cells, c67; master mods.aoc.patches_enabled; server
   only; MPGate.latched() is the first branch): stock TimeTracker:set_now (radiant/controllers/
   time_tracker_controller.lua:54-108) dispatches every due timer through radiant.xpcall(function() timer:fire(now) end)
   at :91, one new closure per fire. One class serves the realtime, game state and calendar trackers.

   Fix (G-1098 design): set_now on the live class (read off the game state tracker, as the V-702 census does) becomes a
   replica of the pinned body that differs only at :91. The dispatch reads radiant.xpcall first (stock evaluates the
   callee before it builds the closure), then borrows one of FRAMES frames made at install, { timer, now, fn, used },
   whose fn is a fixed zero-argument thunk running frame.timer:fire(frame.now). A borrowed frame leaves the free list
   before it is filled and is referenced only by the running call; it is emptied and returned only after the selected
   xpcall has returned, so a callback that yields keeps its frame until it resumes and finishes, and an abandoned
   coroutine takes its frame to the GC (the list only shrinks). With no free frame (nested set_now on other trackers,
   suspended dispatches) or when the selected function is not the certified radiant.xpcall (commons.lua:64-69), the
   dispatch builds exactly the stock closure and calls the same selected function. Bucket order, _next_timers, now,
   callbacks, the handler, errors and returns are stock's. Inputs the replica does not model exactly (the :55/:56
   assertion paths, a non-table _sv/_buckets, a non-number now/_bucket_size/_last_bucket_processed/
   _buckets_per_interval) go to the original before any write, so their errors are the original's. An error raised
   later by one of the replica's own expressions (say a timer without get_expire_time) names this file's line, and
   tracebacks from timer callbacks show this set_now and the frame thunk in place of :54-108 and the :91 closure.

   Import-time captures: the original reads ALWAYS_CLEAR_TIMERS (:3) and floor (:7) as upvalues bound when its file
   was imported; they are never read here (no upvalue access). They are bound by behaviour: at install the original
   set_now runs on private probe trackers (own _sv tables, a counting _remove_inactive_timers on the probe, no buckets,
   no timers, nothing shared), the replica runs on identical probes with the flag the original showed, and install
   proceeds only if every probe ends in the same state with the same counts. That fixes the captured flag exactly (it
   is only ever tested for truth) and floor on quotients that tell it from truncation, ceiling, rounding and identity
   (2.5, -1.5, 3, 0.7, 0.5) and from any shift of 0.001 or more (0.95, -0.05, 0.999); the replica uses math.floor,
   certified a C builtin. Provenance: radiant loads this controller for its own trackers before any mod script runs, so
   the original's floor is the builtin unless radiant itself replaced math.floor, which it does not. Pins are x64
   compiled-body hashes (the census scheme); another build fails the pins and keeps stock.

   Composition: refused while v702_census is requested (it measures and pins stock set_now) and whenever the live
   set_now is not the pinned original. Kill switch v702_fix=false. One bounded `V702 DELIVERED #1` the first time a
   frame serves a second fire (stock allocates a closure for each); cell provenance goes to cell_reused.

   V-984 (kill switch mods.aoc.v984_fix=false, default on; lives in this replica, so MP, the delegated shapes and a
   refused arm run the original): stock :62 makes self._sv._next_timers = {} on every round and _queue_next_timers
   (:183-195) drops it again, also when the round walks no bucket. The replica makes the list right before the first
   bucket it walks, once per round as stock does and before any timer method or callback of the round can run (those
   are what read it: :94-96 and set_timer :165-172). A round without a bucket runs no timer code, leaves the field
   nil, which _queue_next_timers accepts, and ends in stock's state. false makes the list at stock's place. Counter
   v984_lists_skipped; one bounded `V984 DELIVERED #1` at the first such round outside install probes and cells.

   Addendum 2026-12-09 (under v702_fix): stock asks a timer that is not due yet is_active a second time (:94) although
   only get_expire_time, get_reason and the stats table ran since the first ask (:82); both timer kinds answer from a
   const getter (NonPersistentTimer's binding: is_active and get_expire_time are const members) or a field read
   (radiant:controllers:timer), so the answer cannot have changed. Such a timer is listed again without the second
   call; a fired timer is asked as before. Counter not_due; one bounded `V702 DELIVERED #2` outside cells.
]]

local MPGate = require 'lib.mp_gate'

local V702F = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v702fix'))
local _installed = false
local _c = { fallback = 0, delegated_mp = 0, delegated_shape = 0, delivered = 0, cell_reused = 0, not_due = 0, not_due_delivered = 0 }
V702F.counters = _c
V702F._cell_active = false
-- V-984: rounds that walked no bucket and made no waiting list
local _c984 = { lists_skipped = 0, delivered = 0 }
V702F.v984_counters = _c984

local FRAMES = 4
V702F.FRAMES = FRAMES
local TTF = 'radiant/controllers/time_tracker_controller.lua'
local CMF = 'radiant/modules/commons.lua'
-- { file suffix, linedefined, lastlinedefined, compiled-body hash } (V702Census.body_hash scheme, size_t 8)
local PINS = {
   set_now = { TTF, 54, 108, 'acd8b45d:1811' },
   _queue_next_timers = { TTF, 183, 195, '0124b237:832' },
   _remove_inactive_timers = { TTF, 112, 123, '1396f2ff:625' },
   xpcall = { CMF, 64, 69, '94166d96:300' },
   default_xpcall_handler = { CMF, 51, 62, 'ee434783:371' },
}
V702F.PINS = PINS
-- { _bucket_size, _last_bucket_processed, now }: quotients 2.5, -1.5, 3, 0.7, 0.5, then 0.95, -0.05 and 0.999 next to
-- an integer boundary, which also reject a floor shifted by 0.001 or more (G1154: floor(n + 0.1) passed the first five)
local PROBES = { { 4, 0, 10 }, { 4, -3, -6 }, { 3, 0, 9 }, { 10, 0, 7 }, { 2, 0, 1 }, { 20, 0, 19 }, { 20, -1, -1 }, { 1000, 0, 999 } }
V702F.PROBES = PROBES

local floor = math.floor
local rawequal, type = rawequal, type

local ORIG, CLASS, ALWAYS, CERT_XP = nil, nil, nil, nil
local _free, _nfree = {}, 0
local _reuse_seen = false
local LAZY, _skip_seen = true, false   -- V-984: the switch and its receipt latch
-- V-1324 (Codex G-1346 T; kill switch v1324_fix): the round clears a bucket slot only when the slot holds something or
-- the bucket table has a metatable (its write is then observable); in Lua 5.1 a nil written to a missing key still
-- inserts a dead slot and can grow the table. Reads, the cursor write and the callback order are stock's.
local SPARSE = true
local _c1324 = { cleared = 0, skipped = 0, delivered = 0 }

local function _norm(s)
   s = tostring(s or ''):gsub('^[@=]', '')
   return (s:gsub('\\', '/'):lower())
end

local function _pin(fn, name, p, body_hash)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = _norm(d.source or d.short_src)
   local n = #p[1]
   assert((src == p[1] or (#src > n and src:sub(-n) == p[1] and src:sub(-n - 1, -n - 1) == '/'))
      and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _builtin(fn)
   return type(fn) == 'function' and not pcall(require('lib.body_dump').dump, fn)
end

local function _frame()
   local f = { timer = nil, now = nil, used = false }
   f.fn = function() f.timer:fire(f.now) end
   return f
end

local function _reused()
   _reuse_seen = true
   if V702F._cell_active then
      _c.cell_reused = _c.cell_reused + 1
      _reuse_seen = false
   elseif _c.delivered == 0 then
      _c.delivered = 1
      log:always('V702 DELIVERED #1 a due timer fired through a reused dispatch frame (stock allocates a new closure for every fire)')
   end
end

-- V-984 receipt: the first round of the armed replica that made no list, outside cells
local function _skipped()
   if CLASS == nil or V702F._cell_active then return end
   _skip_seen = true
   _c984.delivered = 1
   pcall(function() log:always('V984 DELIVERED #1 a timer round that walked no bucket made no waiting list (stock makes and drops one every round)') end)
end

local function _not_due_seen()
   _c.not_due_delivered = 1
   pcall(function() log:always('V702 DELIVERED #2 a timer not yet due was listed again without a second is_active') end)
end

local function _set_now(self, now, ...)
   if MPGate.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      return ORIG(self, now, ...)
   end
   local sv0 = not self._timers and self._sv
   if type(sv0) ~= 'table' or sv0._next_timers or type(now) ~= 'number' or type(sv0._bucket_size) ~= 'number'
      or type(sv0._last_bucket_processed) ~= 'number' or type(sv0._buckets_per_interval) ~= 'number'
      or type(sv0._buckets) ~= 'table' then
      _c.delegated_shape = _c.delegated_shape + 1
      return ORIG(self, now, ...)
   end

   self._sv._now = now
   local current_bucket = floor(now / self._sv._bucket_size)

   -- V-984: `listed` says the round's list exists; with the switch off it is made here, at stock's place (:62)
   local listed = not LAZY
   if listed then
      self._sv._next_timers = {}
   end
   local i = self._sv._last_bucket_processed

   self._sv._buckets_per_interval = (self._sv._buckets_per_interval * 0.9) + (current_bucket - i + 1) * 0.1

   while i <= current_bucket do
      local bt = self._sv._buckets
      local bucket = bt[i]
      if bucket ~= nil or not SPARSE or getmetatable(bt) ~= nil then
         bt[i] = nil
         _c1324.cleared = _c1324.cleared + 1
      else
         _c1324.skipped = _c1324.skipped + 1
         if _c1324.delivered == 0 and CLASS ~= nil and not V702F._cell_active then
            _c1324.delivered = 1
            pcall(function() log:always('V1324 DELIVERED #1 a timer round left an empty bucket slot unwritten (stock writes nil to it)') end)
         end
      end
      self._sv._last_bucket_processed = i

      i = i + 1
      if bucket then
         if not listed then
            -- made once, before the first timer method of the round can read it
            self._sv._next_timers = {}
            listed = true
         end
         for _, timer in ipairs(bucket) do
            if timer.is_active and timer:is_active() then
               local should_fire = timer:get_expire_time() <= now

               if self._timer_stats then
                  radiant.inc2d(self._timer_stats, timer:get_reason(), should_fire and 'fire_count' or 'misfire_count')
               end

               if should_fire then
                  -- :91 without the per-fire closure: the callee first, then a free frame or the stock closure
                  local xp = radiant.xpcall
                  local f = nil
                  if _nfree > 0 and rawequal(xp, CERT_XP) then
                     f = _free[_nfree]
                     _free[_nfree] = nil
                     _nfree = _nfree - 1
                  end
                  if f then
                     f.timer, f.now = timer, now
                     xp(f.fn)
                     f.timer, f.now = nil, nil
                     _nfree = _nfree + 1
                     _free[_nfree] = f
                     if not _reuse_seen then
                        if f.used then _reused() else f.used = true end
                     end
                  else
                     _c.fallback = _c.fallback + 1
                     xp(function() timer:fire(now) end)
                  end
                  if timer:is_active() then
                     table.insert(self._sv._next_timers, timer)
                  end
               else
                  -- not due: nothing that can change is_active ran since it was asked above (header, addendum)
                  _c.not_due = _c.not_due + 1
                  if _c.not_due_delivered == 0 and not V702F._cell_active and CLASS ~= nil then _not_due_seen() end
                  table.insert(self._sv._next_timers, timer)
               end
            end
         end
      end
   end
   if not listed then
      _c984.lists_skipped = _c984.lists_skipped + 1
      if not _skip_seen then _skipped() end
   end
   self:_queue_next_timers()

   if ALWAYS then
      self:_remove_inactive_timers()
   end
end
V702F._set_now = _set_now

-- Runs set_now on a private probe tracker; returns its end state and how often the probe's own
-- _remove_inactive_timers ran.
local function _probe(C, set_now, p)
   local sv = { _buckets = {}, _bucket_size = p[1], _last_bucket_processed = p[2], _now = 0, _buckets_per_interval = 0.5 }
   local t = setmetatable({}, C)
   rawset(t, '_sv', sv)
   local n = 0
   rawset(t, '_remove_inactive_timers', function() n = n + 1 end)
   set_now(t, p[3])
   return { sv._now, sv._last_bucket_processed, sv._buckets_per_interval, sv._next_timers == nil and 1 or 0,
            next(sv._buckets) == nil and 1 or 0, n }
end

-- Binds the original's import-time ALWAYS_CLEAR_TIMERS and floor by behaviour; returns the flag or raises.
function V702F._bind_captures(C, orig)
   local first = _probe(C, orig, PROBES[1])
   assert(first[6] == 0 or first[6] == 1, 'the original cleared ' .. tostring(first[6]) .. ' times in one call')
   local flag = first[6] == 1
   local saved = ALWAYS
   ALWAYS = flag
   local ok, err = pcall(function()
      for k, p in ipairs(PROBES) do
         local a = k == 1 and first or _probe(C, orig, p)
         local b = _probe(C, _set_now, p)
         for j = 1, #a do
            assert(rawequal(a[j], b[j]) or a[j] == b[j], string.format('probe %d field %d: original %s replica %s', k, j, tostring(a[j]), tostring(b[j])))
         end
      end
   end)
   ALWAYS = saved
   if not ok then error(err, 0) end
   return flag
end

-- tr = { rt, gs, cl }: the named trackers; the class is read off the game state tracker
function V702F.arm(tr, body_hash)
   assert(type(tr) == 'table' and type(tr.gs) == 'table', 'game state TimeTracker missing')
   local C = getmetatable(tr.gs)
   assert(type(C) == 'table' and rawequal(rawget(C, '__index'), C), 'TimeTracker class not reachable through the game state tracker')
   for _, k in ipairs({ 'rt', 'cl' }) do
      if tr[k] ~= nil then assert(rawequal(getmetatable(tr[k]), C), k .. ' tracker on a different class') end
   end
   assert(rawget(C, '_aoc_v702') == nil, 'set_now is wrapped by the V-702 census')
   assert(rawget(C, '_aoc_v702fix') == nil, 'already installed')
   for _, name in ipairs({ 'set_now', '_queue_next_timers', '_remove_inactive_timers' }) do
      _pin(rawget(C, name), 'TimeTracker.' .. name, PINS[name], body_hash)
   end
   _pin(radiant.xpcall, 'radiant.xpcall', PINS.xpcall, body_hash)
   _pin(radiant.default_xpcall_handler, 'radiant.default_xpcall_handler', PINS.default_xpcall_handler, body_hash)
   assert(_builtin(xpcall), 'xpcall is not the builtin')
   assert(_builtin(floor) and rawequal(floor, math.floor), 'math.floor is not the builtin')
   local orig = rawget(C, 'set_now')
   ORIG = orig   -- the probes never delegate; a delegation inside them would compare the original with itself
   local okb, flag = pcall(V702F._bind_captures, C, orig)
   if not okb then
      ORIG = nil
      error('import-time capture not bound: ' .. tostring(flag), 0)
   end
   -- every check above precedes the first write to the class
   CLASS, ALWAYS, CERT_XP = C, flag, radiant.xpcall
   _c984.lists_skipped = 0   -- the probe rounds above are not play
   for k = 1, FRAMES do _free[k] = _frame() end
   _nfree = FRAMES
   rawset(C, '_aoc_v702fix', true)
   rawset(C, 'set_now', _set_now)
   return flag
end

local function _calendar_tracker()
   local st = rawget(_G, 'stonehearth')
   local cal = type(st) == 'table' and st.calendar or nil
   local sv = type(cal) == 'table' and cal._sv or nil
   return type(sv) == 'table' and sv._time_tracker or nil
end

-- true when the replica was armed
local function _install_v702()
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v702_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v702_fix', true) == false then
      log:always('PATCH v702_fix SKIPPED (kill switch mods.aoc.v702_fix=false)')
      return
   end
   if MPGate.latched() then
      log:always('PATCH v702_fix SKIPPED (MP session; stock set_now)')
      return
   end
   local flag
   local ok, err = pcall(function()
      assert(radiant.util.get_config('v702_census', false) ~= true, 'v702_census requested (it measures and pins stock set_now)')
      local sv = radiant._sv
      assert(type(sv) == 'table', 'radiant._sv missing')
      local Census = require 'patches.v702_census'
      flag = V702F.arm({ rt = sv.time_tracker, gs = sv.game_state_time_tracker, cl = _calendar_tracker() }, Census.body_hash)
   end)
   if not ok then
      log:always('PATCH v702_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v702_fix INSTALLED (TimeTracker.set_now dispatches due timers through %d reusable frames instead of one closure per fire; stock closure when none is free or radiant.xpcall is foreign; import-time captures bound by probe: always_clear_timers=%s, floor certified; MP runs stock)',
      FRAMES, tostring(flag))
   pcall(function() require('lib.perf_counters').register('v702fix', _c) end)
   return true
end

function V702F.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   -- read before the arm: the binding probes run the replica in the form that will be live
   LAZY = radiant.util.get_config('v984_fix', true) ~= false
   SPARSE = radiant.util.get_config('v1324_fix', true) ~= false
   local armed = _install_v702()
   if not LAZY then
      log:always('PATCH v984_fix SKIPPED (kill switch mods.aoc.v984_fix=false)')
   elseif armed then
      log:always('PATCH v984_fix INSTALLED (a timer round that walks no bucket makes no waiting list; the list is made before the first bucket walked; inside the V-702 set_now replica, MP runs stock)')
      pcall(function() require('lib.perf_counters').register('v984', _c984) end)
   else
      log:always('PATCH v984_fix SKIPPED (the V-702 set_now replica is not installed; stock set_now makes its list every round)')
   end
   if not SPARSE then
      log:always('PATCH v1324_fix SKIPPED (kill switch mods.aoc.v1324_fix=false)')
   elseif armed then
      log:always('PATCH v1324_fix INSTALLED (a timer round writes nil only to a bucket slot that holds something; inside the V-702 set_now replica, MP runs stock)')
      pcall(function() require('lib.perf_counters').register('v1324', _c1324) end)
   else
      log:always('PATCH v1324_fix SKIPPED (the V-702 set_now replica is not installed)')
   end
end
V702F.counters1324 = _c1324

-- test/cell seam: identities and pool state, never written through
function V702F._debug()
   return { orig = ORIG, class = CLASS, always = ALWAYS, xp = CERT_XP, free = _nfree, frames = _free, lazy = LAZY }
end

return V702F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7884a8b9
