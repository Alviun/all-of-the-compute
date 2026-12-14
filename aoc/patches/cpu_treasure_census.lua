--[[
   BOM-triage censuses for the 2026-08-28 CPU-treasure posts
   (V-433, V-434, V-439, V-440). Read-only, one gate each, default OFF.

   Alviun's directive: the weakly-substantiated posts get cheap
   measurement legs BEFORE any fix work, so each one can be judged
   "worth fixing" or BOM on numbers instead of on source reading alone.
   Every census counts the exact quantity its post's oracle divides on,
   plus a raw-clock wall (G-535: radiant.get_realtime is frame-cached
   and must never time a census).

   All rows ride aoc:benchmark:complete -- the proven completion hook;
   radiant:new_game never fires in the data-driven micro-world (C-527).

   V-435 remains deliberately ABSENT from this older census module. Its
   event and real pasture carrier are now traced, but its 0/1/50/200
   animal/weather matrix needs a dedicated fixture and positive action-
   activation control; folding it into these unrelated wrappers would
   reintroduce the silent-zero ambiguity this triage avoids.
]]

local Census = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('cputreasure'))
local _installed = false

-- Filled at the bottom of this file: the targeted carrier fixtures
-- (cpu_carrier_fixtures.lua) read census deltas through this table.
Census.counters = nil

local _clock, _clock_name = nil, 'none'
local function _pick_clock()
   local ok = pcall(function()
      local SP = require 'lib.sub_profiler'
      local now, name = SP.pick_clock()
      if now then _clock, _clock_name = now, name end
   end)
   if not ok then _clock, _clock_name = nil, 'none' end
end

-- Shared helper: wrap `method` on `tbl` with a counting pre/post pair.
-- The original ALWAYS runs; a census may never change behaviour.
local function _wrap(tbl, name, before, after)
   local old = tbl[name]
   assert(type(old) == 'function', name .. ' missing')
   tbl[name] = function(self, ...)
      local t0 = _clock and _clock() or nil
      if before then pcall(before, self, ...) end
      local r = { old(self, ...) }
      if after then
         pcall(after, self, t0 and (_clock() - t0) or nil)
      end
      return unpack(r)
   end
   return old
end

--------------------------------------------------------------------
-- V-433: RepairableItem reconsiders on every health delta.
-- Oracle: low carrier or < 0.5 ms/s net => BOM.
-- The suppressible class is repeats WITHIN the same binary
-- full/damaged state (repair eligibility only changes at that edge).
--------------------------------------------------------------------
local _c433 = { activations = 0, calls = 0, reconsiders = 0, same_state = 0,
                edge_flips = 0, state_unknown = 0,
                wall_s = 0, timed = 0, err = 0 }

local function _install_v433()
   local R = radiant.mods.require('stonehearth.ai.observers.repairable_item_observer')
   assert(rawget(R, '_sperf_v433c') == nil, 'already censused')
   local d = debug.getinfo(R._check_notify_for_repairs, 'S')
   assert(d.short_src:find('repairable_item_observer', 1, true)
      and d.linedefined == 57 and d.lastlinedefined == 66,
      '_check_notify_for_repairs drifted')
   R._sperf_v433c = true
   -- Positive control: activations>0 with calls=0 means the carrier is
   -- absent in this world; activations=0 means no repairable entities
   -- exist at all. Without this split, calls=0 is an unreadable zero.
   _wrap(R, 'activate', function() _c433.activations = _c433.activations + 1 end, nil)
   _wrap(R, '_check_notify_for_repairs',
      function(self, needs_repair)
         _c433.calls = _c433.calls + 1
         if needs_repair and not self._in_combat then
            _c433.reconsiders = _c433.reconsiders + 1
         end
         -- Binary repair-eligibility state: full vs damaged. Stock's
         -- filter only changes its verdict at this edge
         -- (repair_entity_action.lua:8-34), so repeats inside one
         -- state are the suppression candidates the post names.
         local okh, hp = pcall(function()
            return radiant.entities.get_health_percentage(self._entity)
         end)
         if not okh or type(hp) ~= 'number' then
            _c433.state_unknown = _c433.state_unknown + 1
            return
         end
         local state = (hp >= 1.0) and 'full' or 'damaged'
         if self._sperf_v433_state == state then
            _c433.same_state = _c433.same_state + 1
         elseif self._sperf_v433_state ~= nil then
            _c433.edge_flips = _c433.edge_flips + 1
         end
         self._sperf_v433_state = state
      end,
      function(_, ds)
         if ds then _c433.wall_s = _c433.wall_s + ds; _c433.timed = _c433.timed + 1 end
      end)
   log:always('PATCH v433_census INSTALLED (repairable reconsider census; stock untouched)')
