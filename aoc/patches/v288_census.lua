--[[
   V-288 read-only timer cohort census (gate mods.aoc.v288_census, default off; server; observation only).

   Every calendar timer is made by CalendarService:_create_timer(reason, duration, fn, repeating, persistent)
   (calendar_service.lua:379-409) and every one fires inside the calendar TimeTracker's set_now
   (time_tracker_controller.lua:54-108), which drains all due buckets in one call; a repeating timer re-arms from the
   shared dispatch time, so same-duration timers stay phase-locked (the V-288 mechanism).

   The census wraps two instance slots on the live calendar service only:
     _create_timer  non-persistent timers get a timing wrapper around their callback (same arguments, results and
                    errors; the wrapper books the elapsed host-clock microseconds under the family key
                    "<reason>|<duration seconds>"); persistent timers are counted per reason, never wrapped
     set_now        on the service's TimeTracker instance: one epoch per call; its inclusive wall is the epoch wall
   Per family it keeps: callbacks, due epochs, the largest same-epoch cohort count and wall (each a separate maximum)
   and the worst epoch as one joint row (its cohort count and wall together), epochs whose family cohort reached 5 ms
   and 10 ms, and due epochs that overlapped a long epoch (set_now >= 60 ms). Pre-registered decision
   (research/V288_TIMER_COHORT_SOURCE_AND_CURRENT_RESIDUAL_2026-08-28.md): BOM a family whose largest natural cohort
   stays below 5 ms with no long-epoch overlap across at least five due epochs.

   G-1130 owner/deadline/epoch shadow (same gate, still read-only; it never moves, delays or suppresses a timer):
     owner     the creating call site (first frame outside the calendar, the tracker, this file and tail-call markers)
     offset    each wrapped timer's creation time and its phase (creation time mod duration); timers created before
               the first epoch after the install (load-time owners) are counted apart
     dispatch  the tracker time each callback actually ran at against its deadline (creation + duration, then the
               previous dispatch + duration for a repeating timer, as NonPersistentTimer:fire re-arms): the lateness,
               bounded by the largest tracker-time step between two set_now calls, plus the buckets one epoch drained;
               a fire before the modelled deadline (an owner re-timed it) is counted as early, outside the lateness
     restarts  (V-761 observation, G-1131) the ACE restock-director watchdog family: BEFORE each of its callbacks every
               inventory's directors are snapshotted as scalars (both restockable and both reconsider queues,
               failed and reconsidering items, errands, storages, started, idle hours -- 'unknown' when unreadable),
               identities are compared after it; a reboot is counted with the whole callback wall (not an isolated
               construction) and the replaced director's pre-call shape is written once per class; the probe's own
               time is booked apart (probe_us)
   RNG draws and gameplay output of a callback are NOT observed (named as such in the rows); save/load is covered only
   by the load-time creation count above.
   Rows: `V288CENSUS SUMMARY` every 60 s (top families by largest cohort wall), `V288CENSUS FAMILY` and
   `V288SHADOW FAMILY` per family in the last summary, `V288SHADOW REBOOT` per distinct stuck-director shape. Timers
   created before the install are not seen (the census reports only the timers it wrapped). Unavailable host clock ->
   SKIPPED. MP latched -> nothing wrapped.
]]

local MPGate = require 'lib.mp_gate'
local Clock = require 'lib.host_clock'

local V288 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v288census'))
local _installed = false
local _fam = {}          -- key -> stats
local _persistent = {}   -- reason -> count
local _cur = nil         -- epoch accumulator: key -> { n, us }
local _now = nil         -- tracker time of the set_now being drained
local _first_epoch_seen = false
local _c = { epochs = 0, long_epochs = 0, wrapped = 0, persistent = 0, callbacks = 0, max_epoch_us = 0,
             max_step = 0, max_buckets = 0, reboots = 0, reboot_rows = 0, probe_faults = 0 }
V288.counters = _c
V288.LONG_US = 60000
V288.MAX_SITES = 6
V288.MAX_PHASES = 16
V288.MAX_REBOOT_ROWS = 8
local WATCHDOG = 'restock director watchdog'
local SKIP_SRC = { 'calendar_service', 'time_tracker' }
local MY_SRC = debug.getinfo(1, 'S').source

local function _stats(key)
   local s = _fam[key]
   if not s then
      s = { callbacks = 0, due = 0, max_n = 0, max_us = 0, ge5 = 0, ge10 = 0, long_overlap = 0, us = 0,
            worst_n = 0, worst_us = 0, worst_now = -1,
            sites = {}, nsites = 0, timers = 0, load_time = 0, phases = {}, nphases = 0,
            late_max = 0, late_sum = 0, late_n = 0, early = 0,
            reboots = 0, reboot_us = 0, reboot_max_us = 0, check_us = 0, probe_us = 0 }
      _fam[key] = s
   end
   return s
