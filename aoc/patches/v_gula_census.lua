--[[
   Yellow-census pack, 2026-08-21: read-only counters for yellow
   findings whose next verdict requires a measured census. Sections
   gate independently; nothing changes behavior.

   v320_census  ItemSearch add_found_cb replay (item_search.lua:58):
                restarts vs replay-joins via stock's own :62 branch
                (next(_found_cbs)); replay pool size is an UPPER bound
                on native get_entity replays (early-accept break :73).
   v345_census  ACE limited-all-filter distribution via
                get_limited_all_filter (:442-447): instances per exact
                filter_list-URI, array length, identity set, post-init
                length drift at FINAL.
   v244_census  Food-decay stage reapply (food_decay_service.lua
                _on_decay :125 sweep): increment calls, sampled
                description-idempotens (same text before/after =>
                reapply candidate) and sampled wall.
   v242_census  Happiness thought_value_changed producer
                (_compile_time_average_thoughts :1026) trigger count +
                runtime listener census for the exact event name via a
                radiant.events.listen wrap (bounded to that name).
]]

local VGUL = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('vgul'))

local _installed = false
local _c = {
   -- v320
   is_searches = 0, is_subs = 0, is_multi_subs = 0, is_replayed_ids = 0,
   -- v345
   sa_gets = 0, sa_instances = 0, sa_drift = 0,
   -- v244
   fd_sweeps = 0, fd_increments = 0, fd_samples = 0, fd_same_desc = 0,
   fd_wall_us = 0,
   -- v242
   ha_triggers = 0, ha_listens = 0,
}
VGUL.counters = _c

local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local picked = SP.pick_clock()
   local now = nil
   if type(picked) == 'table' and type(picked.now) == 'function' then
      now = picked.now
   elseif type(picked) == 'function' then
      now = picked
   end
   if now then
      _clock = function() return now() * 1000000 end
   end
end)

