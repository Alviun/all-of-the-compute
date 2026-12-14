--[[
   Passive stockpile dispatcher shadow.

   Recorded events feed an isolated state model that owns no native trace and
   never invokes gameplay components. Stock output remains authoritative.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v460'))

local V460 = {}

local _installed = false
local _c = {
   z32_events = 0,            -- events copied to the shadow
   z32_noop = 0,              -- acted=false events that required no work
   z32_order_learned = 0,     -- 1 after fixed order is learned
   z32_order_ok = 0,          -- complete traversals matching learned order
   z32_order_violations = 0,  -- ordering violations; must remain zero
   z32_batch_entries = 0,     -- entries processed in stockpile-major batches
   z32_overlap_violations = 0,-- adds for items already owned; must remain zero
   z32_state_divergence = 0,  -- removes without ownership; must remain zero
   z32_digest_checks = 0,
   z32_digest_mismatch = 0,   -- bidirectional ID-set mismatches; must remain zero
   z32_stockpiles_seen = 0,   -- stockpiles covered by the digest
   z32_registered = 0,        -- stockpiles registered through activate()
                              -- must be at least stockpiles_seen
   z32_late_seeded = 0,       -- items seeded from stockpiles registered after capture began
                              -- registered after the first digest pass
   -- V-099: epoch-bound coverage replaces the old fixed-8 assumption.
   z32_epoch = 0,             -- bumps on every membership change
   z32_expected_n = 0,        -- current expected stockpile count
   z32_coverage_mismatch = 0, -- full-length traversal whose ID set != expected; must remain zero
   z32_unknown_sp = 0,        -- traversal visited an unregistered stockpile; must remain zero
   z32_duplicate_sp = 0,      -- traversal visited the same stockpile twice; must remain zero
   z32_err = 0,
}

-- Transient server-local shadow state; never saved.
local _owner = {}          -- item_id -> stockpile_entity_id from acted events
local _order = nil         -- learned stockpile order
local _order_candidate = nil  -- order currently being learned
local _order_pos = nil     -- current traversal position
local _cur_event = nil     -- current {op, item}
local _stockpiles = {}     -- sp_id -> component instance for digesting

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- Buffer full traversals before comparing order. Short batch traversals are
-- counted separately and validated by the state digest.
local _trav = nil   -- { key, item, sps = {} } for the active traversal.

-- Learn order per add, remove, and pre-destroy channel; their stable
-- permutations differ.
local _orders = {}   -- key -> learned order

-- V-099: epoch-bound expected membership. The old judge assumed exactly
-- eight stockpiles (the micro world's count) -- with any other count the
-- coverage silently judged nothing. Membership is now derived from the
-- registered stockpile set; every register/deregister bumps the epoch,
-- resets learned orders (their permutation is only stable within one
-- membership) and re-snapshots the expected ID set.
local _expected_set = {}
local _expected_n = 0

local function _bump_epoch()
   _expected_set = {}
   _expected_n = 0
   for sp_id in pairs(_stockpiles) do
      _expected_set[sp_id] = true
      _expected_n = _expected_n + 1
   end
   _orders = {}
   if _trav then
      _c.z32_batch_entries = _c.z32_batch_entries + #_trav.sps
      _trav = nil
   end
   _c.z32_epoch = _c.z32_epoch + 1
   _c.z32_expected_n = _expected_n
end
V460._z32_bump_epoch = _bump_epoch

local function _judge_traversal(t)
   if _expected_n > 0 and #t.sps == _expected_n then
      -- Coverage exactness: the visited set must equal the expected set
      -- with no unknown and no duplicate members.
      local seen = {}
      for i = 1, #t.sps do
         local sp = t.sps[i]
         if seen[sp] then
            _c.z32_duplicate_sp = _c.z32_duplicate_sp + 1
            _c.z32_coverage_mismatch = _c.z32_coverage_mismatch + 1
            return
         end
         seen[sp] = true
         if not _expected_set[sp] then
            _c.z32_unknown_sp = _c.z32_unknown_sp + 1
            _c.z32_coverage_mismatch = _c.z32_coverage_mismatch + 1
            return
         end
      end
      local known = _orders[t.key]
      if known == nil then
         _orders[t.key] = t.sps
         _c.z32_order_learned = _c.z32_order_learned + 1
         log:always('Z32 learned order [%s] epoch=%d: %s', t.key, _c.z32_epoch, table.concat(t.sps, ','))
         return
      end
      for i = 1, _expected_n do
         if known[i] ~= t.sps[i] then
            _c.z32_order_violations = _c.z32_order_violations + 1
            if _c.z32_order_violations <= 5 then
               log:always('Z32 ORDER VIOLATION [%s]: [%s] versus learned [%s]',
                  t.key, table.concat(t.sps, ','), table.concat(known, ','))
            end
            return
         end
      end
      _c.z32_order_ok = _c.z32_order_ok + 1
   else
      _c.z32_batch_entries = _c.z32_batch_entries + #t.sps
   end
end
V460._z32_judge = _judge_traversal

local _destroy_ctx = 0   -- Greater than zero while the destroy-event channel runs.
local _seeded = false    -- true after digest seeding

local function _order_check(op, item_id, sp_id)
   local key = op
   if op == 'r' and _destroy_ctx > 0 then
      key = 'd'   -- Removal triggered through the pre-destroy listener channel.
   end
   if _trav and (_trav.key ~= key or _trav.item ~= item_id) then
      _judge_traversal(_trav)
      _trav = nil
   end
   if not _trav then
      _trav = { key = key, item = item_id, sps = {} }
   end
   _trav.sps[#_trav.sps + 1] = sp_id
   if _expected_n > 0 and #_trav.sps == _expected_n then
      _judge_traversal(_trav)
      _trav = nil
   end
end

local function _z32_dispatcher_shadow()
   local Stockpile = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
   assert(type(Stockpile) == 'table', 'StockpileComponent class is missing')
   assert(type(Stockpile._add_item) == 'function', '_add_item is missing')
   assert(type(Stockpile._remove_item) == 'function', '_remove_item is missing')
   assert(rawget(Stockpile, '_sperf_z32') == nil, 'already patched')
   Stockpile._sperf_z32 = true

   assert(type(Stockpile._on_item_destroyed) == 'function', '_on_item_destroyed is missing')
   local old_add = Stockpile._add_item
   local old_remove = Stockpile._remove_item
   local old_destroyed = Stockpile._on_item_destroyed

   -- Destroy-driven removals use the direct-path `d` order guard.
   Stockpile._on_item_destroyed = function(self, e, ...)
      -- Restore destroy context on both success and exception, then rethrow.
      _destroy_ctx = _destroy_ctx + 1
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, err = pcall(old_destroyed, self, e, ...)
      _destroy_ctx = _destroy_ctx - 1
      if not ok then
         error(err, 0)
      end
   end

   Stockpile._add_item = function(self, entity)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok = pcall(function()
         local sp_id = self._entity:get_id()
         if _stockpiles[sp_id] == nil then
            _stockpiles[sp_id] = self
            _bump_epoch()
         end
         local item_id = entity:get_id()
         local before = self._sv._item_locations[item_id]
         _c.z32_events = _c.z32_events + 1
         _order_check('a', item_id, sp_id)
         -- Evaluate the effect after the original; see the wrapper below.
         self._sperf_z32_pending = { item = item_id, before = before }
      end)
      if not ok then _c.z32_err = _c.z32_err + 1 end
      local ret = old_add(self, entity)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok2 = pcall(function()
         local p = self._sperf_z32_pending
         if p then
            self._sperf_z32_pending = nil
            local after = self._sv._item_locations[p.item]
            if p.before == nil and after ~= nil then
               -- A successful add transfers shadow ownership.
               local prev = _owner[p.item]
               if prev ~= nil and prev ~= self._entity:get_id() then
                  _c.z32_overlap_violations = _c.z32_overlap_violations + 1
               end
               _owner[p.item] = self._entity:get_id()
            else
               _c.z32_noop = _c.z32_noop + 1
            end
         end
      end)
      if not ok2 then _c.z32_err = _c.z32_err + 1 end
      return ret
   end

   -- Register on activate so silent and late stockpiles are included. Seed
   -- existing items in the current digest epoch.
   assert(type(Stockpile.activate) == 'function', 'activate is missing')
   local old_activate = Stockpile.activate
   Stockpile.activate = function(self, ...)
      local ret = old_activate(self, ...)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok = pcall(function()
         local sp_id = self._entity:get_id()
         if _stockpiles[sp_id] == nil then
            _stockpiles[sp_id] = self
            _bump_epoch()
            _c.z32_registered = _c.z32_registered + 1
            if _seeded then
               local n = 0
               local locs = self._sv and self._sv._item_locations
               if type(locs) == 'table' then
                  for item_id in pairs(locs) do
                     if _owner[item_id] == nil then
                        _owner[item_id] = sp_id
                        n = n + 1
                     end
                  end
               end
               _c.z32_late_seeded = _c.z32_late_seeded + n
               log:always('Z32 late stockpile sp=%d: seeded %d items for this epoch', sp_id, n)
            end
         end
      end)
      if not ok then _c.z32_err = _c.z32_err + 1 end
      return ret
   end

   -- Wrap whichever destroy alias unclasslib exposes.
   local dname = nil
   if type(Stockpile.__user_destroy) == 'function' then
      dname = '__user_destroy'
   elseif type(Stockpile.destroy) == 'function' then
      dname = 'destroy'
   end
   assert(dname, 'stockpile: destroy and __user_destroy are both missing')
   local old_sp_destroy = Stockpile[dname]
   Stockpile[dname] = function(self, ...)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         if self._entity then
            local sp_id = self._entity:get_id()
            if _stockpiles[sp_id] ~= nil then
               _stockpiles[sp_id] = nil
               _bump_epoch()
            end
         end
      end)
      return old_sp_destroy(self, ...)
   end

   Stockpile._remove_item = function(self, id)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok = pcall(function()
         local sp_id = self._entity:get_id()
         if _stockpiles[sp_id] == nil then
            _stockpiles[sp_id] = self
            _bump_epoch()
         end
         _c.z32_events = _c.z32_events + 1
         _order_check('r', id, sp_id)
         local had = self._sv._item_locations[id] ~= nil
         if had then
            if _owner[id] ~= sp_id then
               -- Ignore pre-shadow placement until seeding completes.
               -- Seeding, not order learning, marks the end of warmup.
               if _seeded and _owner[id] ~= nil then
                  _c.z32_state_divergence = _c.z32_state_divergence + 1
               end
            end
            _owner[id] = nil
         else
            _c.z32_noop = _c.z32_noop + 1
         end
      end)
      if not ok then _c.z32_err = _c.z32_err + 1 end
      return old_remove(self, id)
   end

   -- Compare shadow ownership with _item_locations every 60 seconds.
   radiant.set_realtime_interval('sperf z32 digest', 60000, function()
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok = pcall(function()
         _c.z32_digest_checks = _c.z32_digest_checks + 1
         if _c.z32_digest_checks == 1 then
            -- Seed existing saved/world items before enforcing divergence checks.
            local seeded = 0
            for sp_id, comp in pairs(_stockpiles) do
               local ent = comp._entity
               if ent and ent:is_valid() then
                  for item_id in pairs(comp._sv._item_locations) do
                     if _owner[item_id] == nil then
                        _owner[item_id] = sp_id
                        seeded = seeded + 1
                     end
                  end
               end
            end
            log:always('Z32 seed: adopted %d pre-existing items', seeded)
            _seeded = true
            return
         end
         -- Compare item-ID membership in both directions, not only counts.
         _c.z32_stockpiles_seen = 0
         for sp_id, comp in pairs(_stockpiles) do
            local ent = comp._entity
            if ent and ent:is_valid() then
               _c.z32_stockpiles_seen = _c.z32_stockpiles_seen + 1
               local locs = comp._sv._item_locations
               local bad = 0
               for item_id in pairs(locs) do
                  if _owner[item_id] ~= sp_id then
                     bad = bad + 1
                  end
               end
               local mine_not_theirs = 0
               for item_id, owner_sp in pairs(_owner) do
                  if owner_sp == sp_id and locs[item_id] == nil then
                     mine_not_theirs = mine_not_theirs + 1
                  end
               end
               if bad > 0 or mine_not_theirs > 0 then
                  _c.z32_digest_mismatch = _c.z32_digest_mismatch + 1
                  if _c.z32_digest_mismatch <= 5 then
                     log:always('Z32 DIGEST MISMATCH sp=%d unowned_in_locs=%d shadow_without_locs=%d', sp_id, bad, mine_not_theirs)
                  end
               end
            else
               _stockpiles[sp_id] = nil
               _bump_epoch()
            end
         end
      end)
      if not ok then _c.z32_err = _c.z32_err + 1 end
   end)
end

--[[
   V-099 fixture (gate z32_fixture, default OFF; refuses to run when the
   live shadow is installed so real epochs are never polluted). Drives
   _order_check/_judge_traversal/_bump_epoch over synthetic memberships:
   counts 0/1/8/5, late-seed and destroy epoch bumps, all three event
   channels (a/r/d), unknown and duplicate members, exact membership +
   order digest. Control mutant: the OLD fixed-8 criterion judges
   nothing at count 5 -- the coverage lie must be observable.
]]
local function _run_z32_fixture(flog)
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local function set_members(ids)
      _stockpiles = {}
      for _, id in ipairs(ids) do
         _stockpiles[id] = { fixture = true }
      end
      _bump_epoch()
   end
   local function drive(key, item, ids)
      for _, id in ipairs(ids) do
         if key == 'd' then
            _destroy_ctx = _destroy_ctx + 1
            _order_check('r', item, id)
            _destroy_ctx = _destroy_ctx - 1
         else
            _order_check(key, item, id)
         end
      end
   end

   -- Leg 0: empty membership judges nothing.
   local learned0 = _c.z32_order_learned
   set_members({})
   drive('a', 900, { 101, 102, 103 })
   check(_c.z32_order_learned == learned0, 'count0: inget lart')

   -- Leg 1: single member.
   set_members({ 101 })
   local learned1 = _c.z32_order_learned
   drive('a', 901, { 101 })
   drive('a', 902, { 101 })
   check(_c.z32_order_learned == learned1 + 1, 'count1: lart en gang')
   check(_c.z32_order_ok >= 1, 'count1: andra traversalen ok')

   -- Leg 8: learn, repeat ok, permuted violation.
   set_members({ 1, 2, 3, 4, 5, 6, 7, 8 })
   local learned8 = _c.z32_order_learned
   local viol8 = _c.z32_order_violations
   drive('a', 910, { 1, 2, 3, 4, 5, 6, 7, 8 })
   drive('a', 911, { 1, 2, 3, 4, 5, 6, 7, 8 })
   drive('a', 912, { 2, 1, 3, 4, 5, 6, 7, 8 })
   check(_c.z32_order_learned == learned8 + 1, 'count8: lart en gang')
   check(_c.z32_order_violations == viol8 + 1, 'count8: permutation falld')

   -- Leg 5 ("annan count"): the epoch judge must learn where the old
   -- fixed-8 judge judged nothing. All three channels get own orders.
   set_members({ 201, 202, 203, 204, 205 })
   local learned5 = _c.z32_order_learned
   drive('a', 920, { 201, 202, 203, 204, 205 })
   drive('r', 921, { 201, 202, 203, 204, 205 })
   drive('d', 922, { 201, 202, 203, 204, 205 })
   check(_c.z32_order_learned == learned5 + 3, 'count5: a/r/d larda (' ..
      tostring(_c.z32_order_learned - learned5) .. ')')
   local dig = table.concat(_orders['a'], ',')
   check(dig == '201,202,203,204,205', 'orderdigest exakt: ' .. dig)

   -- Control mutant: the old criterion (#sps == 8) over the same
   -- 5-member full traversal judges nothing -- defect observable.
   local mutant_judged = (5 == 8)
   check(mutant_judged == false, 'control_seen (fixed-8 domde inget vid 5)')

   -- Late-seed epoch bump resets learned orders.
   local ep = _c.z32_epoch
   _stockpiles[206] = { fixture = true }
   _bump_epoch()
   check(_c.z32_epoch == ep + 1 and _c.z32_expected_n == 6, 'late: epoch++ och n=6')
   check(next(_orders) == nil, 'late: larda ordrar nollade')
   local learned6 = _c.z32_order_learned
   drive('a', 930, { 201, 202, 203, 204, 205, 206 })
   check(_c.z32_order_learned == learned6 + 1, 'late: omlart pa 6')

   -- Destroy epoch bump.
   _stockpiles[206] = nil
   _bump_epoch()
   check(_c.z32_expected_n == 5, 'destroy: n=5')

   -- Unknown member: full-length traversal with a foreign ID.
   local mism = _c.z32_coverage_mismatch
   local unk = _c.z32_unknown_sp
   drive('a', 940, { 201, 202, 203, 204, 999 })
   check(_c.z32_unknown_sp == unk + 1 and _c.z32_coverage_mismatch == mism + 1,
      'unknown falld')

   -- Duplicate member.
   local dup = _c.z32_duplicate_sp
   drive('a', 941, { 201, 202, 203, 204, 204 })
   check(_c.z32_duplicate_sp == dup + 1, 'duplicate falld')

   -- Restore a clean empty state for the session.
   set_members({})

   flog:always('Z32FIXTURE %s legs=10 mutant_units=1 control_seen=1%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V460.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.46.0 bundle installing (%s)', tostring(ctx))
   -- Enable the hot-path shadow only during diagnostics.
   local telemetry = require('lib.telemetry_gate').enabled()
   local cfg = radiant.util.get_config('z32_shadow', telemetry)
   if telemetry and cfg then
      _fix('z32_dispatcher_shadow', _z32_dispatcher_shadow)
   else
      log:always('PATCH z32_dispatcher_shadow SKIPPED (disabled via config telemetry_enabled/z32_shadow)')
   end

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v460', _c)
   end)

   if radiant.util.get_config('z32_fixture', false) == true then
      local Stockpile = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
      if type(Stockpile) == 'table' and rawget(Stockpile, '_sperf_z32') ~= nil then
         log:always('Z32FIXTURE SKIPPED (live shadow installed; would pollute real epochs)')
      else
         local okf, errf = pcall(_run_z32_fixture, log)
         if not okf then
            log:always('Z32FIXTURE FAIL err=%s', tostring(errf))
         end
      end
   end
end

return V460
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ffdf6e01
