--[[
   V-699 read-only census (gate v699_census, default OFF; no product change, no receipt, never a speed claim).

   ACE WaterSignalService:_on_tick (water_signal_service.lua:264-479; V-617's pinned replica when v617_fix is on) gives
   every changed water that has a location a fresh chunk set from _get_chunks (:483-500): the whole X/Z bounds
   rectangle in 10x10 chunks, whatever the water's real shape and however few signals exist. It then visits every
   chunk of that set (:329-330), allocating an empty table through `pairs(bucket or {})` where no signal bucket exists,
   and walks every chunk of the previous set again in the departed-chunk branch (:352-362).

   Seam: no service, class or instance slot is touched. One listener on 'stonehearth:hydrology:tick' (the synchronous
   trigger whose other listener runs the service tick, ace_hydrology_service.lua:225) counts triggers; every
   `every`-th trigger it arms a sample (the identity of every _water_chunks entry) and harvests it at the next
   trigger. On either side of the service's listener exactly one service tick lies between arm and harvest; the census
   checks that through _current_tick and books any other step as skew, never as data. For each water whose set was
   replaced (or dropped) in that tick it reads the live tables:
     k        chunks in the new set (the full bounds rectangle);
     s / se   chunks of the set with a non-empty signal bucket / with a present but empty bucket;
     alloc    chunks with no bucket (the `or {}` allocation); empty = k - s visits that find no signal;
     entries  bucket members visited (ew: those whose record has a region and monitors water);
     kold, dep, dep_alloc   previous set size, chunks the water left, left chunks without a bucket;
   and, for at most replay_max waters per sample inside a wall budget, times
     build    the pinned original _get_chunks on the water's current region, kept only when its key set equals the
              live set (parity);
     sweep    the stock-shaped visit loop over the live set (`pairs(self._signals_by_chunk[chunk_id] or {})`, no
              signal body);
     depart   the stock-shaped departed loop over the previous set;
     xlate    the region translate (context only: a sparse join still needs the region).
   Change frequency is replaced sets per processed sample. The level event, intersections, callbacks, next-tick
   callbacks, resets and the change-listener pass run untouched, are never paused or skipped, and no previous signal
   set is reused. Census wall is booked separately (census_us).

   Admission (fail-closed, SKIPPED with the reason): ACE 0.9.6.22; _get_chunks, _update_signal_region,
   unregister_water_signal, initialize and set_update_frequency at their pinned spans and body hashes; _on_tick the ACE
   body or V-617's pinned replica; no V-408 census. Attach (world-ready, or the cell's begin): the same slot
   identities, a live service without instance overrides of _on_tick/_get_chunks and with plain tables. Every arm and
   harvest re-checks the slot identities; drift detaches. Bounded: ring rows, top rows, waters per arm, counted keys and
   replays per sample.
]]

local V699 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v699'))
local _installed = false

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local SERVICE = 'stonehearth_ace.services.server.water_signal.water_signal_service'
local WSF = 'stonehearth_ace/services/server/water_signal/water_signal_service.lua'
local PINS = {
   _get_chunks = { WSF, 483, 500, '395c769b:977' },
   _update_signal_region = { WSF, 138, 167, '9dadff87:1066' },
   unregister_water_signal = { WSF, 174, 193, '1bd90896:670' },
   initialize = { WSF, 19, 40, 'f9683659:1024' },
   set_update_frequency = { WSF, 67, 71, '3c3a90d3:306' },
}
-- Both assign a fresh _get_chunks result to _water_chunks[id] for every processed water with a location.
local TICKS = {
   { WSF, 264, 479, '900c2ebf:8198' },
   { 'aoc/patches/v617_departed.lua', 122, 363, 'c7a4e2c9:9726' },
}
local TICK_OWNERS = { 'ace', 'v617' }
V699.PINS, V699.TICKS = PINS, TICKS

-- Bounds (the offline test lowers some of them).
local LIM = { every = 64, ring = 256, top = 16, waters_max = 20000, count_max = 2000000, replay_max = 4,
              replay_k_max = 200000, replay_budget_us = 20000, err_detach = 3 }
