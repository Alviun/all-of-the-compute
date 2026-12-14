--[[
   V-373 (G-401): Mercantile rebuilds 11 categories and ~140 merchants
   with shop data on EVERY 'stonehearth:biome_set', including same-biome
   rerolls (mercantile_service.lua biome listener ->
   _load_merchant_data(args.biome_uri) unconditionally). Contracted
   safest bound: a TRANSIENT latest-successful-biome gate in the
   Mercantile consumer -- skip the rebuild only when the incoming uri
   equals the last SUCCESSFULLY loaded one AND the catalog is still the
   one this module observed after that load (G-873: a public direct
   _load_merchant_data call in between moves _all_merchants, stock :263,
   so the next same-uri event rebuilds again). The marker is written
   AFTER the stock body returns, so a throw never records (throw ->
   retry), it is not saved (reload rebuilds once, exact stock restore
   semantics), and a nil uri is never gated.

   Gate v373_fix, default ON since 2026-09-05 (SP-only via lib.mp_gate;
   kill switch v373_fix=false). G-801/G-873 residuals closed in source:
   while an unsafe (old handle unresolved) record exists every event loads
   like stock (no heuristic about which listener ran first, never a
   dropped event), the retry timer handle is released only after its
   destroy confirmed, and the service's own destroy resolves the unsafe
   old handle and tears the timer down. A latched multiplayer session
   loads like stock. Cell gate v373_cell (20 arms), live matrix gate
   v373_live; input epoch, body pin and the real pair cell: end of file.
]]

local V373 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v373'))
local _installed = false
local _c = { loads = 0, skips = 0, cell_skips = 0, delivered = 0, catalog_moved = 0, unsafe_loads = 0, unsafe_retries = 0,
             timer_release_failed = 0, timer_torn_down = 0, destroy_resolved = 0, destroy_unresolved = 0, err = 0, inputs_moved = 0, inputs_unrecorded = 0 }
V373.counters = _c
-- Cell/live-matrix provenance (G-849): skips driven by the cell or the live
-- matrix are booked in cell_skips and never consume the product receipt.
V373._in_cell = false

-- G-403: the gate lives ONLY in the biome_set listener path -- the
-- public _load_merchant_data stays untouched so an intentional
-- same-URI direct or third-party refresh always rebuilds. The gated
-- callback is exposed for the cell and the live matrix.
function V373._mk_gated_cb(svc, deps)
   local mpg = deps and deps.mpg or nil
   return function(args)
      local uri = args and args.biome_uri
      -- SP-only (lib.mp_gate): a latched multiplayer session loads on
      -- every event exactly like stock's own listener body (:32-34).
      if mpg ~= nil and mpg.latched() then
         svc:_load_merchant_data(uri)
         return
      end
      -- G-408/G-873 must-alarm: while an UNSAFE old handle is on record
      -- (its destroy threw; liveness unknown) the gate is DISENGAGED and
      -- every event loads like stock. Whether the old listener also ran
      -- cannot be bound from here (a direct load between events moves the
      -- catalog identity just the same), so the worst case is one duplicate
      -- idempotent rebuild per reroll -- never a dropped event.
      if rawget(svc, '_sperf_v373_unsafe') ~= nil then
         _c.unsafe_loads = _c.unsafe_loads + 1
         log:always('V373 UNSAFE-ALARM: ungated stock load (uri=%s) -- old handle unresolved', tostring(uri))
         svc:_load_merchant_data(uri)
         svc._sperf_v373_seen_catalog = rawget(svc, '_all_merchants')
         return
      end
      if uri ~= nil and svc._sperf_v373_loaded == uri then
         -- The marker is bound to the four tables this module's own load left
         -- (a direct load in between reassigns them, stock :260-263) and to
         -- every JSON root that load read (V373._held_is_current, end of file).
         if V373._held_is_current(svc, deps) then
            if V373._in_cell then
               _c.cell_skips = _c.cell_skips + 1
            else
               _c.skips = _c.skips + 1
               -- One bounded receipt per VM at the first real delivery.
               if _c.delivered == 0 then
                  _c.delivered = 1
                  log:always('V373 DELIVERED #1 same-biome reroll skipped the merchant catalog rebuild (%s)', tostring(uri))
               end
            end
            return
         end
         -- not current: _held_is_current booked catalog_moved or inputs_moved
      end
      -- Marker written only after the stock body returned (a throw
      -- leaves it unset -> the next event retries).
      svc:_load_merchant_data(uri)
      svc._sperf_v373_loaded = uri
      V373._note_held(svc, uri, deps)
      _c.loads = _c.loads + 1
   end
end

-- Releases the module's retry timer; the handle is dropped ONLY after its
-- destroy confirmed (G-873: a throwing destroy keeps the handle owned and
-- retried, never an orphaned interval).
local function _release_timer(svc)
   local t = svc._sperf_v373_retry_timer
   if t == nil then return true end
   local ok = pcall(function() t:destroy() end)
   if ok then
      svc._sperf_v373_retry_timer = nil
      _c.timer_torn_down = _c.timer_torn_down + 1
      return true
   end
   _c.timer_release_failed = _c.timer_release_failed + 1
   return false
end
V373._release_timer = _release_timer