end

--------------------------------------------------------------------
-- V-434: SafetyScore reads HP after the daily latch is already set.
-- Oracle: < 0.1 ms/s or low post-latch carrier => R/BOM.
-- post_latch counts exactly the removable HP lookups.
--------------------------------------------------------------------
local _c434 = { activations = 0, calls = 0, post_latch = 0, latch_sets = 0,
                wall_s = 0, timed = 0, err = 0 }

local function _install_v434()
   local S = radiant.mods.require('stonehearth.ai.observers.safety_observer')
   assert(rawget(S, '_sperf_v434c') == nil, 'already censused')
   local d = debug.getinfo(S._on_combat_battery, 'S')
   assert(d.short_src:find('safety_observer', 1, true)
      and d.linedefined == 76 and d.lastlinedefined == 84,
      '_on_combat_battery drifted')
   S._sperf_v434c = true
   _wrap(S, 'activate', function() _c434.activations = _c434.activations + 1 end, nil)
   _wrap(S, '_on_combat_battery',
      function(self)
         _c434.calls = _c434.calls + 1
         local latched = false
         pcall(function() latched = self._sv.dangerously_wounded_today == true end)
         if latched then
            _c434.post_latch = _c434.post_latch + 1
         end
      end,
      function(self, ds)
         pcall(function()
            if self._sv.dangerously_wounded_today == true
               and self._sperf_v434_prev ~= true then
               _c434.latch_sets = _c434.latch_sets + 1
            end
            self._sperf_v434_prev = self._sv.dangerously_wounded_today == true
         end)
         if ds then _c434.wall_s = _c434.wall_s + ds; _c434.timed = _c434.timed + 1 end
      end)
   log:always('PATCH v434_census INSTALLED (post-latch battery census; stock untouched)')
end

--------------------------------------------------------------------
-- V-439: watchdog-replaced RestockDirectors keep listener ownership.
-- destroy() (:101-123) tears down _storage_listeners, finder,
-- searches and two timers -- but NOT _storages_by_filter[*].
-- fullness_listeners (:376), whose closure calls
-- self:_on_errand_failed on the RETIRED instance.
-- Measured here: leaked handles at each retirement, and calls that
-- actually arrive on retired generations afterwards.
--------------------------------------------------------------------
local _c439 = { retirements = 0, leaked_fullness = 0, live_leases = 0,
                retired_callbacks = 0, err = 0 }