end

local function _book(key, us, s)
   _c.callbacks = _c.callbacks + 1
   s.callbacks = s.callbacks + 1
   s.us = s.us + us
   if _cur then
      local e = _cur[key]
      if not e then e = { n = 0, us = 0 }; _cur[key] = e end
      e.n = e.n + 1
      e.us = e.us + us
   end
end

local function _close_epoch(cur, epoch_us, now)
   _c.epochs = _c.epochs + 1
   if epoch_us > _c.max_epoch_us then _c.max_epoch_us = epoch_us end
   local long = epoch_us >= V288.LONG_US
   if long then _c.long_epochs = _c.long_epochs + 1 end
   for key, e in pairs(cur) do
      local s = _stats(key)
      s.due = s.due + 1
      if e.n > s.max_n then s.max_n = e.n end
      if e.us > s.max_us then s.max_us = e.us end
      -- the worst epoch as one joint row: its own count and wall, never two separate maxima
      if e.us > s.worst_us then s.worst_us = e.us; s.worst_n = e.n; s.worst_now = now or -1 end
      if e.us >= 5000 then s.ge5 = s.ge5 + 1 end
      if e.us >= 10000 then s.ge10 = s.ge10 + 1 end
      if long then s.long_overlap = s.long_overlap + 1 end
   end
end

-- the first frame outside the calendar, the tracker and this file: the timer's owner
local function _site()
   for level = 3, 12 do
      local d = debug.getinfo(level, 'Sl')
      if not d then return '?' end
      local src = tostring(d.short_src)
      -- a tail call (calendar set_interval -> _create_timer) leaves a '(tail call)' marker frame: skip it to the owner
      local skip = d.what == 'C' or d.what == 'tail' or d.source == MY_SRC
      for i = 1, #SKIP_SRC do
         if src:find(SKIP_SRC[i], 1, true) then skip = true; break end
      end
      if not skip then return src .. ':' .. tostring(d.currentline) end
   end
   return '?'
end

local function _note_site(s, site)
   local n = s.sites[site]
   if n then s.sites[site] = n + 1; return end
   if s.nsites >= V288.MAX_SITES then site = 'other' end
   if not s.sites[site] then s.nsites = s.nsites + 1 end
   s.sites[site] = (s.sites[site] or 0) + 1
end

local function _note_phase(s, phase)
   if s.phases[phase] then s.phases[phase] = s.phases[phase] + 1; return end
   if s.nphases >= V288.MAX_PHASES then s.phases_overflow = true; return end
   s.nphases = s.nphases + 1
   s.phases[phase] = 1
end

-- G-1131: a native queue's size, or 'unknown' (never a number standing in for "absent")
local function _qsize(q)
   if q == nil then return 'unknown' end
   local ok, n = pcall(function() return q:get_size() end)
   return (ok and type(n) == 'number') and n or 'unknown'
end

local function _count(t)
   if type(t) ~= 'table' then return 'unknown' end
   local n = 0
   for _ in pairs(t) do n = n + 1 end
   return n
end

-- the scalar state of one ACE RestockDirector (ace restock_director.lua:64-91), read BEFORE the watchdog callback can
-- destroy it (destroy -> _ensure_stopped:366-376 clears _started); ACE's has_items_in_queue (:310-313) is true while
-- either restockable queue, _reconsidering_items or _failed_items is non-empty
local function _director_state(d, now)
   local lst = d._last_success_time
   return {
      rq = _qsize(d._restockable_items_queue), rqh = _qsize(d._restockable_high_quality_items_queue),
      cq = _qsize(d._reconsider_items_queue), cqh = _qsize(d._reconsider_high_quality_items_queue),
      failed = _count(d._failed_items), reconsidering = _count(d._reconsidering_items),
      errands = _count(d._errands), storages = _count(d._storage_filters),
      started = (d._started == true and 1) or (d._started == false and 0) or 'unknown',
      idle_h = (type(lst) == 'number' and type(now) == 'number') and math.floor((now - lst) / 3600 + 0.5) or 'unknown',
   }
end

-- every inventory's restock directors: identity plus the pre-call scalar state (read-only)
local function _directors(with_state)
   local out = {}
   local inv_svc = stonehearth.inventory
   local invs = inv_svc and inv_svc._sv and inv_svc._sv.inventories
   if type(invs) ~= 'table' then return out end
   -- an unreadable clock only makes idle_h 'unknown'; identities are still taken
   local now = nil
   if with_state then pcall(function() now = stonehearth.calendar:get_elapsed_time() end) end
   for pid, inv in pairs(invs) do
      local dirs = type(inv) == 'table' and rawget(inv, '_restock_directors')
      if type(dirs) == 'table' then
         for kind, d in pairs(dirs) do
            out[tostring(pid) .. '/' .. tostring(kind)] = { ref = d, state = with_state and _director_state(d, now) or nil }
         end
      end
   end
   return out