V699.LIMITS = LIM
local K_BUCKETS = { 9, 36, 144, 576, 2304, 9216 }   -- upper bounds of k; one more open bucket

local KEYS = { 'triggers', 'tick_gaps', 'arms', 'overflow', 'skew', 'gated', 'processed', 'dropped', 'drift', 'err',
               'waters_seen', 'rebuilt', 'appeared', 'departed', 'rebuilt_max', 'k_sum', 'k_max', 's_sum', 'se_sum',
               'alloc_sum', 'empty_sum', 'entries_sum', 'ew_sum', 'kold_sum', 'dep_sum', 'dep_alloc_sum',
               'k_unmeasured', 'count_cut', 'replays', 'parity_bad', 'replay_skipped_k', 'replay_budget_cut',
               'replay_no_region', 'replay_err', 'build_us_sum', 'build_us_max', 'build_k_sum', 'sweep_us_sum',
               'sweep_us_max', 'sweep_k_sum', 'dep_us_sum', 'dep_k_sum', 'xlate_us_sum', 'census_us_sum',
               'census_us_max' }
V699.KEYS = KEYS
local function _new_book()
   local t = {}
   for _, k in ipairs(KEYS) do t[k] = 0 end
   return t
end
local _c = _new_book()    -- natural samples (the hydrology trigger)
local _cc = _new_book()   -- cell brackets (v699_cell)
V699.counters, V699.cell_counters = _c, _cc
local _hist, _chist = {}, {}
for i = 1, #K_BUCKETS + 1 do _hist[i] = 0; _chist[i] = 0 end
local _rows, _top = {}, {}
local _rowseq = 0

-- C class, slots (name -> pinned function), gc, owner, svc, listener, every, since, last_ct, ok
local S = { every = LIM.every, since = 0 }
local _nat = { pre = {}, armed = false }

function V699.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V699.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end

local _clock = nil
local function _bind_clock()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      _clock = function() return h:get_realtime_us() end
      return true
   end
   return false
end

local function _clear(st)
   local pre = st.pre
   for id in pairs(pre) do pre[id] = nil end
   st.armed = false
   st.svc = nil
end

-- nil, or the name of the first slot that is no longer the pinned identity
local function _drifted(svc)
   local C = S.C
   for name, fn in pairs(S.slots) do
      if rawget(C, name) ~= fn then return name end
   end
   if rawget(svc, '_on_tick') ~= nil or rawget(svc, '_get_chunks') ~= nil then return 'instance override' end
   return nil
end

local function _detach(reason)
   local l = S.listener
   S.listener = nil
   if _nat.armed then _c.dropped = _c.dropped + 1 end
   _clear(_nat)
   if l then pcall(function() l:destroy() end) end
   log:always('V699 DETACHED (%s)', tostring(reason))
end
V699._detach = _detach

local function _bucket(k)
   for i, b in ipairs(K_BUCKETS) do
      if k <= b then return i end
   end
   return #K_BUCKETS + 1
end