local function _install_v439()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(rawget(RD, '_sperf_v439c') == nil, 'already censused')
   -- THE UNCLASSLIB SEAM (first run failed here with "destroy
   -- drifted"): RestockDirector is a class(), so the live `destroy` is
   -- unclasslib's GENERATED wrapper (unclasslib.lua:285-295) and the
   -- author's body was renamed to __user_destroy (:88). The line guard
   -- must read the USER body, and the wrap must sit on __user_destroy
   -- so the generated wrapper still runs its own bookkeeping around us.
   -- Same lesson as V-200/V-286; it is even in CLAUDE.md.
   local destroy_key = (type(rawget(RD, '__user_destroy')) == 'function')
      and '__user_destroy' or 'destroy'
   -- SECOND SEAM LESSON, same run: the live body was not stock's -- it
   -- was AOC's OWN v167_share wrapper (default ON per G-474), which
   -- owns this destroy at v167_share.lua:144-168. The memory rule says
   -- grep aoc/patches for the target class BEFORE guarding; this guard
   -- now accepts either known owner and stacks on top of the chain.
   -- Anything else is a genuinely foreign wrapper and stays untouched.
   local dd = debug.getinfo(RD[destroy_key], 'S')
   local is_stock = dd.short_src:find('restock_director', 1, true)
      and dd.linedefined == 101 and dd.lastlinedefined == 123
   local is_v167 = dd.short_src:find('v167_share', 1, true)
      and dd.linedefined == 144 and dd.lastlinedefined == 168
   assert(is_stock or is_v167,
      destroy_key .. ' drifted: ' .. tostring(dd.short_src) .. ':'
         .. tostring(dd.linedefined) .. '-' .. tostring(dd.lastlinedefined))
   RD._sperf_v439c = true

   local old_destroy = RD[destroy_key]
   RD[destroy_key] = function(self, ...)
      local r = { old_destroy(self, ...) }
      pcall(function()
         self._sperf_v439_retired = true
         _c439.retirements = _c439.retirements + 1
         -- What destroy() left behind, counted right after it ran.
         if type(self._storages_by_filter) == 'table' then
            for _, entry in pairs(self._storages_by_filter) do
               if type(entry) == 'table' and type(entry.fullness_listeners) == 'table' then
                  for _ in pairs(entry.fullness_listeners) do
                     _c439.leaked_fullness = _c439.leaked_fullness + 1
                  end
               end
            end
         end
         if type(self._errands) == 'table' then
            for _, errand in pairs(self._errands) do
               if type(errand) == 'table' and errand.storage_space_lease ~= nil then
                  _c439.live_leases = _c439.live_leases + 1
               end
            end
         end
      end)
      return unpack(r)
   end

   -- The leaked closure's target: a call here on a retired instance is
   -- the stale-callback event the post predicts.
   _wrap(RD, '_on_errand_failed',
      function(self)
         if self._sperf_v439_retired then
            _c439.retired_callbacks = _c439.retired_callbacks + 1
         end
      end, nil)
   log:always('PATCH v439_census INSTALLED (retired-director leak census; stock untouched)')
end

--------------------------------------------------------------------
-- V-440: every entity destroy runs every Inventory's empty
-- remove_storage path. empty_path counts destroys with NO membership
-- anywhere in that instance -- the suppressible class.
-- Oracle: under the materiality floor => BOM.
--------------------------------------------------------------------
local _c440 = { calls = 0, item_member = 0, storage_member = 0,
                empty_path = 0, stock_s = 0, class_s = 0, timed = 0, err = 0 }

local function _install_v440()
   local I = radiant.mods.require('stonehearth.services.server.inventory.inventory')
   assert(rawget(I, '_sperf_v440c') == nil, 'already censused')
   local d = debug.getinfo(I._on_destroy, 'S')
   assert(d.short_src:find('inventory', 1, true), '_on_destroy drifted')
   I._sperf_v440c = true
   local old = I._on_destroy
   -- G-553: the first form took t0 BEFORE the classifier, so wall_us
   -- was a ceiling for stock PLUS instrument. Attributed now: the
   -- classifier has its own wall, and stock's t0 is taken immediately
   -- before the original call with nothing in between.
   I._on_destroy = function(self, e)
      _c440.calls = _c440.calls + 1
      local tc = _clock and _clock() or nil
      pcall(function()
         local id = e.entity_id
         local item = self._sv._items[id] ~= nil
         local storage = self._storage_to_filter_fn[id] ~= nil
         if not storage and type(self._sv._storage) == 'table' then
            for _, bucket in pairs(self._sv._storage) do
               if bucket[id] then storage = true; break end
            end
         end
         if item then _c440.item_member = _c440.item_member + 1 end
         if storage then _c440.storage_member = _c440.storage_member + 1 end
         if not item and not storage then
            _c440.empty_path = _c440.empty_path + 1
         end
      end)
      local t0 = _clock and _clock() or nil
      if tc and t0 then _c440.class_s = _c440.class_s + (t0 - tc) end
      local r = { old(self, e) }
      if t0 then
         _c440.stock_s = _c440.stock_s + (_clock() - t0)
         _c440.timed = _c440.timed + 1
      end
      return unpack(r)
   end
   log:always('PATCH v440_census INSTALLED (pre-destroy fanout census; stock wall attributed, classifier walled separately)')
end

--------------------------------------------------------------------

local function _us(s) return math.floor(s * 1000000 + 0.5) end

--------------------------------------------------------------------
-- V-440 decisive leg (gate v440_ab, default OFF; G-553). A
-- deterministic 10k AB2BA over every real Inventory instance on the
-- pure empty path (a probe id absent from every map), timing the
-- clean STOCK _on_destroy body against the candidate early-out form
-- with event/map/return parity. Requires v440_census OFF so the
-- timed body is unwrapped stock.
--------------------------------------------------------------------
local function _run_v440_ab()
   local I = radiant.mods.require('stonehearth.services.server.inventory.inventory')
   assert(rawget(I, '_sperf_v440c') == nil,
      'v440_ab kraver v440_census AV (stockkroppen maste vara ren)')
   local d = debug.getinfo(I._on_destroy, 'S')
   assert(d.short_src:find('inventory', 1, true)
      and d.linedefined == 401 and d.lastlinedefined == 408,
      '_on_destroy drifted: ' .. tostring(d.linedefined) .. '-'
         .. tostring(d.lastlinedefined))
   assert(_clock, 'no raw clock')

   -- Candidate B: identical semantics whenever the id is present
   -- anywhere; early-out only when it is in neither the filter map nor
   -- any storage bucket. The gate performs the same two map tests
   -- G-553 predicts it must -- the A/B measures exactly what remains.
   local fixed = function(self, e)
      local id = e.entity_id
      if self._sv._items[id] then
         self:remove_item(id)
      end
      if self._storage_to_filter_fn[id] == nil then
         local member = false
         for _, storage in pairs(self._sv._storage) do
            if storage[id] then member = true; break end
         end
         if not member then return end
      end
      self:remove_storage(id)
   end

   -- Deterministic instance order: sorted player ids.
   local pids = {}
   for pid in pairs(stonehearth.inventory._sv.inventories) do
      pids[#pids + 1] = pid
   end
   table.sort(pids)
   local invs = {}
   for _, pid in ipairs(pids) do
      invs[#invs + 1] = stonehearth.inventory._sv.inventories[pid]
   end
   assert(#invs > 0, 'no inventories')

   -- Probe id provably absent from every map => pure empty path.
   local probe_id = 1999999999
   for _, inv in ipairs(invs) do
      assert(inv._sv._items[probe_id] == nil
         and inv._storage_to_filter_fn[probe_id] == nil, 'probe id occupied')
      for _, bucket in pairs(inv._sv._storage) do
         assert(bucket[probe_id] == nil, 'probe id in bucket')
      end
   end

   -- Parity instruments: the storage events must never fire on the
   -- empty path, and every map population must be untouched afterwards
   -- (mark_changed only runs inside branches those two guards prove
   -- untaken).
   local function snapshot()
      local s = {}
      for i, inv in ipairs(invs) do
         local buckets = 0
         for _, bucket in pairs(inv._sv._storage) do
            buckets = buckets + radiant.size(bucket)
         end
         s[i] = { items = radiant.size(inv._sv._items),
                  filters = radiant.size(inv._storage_to_filter_fn),
                  buckets = buckets }
      end
      return s
   end
   local snap = snapshot()
   local events = 0
   local listeners = {}
   for _, inv in ipairs(invs) do
      listeners[#listeners + 1] = radiant.events.listen(inv,
         'stonehearth:inventory:storage_removed', function() events = events + 1 end)
      listeners[#listeners + 1] = radiant.events.listen(inv,
         'stonehearth:inventory:storage_added', function() events = events + 1 end)
   end

   local e = { entity_id = probe_id }
   local N = 10000
   local stock = I._on_destroy
   local ret_parity = true
   local function arm(fn)
      local t0 = _clock()
      for _ = 1, N do
         for j = 1, #invs do
            local r = fn(invs[j], e)
            if r ~= nil then ret_parity = false end
         end
      end
      return _clock() - t0
   end
   -- AB2BA interleave.
   local a1 = arm(stock)
   local b1 = arm(fixed)
   local b2 = arm(fixed)
   local a2 = arm(stock)

   for _, l in ipairs(listeners) do l:destroy() end
   local after = snapshot()
   local parity = ret_parity
   for i = 1, #invs do
      if snap[i].items ~= after[i].items
            or snap[i].filters ~= after[i].filters
            or snap[i].buckets ~= after[i].buckets then
         parity = false
      end
   end

   log:always('V440AB FINAL clock=%s invs=%d n=%d a1_us=%d b1_us=%d b2_us=%d a2_us=%d events=%d parity=%s',
      _clock_name, #invs, N, _us(a1), _us(b1), _us(b2), _us(a2),
      events, parity and 'OK' or 'BRUTEN')
end

local function _report()
   log:always('V433CENSUS FINAL clock=%s activations=%d calls=%d reconsiders=%d same_state=%d edge_flips=%d state_unknown=%d wall_us=%d timed=%d err=%d',
      _clock_name, _c433.activations, _c433.calls, _c433.reconsiders, _c433.same_state,
      _c433.edge_flips, _c433.state_unknown, _us(_c433.wall_s), _c433.timed, _c433.err)
   log:always('V434CENSUS FINAL clock=%s activations=%d calls=%d post_latch=%d latch_sets=%d wall_us=%d timed=%d err=%d',
      _clock_name, _c434.activations, _c434.calls, _c434.post_latch, _c434.latch_sets,
      _us(_c434.wall_s), _c434.timed, _c434.err)
   log:always('V439CENSUS FINAL retirements=%d leaked_fullness=%d live_leases=%d retired_callbacks=%d err=%d',
      _c439.retirements, _c439.leaked_fullness, _c439.live_leases,
      _c439.retired_callbacks, _c439.err)
   log:always('V440CENSUS FINAL clock=%s calls=%d item_member=%d storage_member=%d empty_path=%d stock_us=%d class_us=%d timed=%d err=%d',
      _clock_name, _c440.calls, _c440.item_member, _c440.storage_member,
      _c440.empty_path, _us(_c440.stock_s), _us(_c440.class_s), _c440.timed, _c440.err)
end

function Census.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true

   local gates = {
      { gate = 'v433_census', fn = _install_v433 },
      { gate = 'v434_census', fn = _install_v434 },
      { gate = 'v439_census', fn = _install_v439 },
      { gate = 'v440_census', fn = _install_v440 },
   }
   local any = false
   for _, g in ipairs(gates) do
      if radiant.util.get_config(g.gate, false) == true then
         if not any then _pick_clock() end
         any = true
         local ok, err = pcall(g.fn)
         if not ok then
            log:always('PATCH %s SKIPPED err=%s', g.gate, tostring(err))
         end
      end
   end
   if any then
      -- v087 window baselines. The oracle's family regex only reads
      -- SUMMARY/FINAL tags, and every key present in the FINAL row
      -- must exist here too -- the first BASELINE-tagged short rows
      -- were invisible to it and each family read INCONCLUSIVE
      -- ("baseline missing before start").
      log:always('V433CENSUS SUMMARY clock=%s activations=0 calls=0 reconsiders=0 same_state=0 edge_flips=0 state_unknown=0 wall_us=0 timed=0 err=0', _clock_name)
      log:always('V434CENSUS SUMMARY clock=%s activations=0 calls=0 post_latch=0 latch_sets=0 wall_us=0 timed=0 err=0', _clock_name)
      log:always('V439CENSUS SUMMARY retirements=0 leaked_fullness=0 live_leases=0 retired_callbacks=0 err=0')
      log:always('V440CENSUS SUMMARY clock=%s calls=0 item_member=0 storage_member=0 empty_path=0 stock_us=0 class_us=0 timed=0 err=0', _clock_name)
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(_report)
      end)
   end

   -- G-553's decisive A/A/B rides completion so the world is settled;
   -- it needs the raw clock even when no census gate armed it.
   if radiant.util.get_config('v440_ab', false) == true then
      if not any then _pick_clock() end
      log:always('V440AB ARMED (10k AB2BA at benchmark completion)')
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         local ok, err = pcall(_run_v440_ab)
         if not ok then
            log:always('V440AB SKIPPED err=' .. tostring(err))
         end
      end)
   end
end

Census.counters = { c433 = _c433, c434 = _c434, c439 = _c439, c440 = _c440 }

return Census
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 92f928e0