end

local _reboot_shapes = {}
local function _note_reboot(slot, st)
   _c.reboots = _c.reboots + 1
   st = st or {}
   local kind = slot:gsub('^[^/]*/', '')
   local sig = string.format('%s rq=%s/%s cq=%s/%s failed=%s reconsidering=%s errands=%s storages=%s started=%s', kind,
      tostring(st.rq), tostring(st.rqh), tostring(st.cq), tostring(st.cqh), tostring(st.failed), tostring(st.reconsidering),
      tostring(st.errands), tostring(st.storages), tostring(st.started))
   _reboot_shapes[sig] = (_reboot_shapes[sig] or 0) + 1
   if _reboot_shapes[sig] == 1 and _c.reboot_rows < V288.MAX_REBOOT_ROWS then
      _c.reboot_rows = _c.reboot_rows + 1
      log:always('V288SHADOW REBOOT pre_call player/slot=%s restockable=%s high=%s reconsider=%s high_reconsider=%s failed_items=%s reconsidering=%s errands=%s storages=%s started=%s idle_h=%s',
         slot, tostring(st.rq), tostring(st.rqh), tostring(st.cq), tostring(st.cqh), tostring(st.failed),
         tostring(st.reconsidering), tostring(st.errands), tostring(st.storages), tostring(st.started), tostring(st.idle_h))
   end
end

local function _pack(...) return { n = select('#', ...), ... } end

local function _wrap_fn(key, fn, box)
   local s = _stats(key)
   local watchdog = box.watchdog
   return function(...)
      -- dispatch against the deadline (NonPersistentTimer:fire re-arms a repeating timer at now + duration)
      local now = _now
      if type(now) == 'number' and type(box.deadline) == 'number' then
         local late = now - box.deadline
         if late < 0 then
            -- fired before the modelled deadline (the owner reset or re-timed it): outside the lateness model
            s.early = s.early + 1
         else
            if late > s.late_max then s.late_max = late end
            s.late_sum = s.late_sum + late
            s.late_n = s.late_n + 1
         end
         if box.dur and box.dur > 0 then _note_phase(s, now % box.dur) end
         box.deadline = box.repeating and (now + box.dur) or nil
      end
      local before = nil
      if watchdog then
         local p0 = Clock.now_us()
         local okb, b = pcall(_directors, true)
         if okb then before = b else _c.probe_faults = _c.probe_faults + 1 end
         local p1 = Clock.now_us()
         if p0 and p1 then s.probe_us = s.probe_us + (p1 - p0) end
      end
      local t0 = Clock.now_us()
      -- the callback's results and errors are the timer's own; only the elapsed time is read around it
      local r = _pack(fn(...))
      local t1 = Clock.now_us()
      local us = (t0 and t1) and (t1 - t0) or nil
      if us then _book(key, us, s) end
      if before then
         local p2 = Clock.now_us()
         local ok = pcall(function()
            local rebooted = 0
            local after = _directors(false)
            for slot, old in pairs(before) do
               local cur = after[slot]
               if not (cur and rawequal(cur.ref, old.ref)) then rebooted = rebooted + 1; _note_reboot(slot, old.state) end
            end
            if us then
               if rebooted > 0 then
                  s.reboots = s.reboots + rebooted
                  s.reboot_us = s.reboot_us + us
                  if us > s.reboot_max_us then s.reboot_max_us = us end
               else
                  s.check_us = s.check_us + us
               end
            end
         end)
         if not ok then _c.probe_faults = _c.probe_faults + 1 end
         local p3 = Clock.now_us()
         if p2 and p3 then s.probe_us = s.probe_us + (p3 - p2) end
      end
      return unpack(r, 1, r.n)
   end
end