local function _install_v320()
   local IS = radiant.mods.require('stonehearth.components.item_finder.item_search')
   assert(type(IS) == 'table', 'ItemSearch saknas')
   local fn = IS.add_found_cb
   assert(type(fn) == 'function', 'add_found_cb saknas')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('item_search', 1, true) and d.linedefined == 58,
      'add_found_cb okand kropp: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   assert(rawget(IS, '_sperf_vgul') == nil, 'already censused')
   IS._sperf_vgul = true

   -- G-corrected census (Verified 2026-08-23 note): the old form kept a
   -- probe-owned per-instance counter that never decremented, so a LATER
   -- first subscriber counted stale _found_items that stock was about to
   -- reset. The exact replay condition is stock's own branch at :62:
   -- next(self._found_cbs) == nil at entry -> _start_item_finder resets
   -- _found_items (:149) -> replay is zero (a restart). No instance
   -- field -> nothing to decrement or tear down.
   --
   -- Full-spec upgrade: the contract also asks for EXACT get_entity
   -- count, callback acceptance and replay wall time. Those live
   -- inside the :69-75 loop, so the replay branch runs a line-locked
   -- counting replica of :58-78 (verified against the live body at
   -- install; any drift falls back to the outer-count wrap).
   local old = IS.add_found_cb
   local d58 = debug.getinfo(old, 'S')
   local exact_body = d58.linedefined == 58 and d58.lastlinedefined == 78
      and d58.short_src:find('item_search', 1, true) ~= nil
   -- Search age at replay (contract's last field): birth stamped at
   -- each restart, weak-keyed so instances release freely.
   local _birth = setmetatable({}, { __mode = 'k' })
   IS.add_found_cb = function(self, found_cb, ...)
      _c.is_subs = _c.is_subs + 1
      if next(self._found_cbs) == nil then
         _c.is_searches = _c.is_searches + 1
         if _clock then _birth[self] = _clock() end
         return old(self, found_cb, ...)
      end
      if _clock and _birth[self] then
         _c.is_replay_age_us = (_c.is_replay_age_us or 0) + (_clock() - _birth[self])
      end
      _c.is_multi_subs = _c.is_multi_subs + 1
      if not exact_body then
         -- Drifted body: outer counts only, stock runs untouched.
         pcall(function()
            local n = 0
            for _ in pairs(self._found_items or {}) do n = n + 1 end
            _c.is_replayed_ids = _c.is_replayed_ids + n
         end)
         return old(self, found_cb, ...)
      end
      -- Counting replica of the replay branch (:59,:66-77); the
      -- restart branch (:62-64) is unreachable here since
      -- next(_found_cbs) ~= nil.
      local t0 = _clock and _clock() or nil
      pcall(function()
         local n = 0
         for _ in pairs(self._found_items) do n = n + 1 end
         _c.is_replayed_ids = _c.is_replayed_ids + n
      end)
      self._log:info('adding found cb')
      self._found_cbs[found_cb] = found_cb
      self._already_found[found_cb] = nil
      for item_id in pairs(self._found_items) do
         _c.is_replay_gets = (_c.is_replay_gets or 0) + 1
         local item = radiant.entities.get_entity(item_id)
         if item == nil or (item.is_valid and not item:is_valid()) then
            _c.is_replay_invalid = (_c.is_replay_invalid or 0) + 1
         end
         if self:_call_found_cb(found_cb, item) ~= false then
            self._already_found[found_cb] = true
            _c.is_replay_accepts = (_c.is_replay_accepts or 0) + 1
            break
         end
      end
      if t0 then
         _c.is_replay_us = (_c.is_replay_us or 0) + (_clock() - t0)
      end
      return self
   end
end

local _sa_seen = setmetatable({}, { __mode = 'k' })   -- comp -> {uri,len,arr}
local _sa_by_uri = {}
local function _install_v345()
   local ST = radiant.mods.require('stonehearth.components.storage.storage_component')
   assert(type(ST) == 'table', 'StorageComponent saknas')
   local fn = ST.get_limited_all_filter
   assert(type(fn) == 'function', 'get_limited_all_filter saknas (ACE-yta)')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('ace_storage_component', 1, true),
      'get_limited_all_filter ar inte ACE:s: ' .. tostring(d.short_src))
   assert(rawget(ST, '_sperf_vgul345') == nil, 'already censused')
   ST._sperf_vgul345 = true

   -- G-414 sharpening (V-345 next verdict): each per-URI cohort also
   -- gets a CONTENT DIGEST of its first instance's array; later
   -- instances in the same cohort classify as exact-duplicate or
   -- mismatch. Every later get on a seen instance compares the current
   -- length against the recorded one -- a drift is a WRITE after init
   -- (the contract's mutation question).
   local function _arr_digest(arr)
      if type(arr) ~= 'table' then return 'notable' end
      local parts = {}
      for i = 1, #arr do
         parts[#parts + 1] = tostring(arr[i])
      end
      return table.concat(parts, '\31')
   end
   local old = ST.get_limited_all_filter
   ST.get_limited_all_filter = function(self, ...)
      _c.sa_gets = _c.sa_gets + 1
      pcall(function()
         local rec = _sa_seen[self]
         if rec == nil then
            local arr = self._limited_all_filter
            local uri = tostring(self._sv and self._sv.filter_list or '?')
            local len = type(arr) == 'table' and #arr or -1
            rec = { uri = uri, len = len, arr = arr }
            _sa_seen[self] = rec
            _c.sa_instances = _c.sa_instances + 1
            local e = _sa_by_uri[uri]
            if e == nil then
               e = { n = 0, len = len, digest = _arr_digest(arr) }
               _sa_by_uri[uri] = e
            else
               if _arr_digest(arr) == e.digest then
                  _c.sa_dup_exact = (_c.sa_dup_exact or 0) + 1
               else
                  _c.sa_dup_mismatch = (_c.sa_dup_mismatch or 0) + 1
               end
            end
            e.n = e.n + 1
         else
            local arr = self._limited_all_filter
            local len = type(arr) == 'table' and #arr or -1
            if len ~= rec.len or arr ~= rec.arr then
               _c.sa_mutations = (_c.sa_mutations or 0) + 1
               rec.len = len
               rec.arr = arr
            end
         end
      end)
      return old(self, ...)
   end
end

local function _install_v244()
   local FD = (rawget(_G, 'stonehearth_ace') and stonehearth_ace.food_decay)
      or (rawget(_G, 'stonehearth') and stonehearth.food_decay)
   assert(type(FD) == 'table', 'food_decay-tjansten saknas (varken ace- eller stock-global)')
   assert(type(FD._on_decay) == 'function' and type(FD.increment_decay) == 'function',
      'food_decay-form driftad')
   assert(rawget(FD, '_sperf_vgul') == nil, 'already censused')
   FD._sperf_vgul = true

   local old_sweep = FD._on_decay
   FD._on_decay = function(self, ...)
      _c.fd_sweeps = _c.fd_sweeps + 1
      return old_sweep(self, ...)
   end
   local old_inc = FD.increment_decay
   FD.increment_decay = function(self, decay_data, ...)
      _c.fd_increments = _c.fd_increments + 1
      if _c.fd_increments % 8 == 0 then
         local before = nil
         pcall(function()
            local e = decay_data and decay_data.entity
            local ui = e and e:is_valid() and e:get_component('stonehearth:unit_info')
            before = ui and ui:get_description() or nil
         end)
         local t0 = _clock and _clock() or 0
         local r = { old_inc(self, decay_data, ...) }
         if _clock then _c.fd_wall_us = _c.fd_wall_us + (_clock() - t0) end
         _c.fd_samples = _c.fd_samples + 1
         pcall(function()
            local e = decay_data and decay_data.entity
            local ui = e and e:is_valid() and e:get_component('stonehearth:unit_info')
            local after = ui and ui:get_description() or nil
            if before ~= nil and before == after then
               _c.fd_same_desc = _c.fd_same_desc + 1
            end
         end)
         return unpack(r)
      end
      return old_inc(self, decay_data, ...)
   end
end

local function _install_v242()
   local HC = radiant.mods.require('stonehearth.components.happiness.happiness_component')
   assert(type(HC) == 'table', 'HappinessComponent saknas')
   local fn = HC._compile_time_average_thoughts
   assert(type(fn) == 'function', '_compile_time_average_thoughts saknas')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('happiness_component', 1, true) and d.linedefined == 1026,
      'producenten okand kropp: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   assert(rawget(HC, '_sperf_vgul') == nil, 'already censused')
   HC._sperf_vgul = true

   local old = HC._compile_time_average_thoughts
   HC._compile_time_average_thoughts = function(self, ...)
      _c.ha_triggers = _c.ha_triggers + 1
      return old(self, ...)
   end
   -- Runtime listener census for the exact event name. G-408 coverage
   -- contract: BOTH listen and listen_once are wrapped, the known
   -- blind spot (consumers registered BEFORE this install; the C++
   -- manager cannot be enumerated) is stated in the log line, and a
   -- synthetic positive consumer proves the census CAN count -- a
   -- zero thereafter is a real absence on the covered window, not a
   -- dead detector (54-regeln).
   local EV = 'stonehearth:happiness:thought_value_changed'
   assert(rawget(radiant.events, '_sperf_vgul242') == nil, 'listen already wrapped')
   radiant.events._sperf_vgul242 = true
   local old_listen = radiant.events.listen
   radiant.events.listen = function(obj, event, ...)
      if event == EV then
         _c.ha_listens = _c.ha_listens + 1
      end
      return old_listen(obj, event, ...)
   end
   local old_listen_once = radiant.events.listen_once
   radiant.events.listen_once = function(obj, event, ...)
      if event == EV then
         _c.ha_listens_once = (_c.ha_listens_once or 0) + 1
      end
      return old_listen_once(obj, event, ...)
   end
   -- Synthetic positive consumer (must-alarm control): register one
   -- real listener through each wrapped path and require both to be
   -- counted, then tear them down so the live census stays clean.
   local before_l, before_o = _c.ha_listens, (_c.ha_listens_once or 0)
   local probe_obj = {}
   local h1 = radiant.events.listen(probe_obj, EV, function() end)
   local h2 = radiant.events.listen_once(probe_obj, EV, function() end)
   local selftest_ok = (_c.ha_listens == before_l + 1)
      and ((_c.ha_listens_once or 0) == before_o + 1)
   pcall(function() h1:destroy() end)
   pcall(function() h2:destroy() end)
   _c.ha_listens = before_l
   _c.ha_listens_once = before_o
   _c.ha_selftest = selftest_ok and 1 or 0
   assert(selftest_ok, 'v242-selftest: syntetisk consumer raknades inte (dod detektor)')
end

-- V-242 dispatch cell (gate v242_cell): a REAL synthetic event through
-- the live radiant.events path with exact callback/payload/order
-- assertions, plus the future-gate contract: any skip-gate built on
-- this census must go STOCK on early bootstrap or an unknown modstack.
-- The verdict function is pinned here so the future gate has exactly
-- one auditable decision point.
function VGUL._v242_gate_verdict(census_armed, listens, foreign_wrap)
   -- 'skip' is allowed ONLY with an armed census, zero observed
   -- listeners and a clean wrap chain; everything else is stock.
   if census_armed and listens == 0 and not foreign_wrap then
      return 'skip'
   end
   return 'stock'
end

local function _run_v242_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local EV = 'stonehearth:happiness:thought_value_changed'
   local sentinel = {}
   local calls = {}
   local payload = { entity = sentinel, value = 42 }
   local h1 = radiant.events.listen(radiant, EV, function(e)
      calls[#calls + 1] = { who = 'a', e = e }
   end)
   local h2 = radiant.events.listen(radiant, EV, function(e)
      calls[#calls + 1] = { who = 'b', e = e }
   end)
   local h3 = radiant.events.listen_once(radiant, EV, function(e)
      calls[#calls + 1] = { who = 'once', e = e }
   end)
   -- The C++ event manager delivers ASYNCHRONOUSLY with MULTI-loop
   -- latency (mega-B: 3 callbacks landed by loop 2) -- each stage
   -- polls its expected count over bounded game loops.
   local function await(cond, maxLoops, thenFn)
      local n = 0
      local function tick()
         n = n + 1
         if cond() or n >= maxLoops then
            thenFn(cond())
         else
            radiant.on_game_loop_once('v242 await', tick)
         end
      end
      radiant.on_game_loop_once('v242 await', tick)
   end
   radiant.events.trigger(radiant, EV, payload)
   -- Early-boot delivery took >12 loops in mega-C; bound generously.
   await(function() return #calls >= 3 end, 60, function()
      local ok1, err1 = pcall(function()
         check(#calls == 3, 'arm1: tre callbacks pa forsta triggern (' .. #calls .. ')')
         check(#calls >= 2 and calls[1].who == 'a' and calls[2].who == 'b',
            'arm2: registreringsordning bevarad')
         local exact = #calls > 0
         for i = 1, #calls do
            if calls[i].e ~= payload or calls[i].e.entity ~= sentinel
               or calls[i].e.value ~= 42 then
               exact = false
            end
         end
         check(exact, 'arm3: exakt payloadidentitet i varje callback')
         radiant.events.trigger(radiant, EV, payload)
      end)
      if not ok1 then fails[#fails + 1] = 'steg1-kast: ' .. tostring(err1) end
      await(function() return #calls >= 5 end, 60, function()
         local ok2, err2 = pcall(function()
            local onceCount = 0
            for i = 1, #calls do
               if calls[i].who == 'once' then onceCount = onceCount + 1 end
            end
            check(#calls == 5 and onceCount == 1,
               'arm4: listen_once exakt en gang over tva triggers (' .. #calls .. '/' .. onceCount .. ')')
            pcall(function() h1:destroy() end)
            pcall(function() h2:destroy() end)
            pcall(function() h3:destroy() end)
            radiant.events.trigger(radiant, EV, payload)
         end)
         if not ok2 then fails[#fails + 1] = 'steg2-kast: ' .. tostring(err2) end
         -- Destroyed handlers must stay silent: wait a FIXED number of
         -- loops (longer than delivery latency), then assert no growth.
         await(function() return false end, 20, function()
            local ok3, err3 = pcall(function()
               check(#calls == 5, 'arm5: destroy tystar alla (' .. #calls .. ')')
               -- Future-gate contract: stock on every fail-open combo.
               check(VGUL._v242_gate_verdict(false, 0, false) == 'stock',
                  'arm6a: tidig bootstrap (census ej armad) -> stock')
               check(VGUL._v242_gate_verdict(true, 0, true) == 'stock',
                  'arm6b: okand modstack/frammande wrap -> stock')
               check(VGUL._v242_gate_verdict(true, 3, false) == 'stock',
                  'arm6c: observerade listeners -> stock')
               check(VGUL._v242_gate_verdict(true, 0, false) == 'skip',
                  'arm6d: armad + noll + ren kedja -> skip tillats')
            end)
            if not ok3 then fails[#fails + 1] = 'steg3-kast: ' .. tostring(err3) end
            log:always('V242CELL %s arms=9%s',
               #fails == 0 and 'PASS' or 'FAIL',
               #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
         end)
      end)
   end)
end

function VGUL.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local wants = {
      { 'v320_census', _install_v320, 'ItemSearch replaycensus' },
      { 'v345_census', _install_v345, 'limited-all-filterdistribution' },
      -- v244 retired here: the dedicated v244_census module owns the
      -- food-decay stage census (instance-level wrap). Keeping both
      -- under the same gate double-wrapped increment_decay and the
      -- class-level wrap was bypassed (2026-08-22 leg).
         { 'v242_census', _install_v242, 'happiness producer+listenercensus' },
   }
   if radiant.util.get_config('v242_cell', false) == true then
      -- Deliveries during early boot lag far behind (mega-C: >12
      -- loops); start the cell well after setup instead.
      radiant.set_realtime_timer('v242 cell start', 20000, function()
         local okC, errC = pcall(_run_v242_cell)
         if not okC then
            log:always('V242CELL FAIL err=%s', tostring(errC))
         end
      end)
   end
   local any = false
   for _, w in ipairs(wants) do
      if radiant.util.get_config(w[1], false) == true then
         any = true
         local ok, err = pcall(w[2])
         log:always('PATCH %s %s%s', w[1],
            ok and ('INSTALLED (' .. w[3] .. ')') or 'SKIPPED',
            ok and '' or (' err=' .. tostring(err)))
      end
   end
   if not any then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf vgul census', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         local tag = finished and 'FINAL' or 'SUMMARY'
         log:always('VGUL %s v320[restarts=%d joins=%d replay_joins=%d replay_pool=%d gets=%d invalid=%d accepts=%d us=%d age_us=%d] v345[gets=%d inst=%d dup_exact=%d dup_mismatch=%d mutations=%d] v244[sweeps=%d inc=%d samples=%d same_desc=%d wall_us=%d] v242[triggers=%d listens=%d once=%d selftest=%d blindspot=pre-install]',
            tag, _c.is_searches, _c.is_subs, _c.is_multi_subs, _c.is_replayed_ids,
            (_c.is_replay_gets or 0), (_c.is_replay_invalid or 0),
            (_c.is_replay_accepts or 0), math.floor((_c.is_replay_us or 0) + 0.5),
            math.floor((_c.is_replay_age_us or 0) + 0.5),
            _c.sa_gets, _c.sa_instances, (_c.sa_dup_exact or 0),
            (_c.sa_dup_mismatch or 0), (_c.sa_mutations or 0),
            _c.fd_sweeps, _c.fd_increments, _c.fd_samples, _c.fd_same_desc,
            math.floor(_c.fd_wall_us + 0.5),
            _c.ha_triggers, _c.ha_listens, (_c.ha_listens_once or 0),
            (_c.ha_selftest or 0))
         if finished then
            -- v345 distribution + drift.
            local rows = {}
            for uri, e in pairs(_sa_by_uri) do
               rows[#rows + 1] = string.format('%s n=%d len=%d', uri, e.n, e.len)
            end
            table.sort(rows)
            for _, r in ipairs(rows) do
               log:always('V345DIST %s', r)
            end
            local drift = 0
            for _, rec in pairs(_sa_seen) do
               if type(rec.arr) == 'table' and #rec.arr ~= rec.len then
                  drift = drift + 1
               end
            end
            _c.sa_drift = drift
            log:always('V345DRIFT poster=%d driftade=%d', _c.sa_instances, drift)
         end
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return VGUL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2864684f