local function _push(row, cell)
   _rowseq = _rowseq + 1
   row.seq = _rowseq
   row.cell = cell and 1 or 0
   if #_rows >= LIM.ring then table.remove(_rows, 1) end
   _rows[#_rows + 1] = row
   if not cell and row.k ~= nil then
      local n = #_top
      if n < LIM.top or row.k > _top[n].k then
         local at = n + 1
         for i = 1, n do
            if row.k > _top[i].k then at = i; break end
         end
         table.insert(_top, at, row)
         while #_top > LIM.top do table.remove(_top) end
      end
   end
end

local function _arm(svc, st, book)
   local t0 = _clock()
   local pre = st.pre
   local n = 0
   for id, t in pairs(svc._water_chunks) do
      n = n + 1
      if n > LIM.waters_max then
         _clear(st)
         book.overflow = book.overflow + 1
         return false
      end
      pre[id] = t
   end
   st.ct, st.svc, st.armed = svc._current_tick, svc, true
   book.arms = book.arms + 1
   book.waters_seen = book.waters_seen + n
   local us = _clock() - t0
   book.census_us_sum = book.census_us_sum + us
   if us > book.census_us_max then book.census_us_max = us end
   return true
end

-- k/s/alloc over the new set, kold/dep over the previous one; budget.left caps the keys counted per sample
local function _measure(e, idx, sigs, budget)
   local new, old = e.new, e.old
   if new ~= nil then
      local k, s, se, alloc, entries, ew = 0, 0, 0, 0, 0, 0
      for chunk_id in pairs(new) do
         k = k + 1
         local b = idx[chunk_id]
         if b == nil then
            alloc = alloc + 1
         elseif next(b) == nil then
            se = se + 1
         else
            s = s + 1
            for id in pairs(b) do
               entries = entries + 1
               local sig = sigs[id]
               if sig and sig.region and sig.monitors_water then ew = ew + 1 end
            end
         end
      end
      e.k, e.s, e.se, e.alloc, e.empty, e.entries, e.ew = k, s, se, alloc, k - s, entries, ew
      budget.left = budget.left - k
   end
   if old ~= nil then
      local kold, dep, dep_alloc = 0, 0, 0
      for chunk_id in pairs(old) do
         kold = kold + 1
         if not (new and new[chunk_id]) then
            dep = dep + 1
            if idx[chunk_id] == nil then dep_alloc = dep_alloc + 1 end
         end
      end
      e.kold, e.dep, e.dep_alloc = kold, dep, dep_alloc
      budget.left = budget.left - kold
   end
end

-- Timed replays for one water; tables are read, nothing is written to the service.
local function _replay(svc, e)
   local new, old = e.new, e.old
   if new ~= nil then
      local ent = radiant.entities.get_entity(e.id)
      local w = ent and ent:is_valid() and ent:get_component('stonehearth:water')
      local loc = w and w:get_location()
      if loc then
         local t0 = _clock()
         local region = w:get_region():get():translated(loc)
         local t1 = _clock()
         local r = S.gc(svc, region)
         local t2 = _clock()
         e.xlate_us, e.build_us = t1 - t0, t2 - t1
         local n, same = 0, true
         for chunk_id in pairs(r) do
            n = n + 1
            if not new[chunk_id] then same = false end
         end
         e.parity = (same and n == e.k) and 1 or 0
      else
         e.no_region = true
      end
      -- water_signal_service.lua:329-330 without the per-signal body
      local t0 = _clock()
      for chunk_id, _ in pairs(new) do
         for id, _ in pairs(svc._signals_by_chunk[chunk_id] or {}) do
         end
      end
      e.sweep_us = _clock() - t0
   end
   if old ~= nil then
      -- water_signal_service.lua:352-362 without the per-signal body
      local new_chunks = new or {}
      local t0 = _clock()
      for chunk_id, _ in pairs(old) do
         if not new_chunks[chunk_id] then
            for id, _ in pairs(svc._signals_by_chunk[chunk_id] or {}) do
            end
         end
      end
      e.dep_us = _clock() - t0
   end
end

local function _size(e) return math.max(e.k or 0, e.kold or 0) end

local function _book(book, hist, e, cell)
   if e.new ~= nil then
      book.rebuilt = book.rebuilt + 1
      if e.old == nil then book.appeared = book.appeared + 1 end
   else
      book.departed = book.departed + 1
   end
   if e.k ~= nil then
      book.k_sum = book.k_sum + e.k
      if e.k > book.k_max then book.k_max = e.k end
      book.s_sum = book.s_sum + e.s
      book.se_sum = book.se_sum + e.se
      book.alloc_sum = book.alloc_sum + e.alloc
      book.empty_sum = book.empty_sum + e.empty
      book.entries_sum = book.entries_sum + e.entries
      book.ew_sum = book.ew_sum + e.ew
      local bi = _bucket(e.k)
      hist[bi] = hist[bi] + 1
   elseif e.new ~= nil then
      book.k_unmeasured = book.k_unmeasured + 1
   end
   if e.kold ~= nil then
      book.kold_sum = book.kold_sum + e.kold
      book.dep_sum = book.dep_sum + e.dep
      book.dep_alloc_sum = book.dep_alloc_sum + e.dep_alloc
   end
   if e.build_us ~= nil then
      if e.parity == 1 then
         book.replays = book.replays + 1
         book.build_us_sum = book.build_us_sum + e.build_us
         if e.build_us > book.build_us_max then book.build_us_max = e.build_us end
         book.build_k_sum = book.build_k_sum + e.k
      else
         book.parity_bad = book.parity_bad + 1
      end
      book.xlate_us_sum = book.xlate_us_sum + e.xlate_us
   end
   if e.no_region then book.replay_no_region = book.replay_no_region + 1 end
   if e.sweep_us ~= nil and e.k ~= nil then
      book.sweep_us_sum = book.sweep_us_sum + e.sweep_us
      if e.sweep_us > book.sweep_us_max then book.sweep_us_max = e.sweep_us end
      book.sweep_k_sum = book.sweep_k_sum + e.k
   end
   if e.dep_us ~= nil and e.kold ~= nil then
      book.dep_us_sum = book.dep_us_sum + e.dep_us
      book.dep_k_sum = book.dep_k_sum + e.kold
   end
   local kind = (e.new == nil and 'departed') or (e.old == nil and 'appeared') or 'rebuilt'
   local row = { water = tostring(e.id), kind = kind, k = e.k, s = e.s, se = e.se, alloc = e.alloc, empty = e.empty,
                 entries = e.entries, ew = e.ew, kold = e.kold, dep = e.dep, dep_alloc = e.dep_alloc,
                 build_us = e.build_us, sweep_us = e.sweep_us, dep_us = e.dep_us, xlate_us = e.xlate_us,
                 parity = e.parity or -1, sample = book.processed }
   _push(row, cell)
   return row
end

-- One harvest: the service tick between arm and this call must be exactly one processed tick.
local function _harvest(svc, st, book, hist, cell)
   local t0 = _clock()
   local out, rows = { outcome = 'unarmed', rebuilt = 0, departed = 0 }, {}
   if not st.armed or not rawequal(st.svc, svc) then
      _clear(st)
      return out, rows
   end
   local step = (svc._current_tick - st.ct) % svc._update_tick_mod
   if step ~= 1 then
      book.skew = book.skew + 1
      out.outcome, out.step = 'skew', step
      _clear(st)
      return out, rows
   end
   if svc._current_tick % svc._update_frequency ~= 0 then
      book.gated = book.gated + 1
      out.outcome = 'gated'
      _clear(st)
      return out, rows
   end
   book.processed = book.processed + 1
   out.outcome = 'processed'
   local wc, idx, sigs, pre = svc._water_chunks, svc._signals_by_chunk, svc._signals, st.pre
   local list = {}
   for id, t in pairs(wc) do
      local old = pre[id]
      if not rawequal(old, t) then list[#list + 1] = { id = id, new = t, old = old } end
   end
   for id, old in pairs(pre) do
      if wc[id] == nil then list[#list + 1] = { id = id, old = old } end
   end
   _clear(st)
   local budget = { left = LIM.count_max }
   local cut = false
   for _, e in ipairs(list) do
      if budget.left > 0 then
         _measure(e, idx, sigs, budget)
      else
         cut = true
      end
   end
   if cut then book.count_cut = book.count_cut + 1 end
   -- replays: the largest measured sets first, inside the per-sample wall budget
   local cand = {}
   for _, e in ipairs(list) do
      if e.k ~= nil or e.kold ~= nil then cand[#cand + 1] = e end
   end
   table.sort(cand, function(a, b)
      local sa, sb = _size(a), _size(b)
      if sa ~= sb then return sa > sb end
      return tostring(a.id) < tostring(b.id)
   end)
   local spent, done = 0, 0
   for _, e in ipairs(cand) do
      if done >= LIM.replay_max then break end
      if spent >= LIM.replay_budget_us then
         book.replay_budget_cut = book.replay_budget_cut + 1
         break
      end
      if _size(e) > LIM.replay_k_max then
         book.replay_skipped_k = book.replay_skipped_k + 1
      else
         local r0 = _clock()
         local ok = pcall(_replay, svc, e)
         spent = spent + (_clock() - r0)
         done = done + 1
         if not ok then
            book.replay_err = book.replay_err + 1
            e.build_us, e.sweep_us, e.dep_us, e.xlate_us, e.parity, e.no_region = nil, nil, nil, nil, nil, nil
         end
      end
   end
   local rebuilt = 0
   for _, e in ipairs(list) do
      rows[#rows + 1] = _book(book, hist, e, cell)
      if e.new ~= nil then rebuilt = rebuilt + 1 else out.departed = out.departed + 1 end
   end
   out.rebuilt = rebuilt
   if rebuilt > book.rebuilt_max then book.rebuilt_max = rebuilt end
   local us = (_clock() - t0) - spent
   book.census_us_sum = book.census_us_sum + us
   if us > book.census_us_max then book.census_us_max = us end
   return out, rows
end
V699._harvest = _harvest

local function _trigger()
   _c.triggers = _c.triggers + 1
   local svc = S.svc
   local ct, mod = svc._current_tick, svc._update_tick_mod
   if S.last_ct ~= nil and (ct - S.last_ct) % mod ~= 1 then _c.tick_gaps = _c.tick_gaps + 1 end
   S.last_ct = ct
   if _nat.armed then
      local d = _drifted(svc)
      if d then
         _c.drift = _c.drift + 1
         _detach('drift: ' .. d)
         return
      end
      _harvest(svc, _nat, _c, _hist, false)
      return
   end
   S.since = S.since + 1
   -- arm only where the next service tick processes: with water_signal_update_frequency 10 (bugfixes.lua) and an even
   -- `every`, the harvest tick otherwise never lands on a processing tick and every sample books as gated
   if S.since >= S.every and (ct + 1) % svc._update_frequency == 0 then
      S.since = 0
      local d = _drifted(svc)
      if d then
         _c.drift = _c.drift + 1
         _detach('drift: ' .. d)
         return
      end
      _arm(svc, _nat, _c)
   end
end

local function _on_trigger()
   if not S.listener then return end
   local ok, err = pcall(_trigger)
   if not ok then
      _c.err = _c.err + 1
      if _nat.armed then _c.dropped = _c.dropped + 1 end
      _clear(_nat)
      if _c.err == 1 then
         log:always('V699 census error (counted; the service tick is not affected): %s', tostring(err))
      end
      if _c.err >= LIM.err_detach and S.listener then _detach('errors') end
   end
end

local function _check_live(svc)
   assert(type(svc) == 'table', 'live water_signal service missing')
   assert(rawget(svc, '_on_tick') == nil and rawget(svc, '_get_chunks') == nil,
      'live water_signal service overrides _on_tick/_get_chunks')
   assert(svc._on_tick == S.slots._on_tick and svc._get_chunks == S.gc,
      'live water_signal service does not resolve the pinned class slots')
   for _, f in ipairs({ '_water_chunks', '_signals_by_chunk', '_signals' }) do
      local t = rawget(svc, f)
      assert(type(t) == 'table' and getmetatable(t) == nil, f .. ' is not a plain table')
   end
   assert(type(svc._current_tick) == 'number' and type(svc._update_frequency) == 'number'
      and type(svc._update_tick_mod) == 'number' and svc._update_tick_mod > 0, 'tick fields missing')
end

local function _attach()
   local d = _drifted({})
   assert(d == nil, 'class slot drifted since install: ' .. tostring(d))
   local ace = rawget(_G, 'stonehearth_ace')
   local svc = ace and rawget(ace, 'water_signal')
   _check_live(svc)
   local sh = rawget(_G, 'stonehearth')
   local hyd = sh and sh.hydrology
   assert(type(hyd) == 'table', 'hydrology service missing')
   S.svc, S.since, S.last_ct = svc, 0, nil
   S.listener = radiant.events.listen(hyd, 'stonehearth:hydrology:tick', function()
      _on_trigger()
   end)
end

function V699.attach()
   if S.listener then return true end
   if not S.ok then return false, 'census not installed' end
   local ok, err = pcall(_attach)
   log:always('V699 %s', ok and string.format('ATTACHED (hydrology tick listener; tick owner %s; every %d ticks)', S.owner, S.every)
      or ('ATTACH SKIPPED err=' .. tostring(err)))
   return ok, err
end

-- deps = { service_class, version }
function V699.arm(deps)
   local C = deps.service_class
   assert(require('lib.ace_version').known(deps.version, 'v699_census'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
   assert(type(C) == 'table', 'WaterSignalService class missing')
   assert(rawget(C, '_sperf_v408') == nil, 'V-408 census present on the signal service')
   local slots = {}
   for name, p in pairs(PINS) do
      local fn = rawget(C, name)
      local ok, why = _matches(fn, p)
      assert(ok, name .. ' drifted: ' .. tostring(why))
      slots[name] = fn
   end
   local tick = rawget(C, '_on_tick')
   local owner = nil
   for i, p in ipairs(TICKS) do
      if _matches(tick, p) then owner = TICK_OWNERS[i] end
   end
   assert(owner, '_on_tick is neither the ACE body nor the V-617 replica')
   slots._on_tick = tick
   assert(_bind_clock(), '_host:get_realtime_us missing')
   local every = math.floor(tonumber(radiant.util.get_config('v699_census_every', LIM.every)) or LIM.every)
   S.C, S.slots, S.gc, S.owner = C, slots, slots._get_chunks, owner
   S.every = math.max(2, math.min(1000000, every))
   S.ok = true
   return owner
end

-- cell surface: the same arm/harvest on a separate state and book
function V699.cell_arm(svc)
   assert(S.ok and S.listener ~= nil, 'census not live')
   assert(rawequal(svc, S.svc), 'not the attached service')
   local d = _drifted(svc)
   if d then
      _cc.drift = _cc.drift + 1
      _detach('drift: ' .. d)
      error('drift: ' .. d, 0)
   end
   local st = { pre = {}, armed = false }
   _arm(svc, st, _cc)
   return st
end

function V699.cell_harvest(svc, st)
   local d = _drifted(svc)
   if d then
      _cc.drift = _cc.drift + 1
      _detach('drift: ' .. d)
      _clear(st)
      return { outcome = 'drift', rebuilt = 0, departed = 0 }, {}
   end
   return _harvest(svc, st, _cc, _chist, true)
end

local function _copy(t)
   local c = {}
   for k, v in pairs(t) do c[k] = v end
   return c
end
local function _copy_row(r) return _copy(r) end

function V699.installed() return S.ok == true end
function V699.live() return S.listener ~= nil end
function V699.owner() return S.owner end
function V699.every() return S.every end
function V699.pending() return _nat.armed and 1 or 0 end
function V699.rowseq() return _rowseq end
function V699.snapshot() return _copy(_c) end
function V699.snapshot_cell() return _copy(_cc) end
function V699.hist() return _copy(_hist), _copy(_chist) end

function V699.rows_since(seq, cell_filter)
   local out = {}
   for _, r in ipairs(_rows) do
      if r.seq > (seq or 0) and (cell_filter == nil or r.cell == cell_filter) then out[#out + 1] = _copy_row(r) end
   end
   return out
end

function V699.top(n)
   local out = {}
   for i = 1, math.min(n or LIM.top, #_top) do out[i] = _copy_row(_top[i]) end
   return out
end

function V699.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v699_census', false) ~= true then
      log:always('PATCH v699_census SKIPPED (default off; census only)')
      return
   end
   local owner = nil
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      owner = V699.arm({ service_class = radiant.mods.require(SERVICE), version = info and tostring(info.version) })
   end)
   log:always('PATCH v699_census %s', ok and string.format('INSTALLED (read-only: changed-water chunk sets k/s/empty visits, change rate, replayed chunk-build and visit wall; tick owner %s; every %d hydrology ticks; attaches at world-ready)', tostring(owner), S.every)
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v699', _c) end)
   local function attach_once() V699.attach() end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', attach_once)
   radiant.events.listen_once(radiant, 'radiant:new_game', attach_once)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', attach_once)
end

return V699
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0f056e89