function V288.summary()
   local keys = {}
   for k in pairs(_fam) do keys[#keys + 1] = k end
   table.sort(keys, function(a, b) return _fam[a].max_us > _fam[b].max_us end)
   log:always('V288CENSUS SUMMARY epochs=%d long_epochs=%d max_epoch_us=%d families=%d wrapped=%d persistent=%d callbacks=%d clock_res_us=%s',
      _c.epochs, _c.long_epochs, _c.max_epoch_us, #keys, _c.wrapped, _c.persistent, _c.callbacks, tostring(Clock.resolution_us and Clock.resolution_us() or '?'))
   log:always('V288SHADOW SUMMARY max_step=%s max_buckets=%d reboots=%d probe_faults=%d rng=unobserved output=unobserved',
      tostring(_c.max_step), _c.max_buckets, _c.reboots, _c.probe_faults)
   for i = 1, math.min(#keys, 25) do
      local k, s = keys[i], _fam[keys[i]]
      log:always('V288CENSUS FAMILY %s callbacks=%d due=%d max_cohort_n=%d max_cohort_us=%d ge5=%d ge10=%d long_overlap=%d total_us=%d',
         k, s.callbacks, s.due, s.max_n, s.max_us, s.ge5, s.ge10, s.long_overlap, s.us)
      local sites = {}
      for site, n in pairs(s.sites) do sites[#sites + 1] = site .. '=' .. n end
      table.sort(sites)
      log:always('V288SHADOW FAMILY %s worst_epoch_n=%d worst_epoch_us=%d worst_epoch_now=%s timers=%d load_time=%d phases=%d%s late_max=%s late_mean=%s early=%d step_bound=%s reboots=%d reboot_us=%d reboot_max_us=%d check_us=%d probe_us=%d sites=[%s]',
         k, s.worst_n, s.worst_us, tostring(s.worst_now), s.timers, s.load_time, s.nphases, s.phases_overflow and '+' or '',
         tostring(s.late_max), s.late_n > 0 and string.format('%.3f', s.late_sum / s.late_n) or 'n/a', s.early, tostring(_c.max_step),
         s.reboots, s.reboot_us, s.reboot_max_us, s.check_us, s.probe_us, table.concat(sites, ','))
   end
end

function V288.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v288_census', false) ~= true then
      log:always('PATCH v288_census SKIPPED (default off)')
      return
   end
   local ok, err = pcall(function()
      assert(not MPGate.latched(), 'multiplayer latched')
      assert(Clock.certify(), 'host clock unavailable: ' .. tostring(Clock.reason and Clock.reason()))
      local cal = stonehearth.calendar
      assert(type(cal) == 'table' and type(cal._create_timer) == 'function', 'calendar service missing')
      assert(rawget(cal, '_create_timer') == nil, 'calendar instance already overrides _create_timer')
      local tt = cal._sv and cal._sv._time_tracker
      assert(type(tt) == 'table' and type(tt.set_now) == 'function' and rawget(tt, 'set_now') == nil, 'time tracker shape')
      local orig_create = cal._create_timer
      rawset(cal, '_create_timer', function(self, reason, duration, fn, repeating, persistent)
         if persistent or MPGate.latched() or (type(fn) ~= 'function') then
            if persistent then
               _c.persistent = _c.persistent + 1
               _persistent[tostring(reason)] = (_persistent[tostring(reason)] or 0) + 1
            end
            return orig_create(self, reason, duration, fn, repeating, persistent)
         end
         local secs = type(duration) == 'string' and self:parse_duration(duration) or duration
         local key = tostring(reason) .. '|' .. tostring(secs)
         local s = _stats(key)
         local box = { repeating = repeating and true or false, dur = type(secs) == 'number' and secs or nil,
                       watchdog = (reason == WATCHDOG) }
         local okp = pcall(function()
            local created = rawget(rawget(tt, '_sv'), '_now')
            if type(created) == 'number' and box.dur then box.deadline = created + box.dur end
            s.timers = s.timers + 1
            if not _first_epoch_seen then s.load_time = s.load_time + 1 end
            _note_site(s, _site())
         end)
         if not okp then _c.probe_faults = _c.probe_faults + 1 end
         _c.wrapped = _c.wrapped + 1
         return orig_create(self, reason, duration, _wrap_fn(key, fn, box), repeating, persistent)
      end)
      local orig_set_now = tt.set_now
      -- no pcall: an error inside set_now propagates exactly as stock (its epoch is then not closed)
      rawset(tt, 'set_now', function(self, now)
         local sv = rawget(self, '_sv')
         local prev = sv and rawget(sv, '_now')
         local b0 = sv and rawget(sv, '_last_bucket_processed')
         local t0 = Clock.now_us()
         _cur = {}
         _now = now
         _first_epoch_seen = true
         orig_set_now(self, now)
         local t1 = Clock.now_us()
         local cur = _cur
         _cur = nil
         _now = nil
         if type(prev) == 'number' and type(now) == 'number' and now - prev > _c.max_step then _c.max_step = now - prev end
         local b1 = sv and rawget(sv, '_last_bucket_processed')
         if type(b0) == 'number' and type(b1) == 'number' and b1 - b0 + 1 > _c.max_buckets then _c.max_buckets = b1 - b0 + 1 end
         if t0 and t1 then _close_epoch(cur, t1 - t0, now) end
      end)
      V288._reporter = radiant.set_realtime_interval('v288 census', 60000, V288.summary)
   end)
   log:always('PATCH v288_census %s', ok and 'INSTALLED (read-only: calendar timer callbacks timed per reason|duration, set_now epochs, G-1130 owner/deadline/epoch shadow; default off)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V288
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6c7c160e