-- G-408: bounded automatic retry of an unresolved unsafe handle --
-- _installed gives no session retry by itself, so the module owns one.
-- Seam-injectable timer for the cell.
function V373._arm_unsafe_retry(svc, deps)
   deps = deps or {}
   local set_interval = deps.set_interval or function(fn)
      return radiant.set_realtime_interval('sperf v373 unsafe retry', 60000, fn)
   end
   if svc._sperf_v373_retry_timer ~= nil then
      return
   end
   svc._sperf_v373_retry_timer = set_interval(function()
      local unsafe = rawget(svc, '_sperf_v373_unsafe')
      if unsafe == nil then
         -- Nothing left to resolve: release the timer (retried next tick
         -- if its own destroy throws).
         _release_timer(svc)
         return
      end
      local okU = pcall(function() unsafe.old:destroy() end)
      _c.unsafe_retries = _c.unsafe_retries + 1
      if okU then
         svc._sperf_v373_unsafe = nil
         log:always('V373 UNSAFE-ALARM RESOLVED: old handle destroyed at retry %d -- gate re-engaged',
            _c.unsafe_retries)
         _release_timer(svc)
      end
   end)
end

-- Transactional listener swap (G-405/G-408): the NEW listener is
-- armed FIRST (a listen throw leaves everything untouched); the old
-- one is destroyed second. G-408 destroy-throw contract (must-alarm
-- -- the C++ listener's destroy semantics cannot be source-verified,
-- so a throw before OR after effect must both be owned WITHOUT ever
-- dropping a biome_set):
--   - on destroy throw the field commits to the NEW listener (never a
--     dead handle in the field), the uncertain old handle is recorded
--     in svc._sperf_v373_unsafe, sentinel stays unset, rethrow. While
--     the record exists the gate is DISENGAGED: every event loads
--     exactly like stock (loud per-event alarm line + counter). Worst
--     case (old survived) is one duplicate idempotent rebuild per
--     reroll -- never a dropped event.
--   - _arm_unsafe_retry owns recovery: a 60s interval re-attempts the
--     old destroy until it succeeds, then clears the record (the gate
--     re-engages) and tears itself down. An install retry also
--     resolves the record first; an unresolvable handle keeps loud
--     stock behavior -- explicit ownership, never a silent leak.
--   - the service's own destroy resolves the unsafe old handle too and
--     releases the timer (G-873).
-- Field+sentinel commit LAST on the clean path. Seam-injectable
-- listen/set_interval for the cell.
function V373._txn_swap(svc, deps)
   deps = deps or {}
   local listen = deps.listen or function(cb)
      return radiant.events.listen(radiant, 'stonehearth:biome_set', cb)
   end
   assert(rawget(svc, '_sperf_v373') == nil, 'already installed')
   assert(type(svc._load_merchant_data) == 'function', '_load_merchant_data missing')
   local unsafe = rawget(svc, '_sperf_v373_unsafe')
   if unsafe ~= nil then
      -- G-407 retry path: the uncertain handle must be resolved first.
      local okU, errU = pcall(function() unsafe.old:destroy() end)
      if not okU then
         error('the unsafe old handle still cannot be destroyed (' ..
            tostring(errU) .. ') -- the gate stays DISENGAGED (stock loads, no drops)', 0)
      end
      svc._sperf_v373_unsafe = nil
   end
   local old = svc._biome_listener
   if not old then
      -- Biome already set (loaded game): no reroll listener exists and
      -- stock never re-registers one -- the gate is correctly inert.
      svc._sperf_v373 = true
      return 'no active listener (biome already set) -- gate inert'
   end
   -- Catalog identity as of now.
   svc._sperf_v373_seen_catalog = rawget(svc, '_all_merchants')
   local newL = listen(V373._mk_gated_cb(svc, deps))
   assert(newL ~= nil, 'listen returned nil')
   -- Service teardown owns the retry timer and the unsafe old handle too:
   -- stock destroy (:53-70) destroys the listener in the field (ours after
   -- the swap) but knows nothing about the module's interval or record.
   -- Instance-level wrap, once.
   if rawget(svc, '_sperf_v373_destroy_wrapped') == nil and type(svc.destroy) == 'function' then
      local old_destroy = svc.destroy
      svc._sperf_v373_destroy_wrapped = true
      svc.destroy = function(self, ...)
         pcall(function()
            local rec = rawget(self, '_sperf_v373_unsafe')
            if rec ~= nil then
               local okO = pcall(function() rec.old:destroy() end)
               if okO then
                  self._sperf_v373_unsafe = nil
                  _c.destroy_resolved = _c.destroy_resolved + 1
               else
                  _c.destroy_unresolved = _c.destroy_unresolved + 1
                  log:always('V373 service destroy: the unsafe old handle still throws on destroy (record kept)')
               end
            end
            _release_timer(self)
         end)
         return old_destroy(self, ...)
      end
   end
   local okD, errD = pcall(function() old:destroy() end)
   if not okD then
      svc._biome_listener = newL
      svc._sperf_v373_unsafe = { old = old }
      -- G-408: own the recovery -- the disengaged gate loads like
      -- stock (no drops) and this timer keeps retrying the old
      -- handle's teardown until it resolves.
      V373._arm_unsafe_retry(svc, deps)
      error(errD, 0)
   end
   svc._biome_listener = newL
   svc._sperf_v373 = true
   return 'listener gated (transactional)'
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local svc = stonehearth_ace.mercantile
   assert(svc ~= nil, 'mercantile service missing'); V373._pin_check(svc)
   return V373._txn_swap(svc, { mpg = require 'lib.mp_gate' })
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local calls = 0
   local boom = false
   local svc = { _all_merchants = {} }
   svc._load_merchant_data = function(self, uri)
      calls = calls + 1
      if boom then
         error('load throw', 0)
      end
      self._all_merchants = {}   -- stock :263 reassigns on every load
   end
   local cb = V373._mk_gated_cb(svc, V373._CELL_DEPS)

   -- Arm 1: first event loads and records.
   cb({ biome_uri = 'biome:a' })
   check(calls == 1 and svc._sperf_v373_loaded == 'biome:a', 'arm1: the first event loads and records')

   -- Arm 2: ten same-biome reroll events are all skipped, booked as cell traffic (the product counter stays).
   local s0, p0 = _c.cell_skips, _c.skips
   for i = 1, 10 do cb({ biome_uri = 'biome:a' }) end
   check(calls == 1 and _c.cell_skips == s0 + 10 and _c.skips == p0, 'arm2: A->Ax10 skipped (' .. calls .. '/' .. (_c.cell_skips - s0) .. '/' .. (_c.skips - p0) .. ')')

   -- Arm 3: a different biome loads and re-records; repeat skips.
   cb({ biome_uri = 'biome:b' })
   cb({ biome_uri = 'biome:b' })
   check(calls == 2 and svc._sperf_v373_loaded == 'biome:b', 'arm3: A->B loads, B->B skips')

   -- Arm 4: a throwing load records NOTHING -> the next event retries.
   boom = true
   local okT = pcall(function() cb({ biome_uri = 'biome:c' }) end)
   boom = false
   check(not okT and svc._sperf_v373_loaded == 'biome:b', 'arm4: a throw records nothing')
   cb({ biome_uri = 'biome:c' })
   check(calls == 4 and svc._sperf_v373_loaded == 'biome:c', 'arm4b: the retry after a throw loads')

   -- Arm 5: nil uri is never gated (stock behavior preserved).
   cb({ biome_uri = nil })
   cb({})
   check(calls == 6, 'arm5: a nil uri is never gated (' .. calls .. ')')

   -- Arm 6 (G-403): the PUBLIC method is untouched -- a direct
   -- same-URI refresh call always rebuilds.
   svc:_load_merchant_data('biome:c')
   check(calls == 7, 'arm6: a direct same-URI call always rebuilds (' .. calls .. ')')

   -- Arm 6b (G-873): event-A -> public direct load B -> event-A: the marker
   -- still says A but the catalog identity moved, so the A event rebuilds
   -- (stock parity) and re-records; the next A event skips again.
   cb({ biome_uri = 'biome:a' })            -- own load: marker A, identity recorded
   local c6 = calls
   svc:_load_merchant_data('biome:b')       -- direct public load of another biome
   local m0 = _c.catalog_moved
   cb({ biome_uri = 'biome:a' })
   check(calls == c6 + 2 and _c.catalog_moved == m0 + 1 and svc._sperf_v373_loaded == 'biome:a'
      and svc._sperf_v373_seen_catalog == svc._all_merchants,
      'arm6b: A -> direct B -> A rebuilds (catalog identity moved) and re-records')
   cb({ biome_uri = 'biome:a' })
   check(calls == c6 + 2, 'arm6c: the following A event skips again')

   -- G-405 transactional-swap arms (seam-driven).
   local function mk_svc(old_destroy)
      return {
         _load_merchant_data = function() end,
         _biome_listener = { destroy = old_destroy or function() end },
      }
   end

   -- Arm 7: listen throws -> NOTHING mutated (old listener kept, no
   -- sentinel).
   local s7 = mk_svc()
   local keep7 = s7._biome_listener
   local ok7 = pcall(function()
      V373._txn_swap(s7, { listen = function() error('listen throw', 0) end })
   end)
   check(not ok7 and s7._biome_listener == keep7 and rawget(s7, '_sperf_v373') == nil,
      'arm7: a listen throw leaves everything untouched')

   -- Arm 8 (G-408, before-effect TRANSIENT fault): old stays live and
   -- its destroy throws once, then works. Recovery: field commits to
   -- the new handle, the uncertain old is recorded unsafe, the
   -- DISENGAGED gate loads every event like stock (never a drop), and
   -- the auto-retry resolves the old -- the gate then re-engages and
   -- exactly one live handle remains.
   local old8 = { alive = true, throws_left = 1 }
   old8.destroy = function()
      if old8.throws_left > 0 then
         old8.throws_left = old8.throws_left - 1
         error('destroy throw before effect', 0)
      end
      old8.alive = false
   end
   local new8 = { alive = true }
   new8.destroy = function() new8.alive = false end
   local calls8 = 0
   local s8 = { _load_merchant_data = function() calls8 = calls8 + 1 end,
                _biome_listener = old8 }
   local tick8 = nil
   local timer8 = { destroyed = 0 }
   timer8.destroy = function() timer8.destroyed = timer8.destroyed + 1 end
   local deps8 = { listen = function() return new8 end,
                   set_interval = function(fn) tick8 = fn; return timer8 end }
   local ok8, err8 = pcall(function()
      V373._txn_swap(s8, deps8)
   end)
   check(not ok8 and tostring(err8):find('before effect') ~= nil
      and new8.alive and s8._biome_listener == new8
      and rawget(s8, '_sperf_v373') == nil
      and rawget(s8, '_sperf_v373_unsafe') ~= nil
      and type(tick8) == 'function',
      'arm8: destroy throw -> unsafe record + new handle in the field + retry timer armed')
   local cb8 = V373._mk_gated_cb(s8, V373._CELL_DEPS)
   cb8({ biome_uri = 'biome:x' })
   check(calls8 == 1, 'arm8b: the DISENGAGED gate loads like stock while unsafe exists (' .. calls8 .. ')')
   tick8()   -- auto-retry: second destroy attempt succeeds.
   check(rawget(s8, '_sperf_v373_unsafe') == nil and old8.alive == false
      and timer8.destroyed == 1 and s8._sperf_v373_retry_timer == nil,
      'arm8c: the auto-retry resolves unsafe and tears its timer down')
   cb8({ biome_uri = 'biome:x' })
   cb8({ biome_uri = 'biome:x' })
   local live8 = (old8.alive and 1 or 0) + (new8.alive and 1 or 0)
   check(calls8 == 2 and live8 == 1 and s8._biome_listener == new8,
      'arm8e: the gate re-engaged (load once, skip the reroll) + ONE live handle')

   -- Arm 8d (G-408, after-effect PERSISTENT fault): old dies AND every
   -- destroy attempt throws. NO EVENT IS EVER DROPPED (the disengaged
   -- gate keeps loading like stock), the retry fails loudly and keeps
   -- the unsafe record + timer, a new install attempt errors, and
   -- exactly one live handle (the new one in the field) exists.
   local old8d = { alive = true }
   old8d.destroy = function()
      old8d.alive = false
      error('destroy throw after effect', 0)
   end
   local new8d = { alive = true }
   new8d.destroy = function() new8d.alive = false end
   local calls8d = 0
   local s8d = { _load_merchant_data = function() calls8d = calls8d + 1 end,
                 _biome_listener = old8d }
   local tick8d = nil
   local timer8d = { destroyed = 0 }
   timer8d.destroy = function() timer8d.destroyed = timer8d.destroyed + 1 end
   local ok8d, err8d = pcall(function()
      V373._txn_swap(s8d, { listen = function() return new8d end,
                            set_interval = function(fn) tick8d = fn; return timer8d end })
   end)
   local cb8d = V373._mk_gated_cb(s8d, V373._CELL_DEPS)
   cb8d({ biome_uri = 'biome:y' })
   tick8d()   -- retry: destroy throws again -> unsafe stays, timer stays.
   cb8d({ biome_uri = 'biome:y' })
   local ok8d2, err8d2 = pcall(function()
      V373._txn_swap(s8d, { listen = function() return { destroy = function() end } end })
   end)
   local live8d = (old8d.alive and 1 or 0) + (new8d.alive and 1 or 0)
   check(not ok8d and tostring(err8d):find('after effect') ~= nil
      and calls8d == 2
      and rawget(s8d, '_sperf_v373_unsafe') ~= nil
      and timer8d.destroyed == 0
      and not ok8d2 and tostring(err8d2):find('stays DISENGAGED') ~= nil
      and live8d == 1 and s8d._biome_listener == new8d
      and rawget(s8d, '_sperf_v373') == nil,
      'arm8d: a permanent destroy fault -> NO drops, loud retained alarm, ONE live handle')

   -- Arm 9 (retry after arm 8-style failure) + success ordering: old
   -- destroyed exactly once, field points at the new, sentinel set.
   local oldDestroys = 0
   local s9 = mk_svc(function() oldDestroys = oldDestroys + 1 end)
   local newHandle = { destroy = function() end }
   local mode9 = V373._txn_swap(s9, { listen = function() return newHandle end })
   check(oldDestroys == 1 and s9._biome_listener == newHandle
      and rawget(s9, '_sperf_v373') == true and mode9 ~= nil,
      'arm9: a successful swap in the right order (retry path)')

   -- Arm 10: double install throws on the sentinel.
   local ok10 = pcall(function()
      V373._txn_swap(s9, { listen = function() return { destroy = function() end } end })
   end)
   check(not ok10, 'arm10: a double install throws on the sentinel')

   -- Arm 11 (G-873): while unsafe, EVERY event loads like stock, whether or
   -- not the catalog identity moved in between (no first-listener heuristic).
   local calls11 = 0
   local s11 = { _all_merchants = {}, _sperf_v373_unsafe = { old = {} } }
   s11._load_merchant_data = function(self, uri)
      calls11 = calls11 + 1
      self._all_merchants = {}
   end
   s11._sperf_v373_seen_catalog = s11._all_merchants
   local cb11 = V373._mk_gated_cb(s11, V373._CELL_DEPS)
   s11._all_merchants = {}    -- identity moved (old listener or a direct load: unknowable)
   cb11({ biome_uri = 'biome:u' })
   cb11({ biome_uri = 'biome:u' })
   cb11({ biome_uri = 'biome:u' })
   check(calls11 == 3 and s11._sperf_v373_seen_catalog == s11._all_merchants,
      'arm11: unsafe -> every event loads (' .. calls11 .. '), identity re-recorded')

   -- Arm 12: service destroy tears the module's retry timer down too.
   local t12 = { destroyed = 0 }
   t12.destroy = function() t12.destroyed = t12.destroyed + 1 end
   local d12 = 0
   local s12 = { _load_merchant_data = function() end,
                 _biome_listener = { destroy = function() end },
                 destroy = function() d12 = d12 + 1 end }
   V373._txn_swap(s12, { listen = function() return { destroy = function() end } end })
   s12._sperf_v373_retry_timer = t12
   s12:destroy()
   check(d12 == 1 and t12.destroyed == 1 and s12._sperf_v373_retry_timer == nil,
      'arm12: service destroy tears the retry timer down and runs stock destroy exactly once')

   -- Arm 12b (G-873): a retry-timer destroy that throws keeps the handle
   -- owned (not nilled); the next release attempt succeeds and drops it.
   local t12b = { destroyed = 0, throws = true }
   t12b.destroy = function(self_) if self_.throws then error('timer destroy throw', 0) end; self_.destroyed = self_.destroyed + 1 end
   local s12b = { _sperf_v373_retry_timer = t12b }
   local rf0 = _c.timer_release_failed
   local okR1 = V373._release_timer(s12b)
   t12b.throws = false
   local okR2 = V373._release_timer(s12b)
   check(okR1 == false and _c.timer_release_failed == rf0 + 1 and okR2 == true
      and s12b._sperf_v373_retry_timer == nil and t12b.destroyed == 1,
      'arm12b: a throwing timer destroy keeps the handle; the next release drops it')

   -- Arm 12c (G-873): service destroy resolves the unsafe old handle when
   -- its destroy now succeeds, and keeps the record (loud) when it throws.
   local oldC = { destroyed = 0 }
   oldC.destroy = function(self_) self_.destroyed = self_.destroyed + 1 end
   local d12c = 0
   local s12c = { _load_merchant_data = function() end,
                  _biome_listener = { destroy = function() end },
                  destroy = function() d12c = d12c + 1 end }
   V373._txn_swap(s12c, { listen = function() return { destroy = function() end } end })
   s12c._sperf_v373_unsafe = { old = oldC }
   local dr0 = _c.destroy_resolved
   s12c:destroy()
   check(d12c == 1 and oldC.destroyed == 1 and rawget(s12c, '_sperf_v373_unsafe') == nil and _c.destroy_resolved == dr0 + 1,
      'arm12c: service destroy resolves the unsafe old handle')
   local oldD = { destroy = function() error('still throws', 0) end }
   local s12d = { _load_merchant_data = function() end,
                  _biome_listener = { destroy = function() end },
                  destroy = function() end }
   V373._txn_swap(s12d, { listen = function() return { destroy = function() end } end })
   s12d._sperf_v373_unsafe = { old = oldD }
   local du0 = _c.destroy_unresolved
   s12d:destroy()
   check(rawget(s12d, '_sperf_v373_unsafe') ~= nil and _c.destroy_unresolved == du0 + 1,
      'arm12d: service destroy keeps an unresolvable record and counts it')

   -- Arm 13: an MP-latched gate loads every event like stock.
   local calls13 = 0
   local s13 = { _load_merchant_data = function() calls13 = calls13 + 1 end }
   local cb13 = V373._mk_gated_cb(s13, { mpg = { latched = function() return true end } })
   cb13({ biome_uri = 'biome:m' }); cb13({ biome_uri = 'biome:m' })
   check(calls13 == 2 and s13._sperf_v373_loaded == nil, 'arm13: MP latch -> stock load every event, no marker')

   log:always('V373CELL %s arms=20%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- Canonical digest of the service's rebuilt merchant state
-- (_category_merchants/_exclusive_merchants/_all_merchants set at
-- mercantile_service.lua:261-263): type+sorted-keys+values, chained
-- non-commutatively.
local function _digest(v, depth)
   depth = depth or 0
   if depth > 6 then return 999983 end
   local t = type(v)
   if t == 'table' then
      local keys = {}
      for k in pairs(v) do keys[#keys + 1] = tostring(k) end
      table.sort(keys)
      local h = 17
      for _, k in ipairs(keys) do
         local kv = nil
         for rk, rv in pairs(v) do
            if tostring(rk) == k then kv = rv break end
         end
         local bh = (#k * 31 + _digest(kv, depth + 1)) % 2147483647
         h = (h * 131 + bh) % 2147483647
      end
      return h
   elseif t == 'string' then
      local h = 7
      for i = 1, math.min(#v, 64) do
         h = (h * 33 + v:byte(i)) % 2147483647
      end
      return h
   elseif t == 'number' then
      return math.floor(v * 1000) % 2147483647
   elseif t == 'boolean' then
      return v and 3 or 5
   end
   return 11
end

local function _svc_digest(svc)
   return _digest({
      cat = svc._category_merchants,
      exc = svc._exclusive_merchants,
      all = svc._all_merchants,
   })
end

-- Live matrix (gate v373_live; requires v373_fix): drives the REAL
-- Mercantile service in a disposable Ottoman leg. A->Ax10 must all
-- skip with the digest UNCHANGED; A->B rebuilds (digest changes);
-- B->B skips; a final reload of A restores the original digest
-- exactly. Net: pick_clock on ten skip calls vs one real rebuild.
local function _run_live(log)
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local ok, err = pcall(function()
      local svc = stonehearth_ace and stonehearth_ace.mercantile
      assert(svc, 'mercantile service missing')
      local uriA = stonehearth.world_generation:get_biome_alias()
      assert(uriA, 'no biome set')
      -- G-403 form: the matrix drives the GATED EVENT CALLBACK on the
      -- real service (the public method is untouched by the fix).
      local cb = V373._mk_gated_cb(svc)
      cb({ biome_uri = uriA })
      local d0 = _svc_digest(svc)
      local s0, p0 = _c.cell_skips, _c.skips
      for i = 1, 10 do cb({ biome_uri = uriA }) end
      check(_c.cell_skips == s0 + 10 and _c.skips == p0, 'A->Ax10: all ten skipped (' .. (_c.cell_skips - s0) .. '/' .. (_c.skips - p0) .. ')')
      check(_svc_digest(svc) == d0, 'A->Ax10: digest unchanged')

      -- A->B event: a different biome rebuilds with different data.
      local uriB = (uriA == 'stonehearth:biome:desert') and 'stonehearth:biome:temperate' or 'stonehearth:biome:desert'
      local l0 = _c.loads
      cb({ biome_uri = uriB })
      check(_c.loads == l0 + 1, 'A->B: reloads')
      local dB = _svc_digest(svc)
      check(dB ~= d0, 'A->B: digest changed')
      local sB = _c.cell_skips
      cb({ biome_uri = uriB })
      check(_c.cell_skips == sB + 1, 'B->B: skipped')

      -- Direct same-URI refresh: the PUBLIC path always rebuilds, and the
      -- next same-URI event rebuilds too (catalog identity moved).
      local dPre = _svc_digest(svc)
      svc:_load_merchant_data(uriB)
      check(_svc_digest(svc) == dPre, 'direct call: rebuilds to identical data (public path ungated)')
      local lD = _c.loads
      cb({ biome_uri = uriB })
      check(_c.loads == lD + 1, 'event after a direct load: rebuilds (identity-bound marker)')

      -- Net: ten skipped events vs one real rebuild.
      local net = ''
      local clock = require('lib.sub_profiler').pick_clock(2000, 0.0001)
      if clock then
         local t0 = clock()
         for i = 1, 10 do cb({ biome_uri = uriB }) end
         local t1 = clock()
         svc._sperf_v373_loaded = nil   -- force one real rebuild
         cb({ biome_uri = uriB })
         local t2 = clock()
         net = string.format(' net: 10 skip=%.2fms, 1 rebuild=%.2fms',
            (t1 - t0) * 1000, (t2 - t1) * 1000)
      end

      -- Restore the world's real biome data exactly.
      svc._sperf_v373_loaded = nil
      cb({ biome_uri = uriA })
      check(_svc_digest(svc) == d0, 'restore: A digest exactly back')

      log:always('V373LIVE %s arms=8%s%s',
         #fails == 0 and 'PASS' or 'FAIL', net,
         #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
   end)
   if not ok then
      log:always('V373LIVE FAIL err=%s', tostring(err))
   end
end

function V373.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v373_fix', true) == true then
      local ok, mode = pcall(_install)
      log:always('PATCH v373_fix %s%s',
         ok and ('INSTALLED (event-gated biome listener, catalog-identity-bound marker: ' .. tostring(mode) .. ')') or 'SKIPPED',
         ok and '' or (' err=' .. tostring(mode)))
      if ok then
         pcall(function()
            local PC = require 'lib.perf_counters'
            PC.register('v373', _c)
         end)
         -- The live matrix drives the wrapped method; it is only armed
         -- when the fix actually installed.
         if radiant.util.get_config('v373_live', false) == true then
            radiant.set_realtime_timer('sperf v373 live', 50000, function()
               V373._in_cell = true
               _run_live(log)
               V373._in_cell = false
            end)
         end
      end
   else
      log:always('PATCH v373_fix SKIPPED (kill switch mods.aoc.v373_fix=false)')
   end
   if radiant.util.get_config('v373_cell', false) == true then
      V373._in_cell = true
      local okc, errc = pcall(_run_cell)
      V373._in_cell = false
      if not okc then
         log:always('V373CELL FAIL err=%s', tostring(errc))
      end
   end
end

---------------------------------------------------------------------------------------------------------------------
-- Everything below is appended after the install body: the call-site census (tools/data/v301_manifest.json) holds the
-- line numbers above.

-- ACE MercantileService:_load_merchant_data, the body whose inputs (:217, :224, :233) and outputs (:260-263) the
-- gate is bound to. Any other body keeps the stock listener.
V373.PIN = { 'services/server/mercantile/mercantile_service.lua', 215, 264, '26092248:1990' }
local CATEGORIES_URI = 'stonehearth_ace:data:merchant_categories'

function V373.body_hash(fn)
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

function V373._pin_check(svc)
   local fn = svc._load_merchant_data
   assert(type(fn) == 'function', '_load_merchant_data missing')
   local p = V373.PIN
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   -- an AOC census wrapper (mass_seam_census, default off) passes the same body through unchanged
   if src:find('aoc/patches/', 1, true) then return true end
   local hash = V373.body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and hash == p[4] then return true end
   error(string.format('_load_merchant_data is not the pinned ACE body (%s:%s-%s %s)', src:sub(-48),
      tostring(d.linedefined), tostring(d.lastlinedefined), tostring(hash)), 0)
end

-- Input epoch. A stock build reads every input through radiant.resources.load_json, which hands back the Lua table
-- it cached at the first read (ACE radiant/modules/resources.lua:28-45); a biome's applied manifests
-- (world_generation_service.lua:93-96) do not reach that cache. So a rebuild reads other inputs only when a cached
-- root was replaced (resources.reset, clear_cached_json, load_json's replace_existing_cache). The walk below visits
-- the roots a build of this biome reads, in the build's own order and with its own conditions.
local function _walk_inputs(svc, uri, visit)
   local load = radiant.resources.load_json
   local data = load(CATEGORIES_URI)
   visit(CATEGORIES_URI, data)
   for _, category_data in pairs(data.categories) do
      if category_data.merchants then
         local index = load(category_data.merchants)
         visit(category_data.merchants, index)
         if index.merchants then
            for _, merchant_data in pairs(index.merchants) do
               if svc:_merchant_allowed_in_biome(merchant_data, uri) and radiant.util.is_string(merchant_data.shop) then
                  visit(merchant_data.shop, load(merchant_data.shop))
               end
            end
         end
      end
   end
end

-- The roots the load that just returned read; nil (the gate then never skips) when one of them is not a table.
function V373._record_inputs(svc, uri)
   local uris, roots = {}, {}
   local ok = pcall(_walk_inputs, svc, uri, function(u, t)
      if type(t) ~= 'table' then error('input is not a table', 0) end
      uris[#uris + 1] = u
      roots[#roots + 1] = t
   end)
   if not ok then
      _c.inputs_unrecorded = _c.inputs_unrecorded + 1
      return nil
   end
   return { uris = uris, roots = roots }
end

-- True while every recorded root is still the table the cache hands out (cached reads, no rebuild work).
function V373._inputs_unmoved(rec)
   if type(rec) ~= 'table' then return false end
   local ok, same = pcall(function()
      local load, uris, roots = radiant.resources.load_json, rec.uris, rec.roots
      for i = 1, #uris do
         if not rawequal(load(uris[i]), roots[i]) then return false end
      end
      return true
   end)
   return ok and same == true
end

-- The held catalogue is the one a stock rebuild would produce now: the four tables this module's load left are
-- still in the service's fields and every input root is unmoved. In-place edits of a record are not visible here.
function V373._held_is_current(svc, deps)
   local parts = rawget(svc, '_sperf_v373_seen_parts') or {}
   if not (rawequal(rawget(svc, '_all_merchants'), rawget(svc, '_sperf_v373_seen_catalog'))
         and rawequal(rawget(svc, '_category_merchants'), parts[1])
         and rawequal(rawget(svc, '_exclusive_merchants'), parts[2])
         and rawequal(rawget(svc, '_categories'), parts[3])) then
      _c.catalog_moved = _c.catalog_moved + 1
      return false
   end
   local unmoved = deps and deps.inputs_unmoved or V373._inputs_unmoved
   if unmoved(rawget(svc, '_sperf_v373_inputs')) then return true end
   _c.inputs_moved = _c.inputs_moved + 1
   return false
end

function V373._note_held(svc, uri, deps)
   svc._sperf_v373_seen_catalog = rawget(svc, '_all_merchants')
   svc._sperf_v373_seen_parts = { rawget(svc, '_category_merchants'), rawget(svc, '_exclusive_merchants'), rawget(svc, '_categories') }
   svc._sperf_v373_inputs = (deps and deps.record_inputs or V373._record_inputs)(svc, uri)
end

-- The in-VM cell's stand-in services have no JSON inputs: their epoch is a constant.
V373._CELL_DEPS = { record_inputs = function() return true end, inputs_unmoved = function(rec) return rec == true end }

---------------------------------------------------------------------------------------------------------------------
-- Real pair cell (tools/cells/v373pair.ps1 through CELL.v373_pair): the live service, the listener that is really
-- registered (ours in the fix leg, ACE's in the control leg) and the game's own event bus.

local function _canon(v, out, depth)
   local t = type(v)
   if t == 'table' then
      assert(depth < 40, 'canonical depth exceeded')
      local keys = {}
      for k in pairs(v) do
         keys[#keys + 1] = { type(k) == 'number' and string.format('#%.14g', k) or ('$' .. tostring(k)), k }
      end
      table.sort(keys, function(a, b) return a[1] < b[1] end)
      out[#out + 1] = '{'
      for _, e in ipairs(keys) do
         out[#out + 1] = e[1]
         out[#out + 1] = '='
         _canon(v[e[2]], out, depth + 1)
         out[#out + 1] = ';'
      end
      out[#out + 1] = '}'
   elseif t == 'string' then out[#out + 1] = string.format('%q', v)
   elseif t == 'number' then out[#out + 1] = string.format('%.14g', v)
   elseif t == 'boolean' then out[#out + 1] = v and 'true' or 'false'
   else out[#out + 1] = '<' .. t .. '>' end
end

-- Full text (no depth or string cap) of what the service's readers get: get_categories, get_merchant_data and the
-- catalogue RPC (:129-134) read _categories and _all_merchants; the two selection maps must hold the same record
-- objects as _all_merchants (aliased = 1), so their keys describe them completely.
function V373._held_text(svc)
   local all = rawget(svc, '_all_merchants')
   local cm, ex = rawget(svc, '_category_merchants'), rawget(svc, '_exclusive_merchants')
   assert(type(all) == 'table' and type(cm) == 'table' and type(ex) == 'table', 'no catalogue loaded')
   local aliased, merchants, ckeys, ekeys = 1, 0, {}, {}
   for _ in pairs(all) do merchants = merchants + 1 end
   for category, records in pairs(cm) do
      local ks = {}
      for key, rec in pairs(records) do
         ks[key] = true
         if not rawequal(rec, all[key]) then aliased = 0 end
      end
      ckeys[category] = ks
   end
   for key, rec in pairs(ex) do
      ekeys[key] = true
      if not rawequal(rec, all[key]) then aliased = 0 end
   end
   local out = {}
   _canon({ categories = rawget(svc, '_categories'), merchants = all, category_keys = ckeys, exclusive_keys = ekeys }, out, 0)
   return table.concat(out), aliased, merchants
end

local function _digest(s)
   local h = 5381
   for k = 1, #s do h = (h * 33 + s:byte(k)) % 4294967296 end
   return string.format('%08x', h)
end

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      local ok, v = pcall(require('lib.clock_us').now_us)   -- V-1197
      if ok and type(v) == 'number' then return v end
   end
   return 0
end

-- Runs fn with pass-through counters on the two calls a rebuild is made of; both are put back on every path.
local function _counted(fn)
   local res, deep_copy = radiant.resources, radiant.deep_copy
   local load_json = res.load_json
   local n = { reads = 0, copies = 0, us = 0 }
   res.load_json = function(...)
      n.reads = n.reads + 1
      return load_json(...)
   end
   radiant.deep_copy = function(t)
      n.copies = n.copies + 1
      return deep_copy(t)
   end
   local t0 = _now_us()
   local ok, err = pcall(fn)
   n.us = _now_us() - t0
   res.load_json = load_json
   radiant.deep_copy = deep_copy
   if not ok then error(err, 0) end
   return n
end

-- count biome_set events as world_generation_service.lua:105 sends them; a rebuild is a new _all_merchants table.
local function _events(svc, uri, count)
   local rebuilds, prev = 0, rawget(svc, '_all_merchants')
   local n = _counted(function()
      for _ = 1, count do
         radiant.events.trigger(radiant, 'stonehearth:biome_set', { biome_uri = uri })
         local now = rawget(svc, '_all_merchants')
         if not rawequal(now, prev) then
            rebuilds = rebuilds + 1
            prev = now
         end
      end
   end)
   n.rebuilds = rebuilds
   return n
end

-- One RPC, no game tick in between. Replies carry numbers and short strings only; the host judges them.
function V373.cell_pair(arg)
   local out = { ok_n = 0 }
   local in_cell = V373._in_cell
   V373._in_cell = true
   local ok, err = pcall(function()
      local count = tonumber(type(arg) == 'table' and arg.events) or 10
      local svc = assert(rawget(_G, 'stonehearth_ace') and stonehearth_ace.mercantile, 'mercantile service missing')
      local uri = assert(stonehearth.world_generation:get_biome_alias(), 'no biome set')
      local other = (uri == 'stonehearth:biome:desert') and 'stonehearth:biome:temperate' or 'stonehearth:biome:desert'
      out.biome = uri
      out.installed = (rawget(svc, '_sperf_v373') == true) and 1 or 0
      out.listener = (svc._biome_listener ~= nil) and 1 or 0
      out.unsafe = (rawget(svc, '_sperf_v373_unsafe') ~= nil) and 1 or 0
      local c0 = { cell_skips = _c.cell_skips, skips = _c.skips, loads = _c.loads, delivered = _c.delivered,
                   catalog_moved = _c.catalog_moved, inputs_moved = _c.inputs_moved }

      -- one event first, so the count below does not depend on what the boot left
      out.prime_rebuilds = _events(svc, uri, 1).rebuilds
      local held0, aliased, merchants = V373._held_text(svc)
      out.bytes, out.digest, out.aliased, out.merchants = #held0, _digest(held0), aliased, merchants

      -- the same biome again, count times
      local s0, p0, l0 = _c.cell_skips, _c.skips, _c.loads
      local e = _events(svc, uri, count)
      out.events, out.ev_rebuilds, out.ev_reads, out.ev_copies, out.ev_us = count, e.rebuilds, e.reads, e.copies, e.us
      out.ev_cell_skips, out.ev_skips, out.ev_loads = _c.cell_skips - s0, _c.skips - p0, _c.loads - l0
      local held1 = V373._held_text(svc)
      out.same_after_events = (held1 == held0) and 1 or 0

      -- one direct public load: the work of one rebuild, and the fresh build the held catalogue is compared with
      local before = rawget(svc, '_all_merchants')
      local d = _counted(function() svc:_load_merchant_data(uri) end)
      out.direct_rebuilt = rawequal(rawget(svc, '_all_merchants'), before) and 0 or 1
      out.unit_reads, out.unit_copies, out.unit_us = d.reads, d.copies, d.us
      out.same_as_fresh = (V373._held_text(svc) == held1) and 1 or 0

      -- the first event after a direct load rebuilds in both legs
      out.after_direct_first = _events(svc, uri, 1).rebuilds
      out.after_direct_second = _events(svc, uri, 1).rebuilds

      -- another biome, the same again, and back
      out.other_first = _events(svc, other, 1).rebuilds
      local held_other = V373._held_text(svc)
      out.other_bytes, out.other_digest = #held_other, _digest(held_other)
      out.other_differs = (held_other ~= held0) and 1 or 0
      out.other_second = _events(svc, other, 1).rebuilds
      out.back = _events(svc, uri, 1).rebuilds
      out.same_after_back = (V373._held_text(svc) == held0) and 1 or 0

      -- an input moved: the cached root of the category index is replaced by a fresh read of the same file
      local root = radiant.resources.load_json(CATEGORIES_URI)
      radiant.resources.load_json(CATEGORIES_URI, false, nil, true)
      out.input_replaced = rawequal(radiant.resources.load_json(CATEGORIES_URI), root) and 0 or 1
      out.moved_first = _events(svc, uri, 1).rebuilds
      out.moved_second = _events(svc, uri, 1).rebuilds
      out.same_after_moved = (V373._held_text(svc) == held0) and 1 or 0

      out.d_cell_skips, out.d_skips, out.d_loads = _c.cell_skips - c0.cell_skips, _c.skips - c0.skips, _c.loads - c0.loads
      out.d_delivered = _c.delivered - c0.delivered
      out.d_catalog_moved, out.d_inputs_moved = _c.catalog_moved - c0.catalog_moved, _c.inputs_moved - c0.inputs_moved
      out.inputs_unrecorded = _c.inputs_unrecorded
      out.ok_n = 1
   end)
   V373._in_cell = in_cell
   if not ok then out.err = tostring(err):gsub('[\r\n]+', ' '):sub(-200) end
   return out
end

return V373
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 52529204
