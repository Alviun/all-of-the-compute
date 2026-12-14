--[[
   V-078 dynamic-eligibility registry -- DESIGN UNIT ONLY (gate
   v078_cell; no live wiring exists and none is installed here).
   Contract (C-254): a static feed gate is forbidden --
   worker_required_job, owner, work-player and options can all mutate
   while the task lives, so the registry must prove EXACT feed/unfeed/
   reconsider ordering over every mutation class before any TaskFeeder
   wiring can be contracted.

   The unit models the transform task group's feeding decisions:
     - eligible(worker) is a seam (the live form would be the same
       job-URI check can_transform_with reads,
       transform_component.lua:219-235).
     - feed/unfeed/reconsider are seams recording exact call order.
   Ordering contracts proven by the cell:
     1. initial start feeds eligible workers in group order, skipping
        ineligible ones WITHOUT holes in the order;
     2. a job change ineligible->eligible feeds exactly once and
        reconsiders the worker; eligible->ineligible unfeeds exactly
        once; a no-change verdict does nothing;
     3. a required-job mutation re-evaluates ALL workers in group
        order, producing exactly the delta feeds/unfeeds;
     4. worker removal unfeeds only if fed, and forgets state;
     5. idempotence: repeated identical events never double-feed;
     6. destroy unfeeds every fed worker in group order and empties
        the registry.
]]

local V078 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v078'))
local _installed = false

function V078._mk_registry(deps)
   local reg = {
      order = {},      -- worker ids in add order
      workers = {},    -- id -> worker
      fed = {},        -- id -> true
   }
   local function set_fed(id, worker, want)
      if want and not reg.fed[id] then
         reg.fed[id] = true
         deps.feed(worker)
         deps.reconsider(worker)
      elseif not want and reg.fed[id] then
         reg.fed[id] = nil
         deps.unfeed(worker)
      end
   end
   function reg:add_worker(worker)
      local id = worker.id
      if self.workers[id] then
         return   -- idempotent
      end
      self.workers[id] = worker
      self.order[#self.order + 1] = id
      set_fed(id, worker, deps.eligible(worker) == true)
   end
   function reg:remove_worker(worker)
      local id = worker.id
      if not self.workers[id] then
         return
      end
      set_fed(id, worker, false)
      self.workers[id] = nil
      for i, oid in ipairs(self.order) do
         if oid == id then
            table.remove(self.order, i)
            break
         end
      end
   end
   function reg:job_changed(worker)
      local id = worker.id
      if not self.workers[id] then
         return
      end
      set_fed(id, worker, deps.eligible(worker) == true)
   end
   function reg:required_job_changed()
      for _, id in ipairs(self.order) do
         local w = self.workers[id]
         set_fed(id, w, deps.eligible(w) == true)
      end
   end
   function reg:destroy()
      for _, id in ipairs(self.order) do
         local w = self.workers[id]
         if w and self.fed[id] then
            self.fed[id] = nil
            deps.unfeed(w)
         end
      end
      self.order = {}
      self.workers = {}
   end
   return reg
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local calls = {}
   local elig = {}
   local deps = {
      eligible = function(w) return elig[w.id] end,
      feed = function(w) calls[#calls + 1] = 'feed:' .. w.id end,
      unfeed = function(w) calls[#calls + 1] = 'unfeed:' .. w.id end,
      reconsider = function(w) calls[#calls + 1] = 'rec:' .. w.id end,
   }
   local reg = V078._mk_registry(deps)
   local w1, w2, w3 = { id = 'w1' }, { id = 'w2' }, { id = 'w3' }

   -- Arm 1: initial adds in order; only eligible fed, order preserved.
   elig.w1, elig.w2, elig.w3 = true, false, true
   reg:add_worker(w1)
   reg:add_worker(w2)
   reg:add_worker(w3)
   check(table.concat(calls, ',') == 'feed:w1,rec:w1,feed:w3,rec:w3',
      'arm1: initial feed i grupporder, ineligible skippad (' .. table.concat(calls, ',') .. ')')

   -- Arm 2: job change makes w2 eligible -> exactly one feed+rec;
   -- makes w1 ineligible -> exactly one unfeed; no-change is silent.
   calls = {}
   elig.w2 = true
   reg:job_changed(w2)
   elig.w1 = false
   reg:job_changed(w1)
   reg:job_changed(w3)   -- unchanged eligible: nothing
   check(table.concat(calls, ',') == 'feed:w2,rec:w2,unfeed:w1',
      'arm2: jobbyte ger exakt delta (' .. table.concat(calls, ',') .. ')')

   -- Arm 3: required-job mutation re-evaluates ALL in group order.
   calls = {}
   elig.w1, elig.w2, elig.w3 = true, false, true
   reg:required_job_changed()
   check(table.concat(calls, ',') == 'feed:w1,rec:w1,unfeed:w2',
      'arm3: kravmutation ger delta i grupporder (' .. table.concat(calls, ',') .. ')')

   -- Arm 4: removal unfeeds only fed workers and forgets state.
   calls = {}
   reg:remove_worker(w2)   -- not fed -> silent
   reg:remove_worker(w1)   -- fed -> unfeed
   check(table.concat(calls, ',') == 'unfeed:w1',
      'arm4: removal unfeedar endast fedda (' .. table.concat(calls, ',') .. ')')
   check(reg.workers.w1 == nil and reg.workers.w2 == nil,
      'arm4b: staten glomd')

   -- Arm 5: idempotence -- re-add of live worker and repeated job
   -- events never double-feed.
   calls = {}
   reg:add_worker(w3)      -- already present
   reg:job_changed(w3)     -- still eligible
   reg:job_changed(w3)
   check(#calls == 0, 'arm5: idempotent (' .. table.concat(calls, ',') .. ')')

   -- Arm 6: destroy unfeeds every fed worker in order and empties.
   calls = {}
   elig.w1 = true
   reg:add_worker(w1)
   reg:destroy()
   check(table.concat(calls, ',') == 'feed:w1,rec:w1,unfeed:w3,unfeed:w1',
      'arm6: destroy unfeedar i grupporder + tomt (' .. table.concat(calls, ',') .. ')')
   check(#reg.order == 0 and next(reg.workers) == nil,
      'arm6b: registryn tom')

   log:always('V078CELL %s arms=6 (designenhet; ingen live-wiring)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

--[[
   LIVE WIRING v2 (gate v078_fix, default ON per the C-545 release
   decision, G-622-approved; explicit false is the kill switch. G-409 composition
   contract): V-078 installs LAST over the KNOWN composed TaskFeeder
   chain -- V-180 owns _unfeed (worker-removed repair,
   _sperf_old__unfeed saved), V-060 in v591_wins owns _feed+_unfeed
   (disabled-worker skip + _sperf_fed markers), v590 may wrap _feed
   above that. The preflight accepts EXACTLY two states: the full
   known chain (V-060 sentinel + V-180 saved original) or pure stock
   (vanilla mode, both slots at their stock lines); any other mixture
   is unknown/3P and the install goes stock (fail-open).

   Composition semantics:
     - our feed gate wraps the CURRENT top and delegates DOWN the
       chain -- V-060's disabled-worker skip and _sperf_fed marking
       still apply to every feed we let through, including late
       feeds;
     - a worker we skip is never marked _sperf_fed, so V-060's OWN
       unfeed machinery already treats it as never-fed -- our unfeed
       wrap only tears down our registration and ALWAYS delegates;
     - NO polling authority (G-409): eligibility flips arrive through
       stonehearth:job_changed; requirement mutation recreates the
       task in every first-party path (_set_transformable ->
       _create_transform_tasks) which destroys this feeder entirely.
   Transactional ownership (G-409): the job listener is armed BEFORE
   the record commits (listen-throw -> normal feed, nothing leaked);
   late-feed delegates FIRST and removes the registration only on
   success (a throw keeps it armed for retry); teardown keeps the
   record when a destroy throws (loud counter, retried at feeder
   destroy) -- never an unowned live handle.
]]

local _c = { fed_normal = 0, gated_skips = 0, late_feeds = 0,
             recheck_feeds = 0, failopen = 0, err = 0 }
V078.counters = _c

local ACTS = {
   ['stonehearth_ace:transform_entity'] = true,
   ['stonehearth_ace:transform_entity_with_ingredient'] = true,
}

-- Seam for the cell.
V078._deps = {
   listen = function(obj, ev, cb) return radiant.events.listen(obj, ev, cb) end,
}

local _dbg = nil
local function DBG(fmt, ...)
   if _dbg == nil then
      _dbg = radiant.util.get_config('v078_debug', false) == true
   end
   if _dbg then
      log:always('V078DBG ' .. fmt, ...)
   end
end
V078._DBG = DBG

local function _eligible(task, worker)
   DBG('elig-enter')
   local args = task:get_args()
   local item = args and args.item
   if not item or not item.is_valid or not item:is_valid() then
      return nil   -- fail-open
   end
   local tc = item:get_component('stonehearth_ace:transform')
   if not tc or type(tc.can_transform_with) ~= 'function' then
      return nil   -- fail-open
   end
   DBG('elig-call item=%d worker=%d', item:get_id(), worker:get_id())
   local v = tc:can_transform_with(worker) and true or false
   DBG('elig-exit %s', tostring(v))
   return v
end
V078._eligible = _eligible

-- G-424/readback: a persistently failing listener destroy must never
-- leave an UNOWNED handle on a dying feeder -- such records move to a
-- module-owned retry store that keeps retrying until destroy succeeds.
local _orphans = {}
local _orphan_timer = nil
V078._orphans = _orphans

function V078._orphan_sweep()
   for i = #_orphans, 1, -1 do
      local r = _orphans[i]
      local okD = pcall(function() r.listener:destroy() end)
      if okD then
         table.remove(_orphans, i)
      end
   end
   _c.orphans = #_orphans
   if #_orphans == 0 and _orphan_timer then
      _orphan_timer:destroy()
      _orphan_timer = nil
   end
end

local function _orphan_add(rec)
   _orphans[#_orphans + 1] = rec
   _c.orphans = #_orphans
   log:always('V078 ORPHAN: lyssnare flyttad till retrystoren (%d agda)', #_orphans)
   if not _orphan_timer then
      pcall(function()
         _orphan_timer = radiant.set_realtime_interval('sperf v078 orphan retry',
            30000, function() V078._orphan_sweep() end)
      end)
   end
end

-- Transactional teardown (G-409): the record is removed ONLY when the
-- listener destroy succeeded; a throwing destroy keeps ownership
-- (loud counter) and the next teardown attempt retries.
local function _reg_teardown(feeder, id)
   local p = feeder._sperf_v078p
   local r = p and p[id]
   if not r then
      return true
   end
   if r.listener then
      local okD = pcall(function() r.listener:destroy() end)
      if not okD then
         _c.teardown_fail = (_c.teardown_fail or 0) + 1
         log:always('V078 TEARDOWN-FEL: lyssnaren kvar for retry (worker=%s, %d)',
            tostring(id), _c.teardown_fail)
         return false
      end
   end
   p[id] = nil
   return true
end

-- Item -> feeders reverse map for option-mutation re-eval. 2P-fixture
-- lesson (boot 4c): entity REFERENCES are fresh wrapper tables per
-- get_args() call, so the outer key is the entity ID (number); the
-- inner feeder set stays weak so entries release with the feeders.
-- Empty sets are pruned on lookup.
local _item_feeders = {}
V078._item_feeders = _item_feeders

function V078._feeders_for_id(item_id)
   local set = _item_feeders[item_id]
   if set and next(set) == nil then
      _item_feeders[item_id] = nil
      return nil
   end
   return set
end
-- Weak set of feeders that ever owned a registration (freeze census).
local _live_feeders = setmetatable({}, { __mode = 'k' })

-- Fullrevision fix: whether the delegate ACTUALLY fed. In the V-060
-- chain, v591's _feed early-returns for a work-order-disabled worker
-- and only a real feed sets _sperf_fed[id] -- so with the chain
-- present, that marker is the truth and an unconditional fed=true
-- commit would lie for exactly those workers. Pure stock has no gate
-- (and no marker), so there the delegate always feeds.
V078._chain = false
local function _delegate_fed(feeder, worker)
   if not V078._chain then
      return true
   end
   local fed = false
   pcall(function()
      local id = worker:get_id()
      fed = (feeder._sperf_fed and feeder._sperf_fed[id]) == true
   end)
   return fed
end
V078._delegate_fed = _delegate_fed

-- C-369 TWO-WAY REGISTRY: every transform-worker pair is OWNED with
-- state fed/unfed for the feeder's lifetime. The per-worker listener
-- drives BOTH directions (ineligible->eligible feeds, eligible->
-- ineligible unfeeds via the V-060/V-180 chain, whose pending-unfeed
-- semantics stay authoritative). Initially eligible workers register
-- too (C-369: they were previously never registered at all).
function V078._wrap_feed(old_feed, old_unfeed)
   return function(self, worker)
      DBG('feed-enter')
      local gated = false
      -- G-424: a pair's fed=true is committed ONLY after the delegated
      -- old_feed returns. rec_commit carries the record whose state
      -- flips on success; a throwing delegate leaves fed=false with the
      -- listener armed for retry.
      local rec_commit = nil
      local okS = pcall(function()
         if not worker or not worker.is_valid or not worker:is_valid() then
            return
         end
         local task = self._task
         local act = task and type(task.get_activity) == 'function'
            and task:get_activity()
         if not act or not ACTS[act] then
            return
         end
         local id = worker:get_id()
         -- A worker with the action already present (pending unfeed
         -- dance :85-87) always goes stock: existing actions are
         -- never gated. G-424 exact pending-cancel: the stock feed
         -- cancels the pending removal, so an OWNED pair must read
         -- fed=true again -- committed after the delegate succeeds.
         if self._workers_pending_unfeed and self._workers_pending_unfeed[id] then
            local p0 = self._sperf_v078p
            rec_commit = p0 and p0[id]
            return
         end
         local elig = _eligible(task, worker)
         if elig == nil then
            _c.failopen = _c.failopen + 1
            return
         end
         -- Record the item->feeder edge for option-mutation re-eval
         -- (keyed by entity ID -- wrapper identity is unstable).
         pcall(function()
            local item = task:get_args().item
            if item then
               local iid = item:get_id()
               local set = _item_feeders[iid]
               if not set then
                  set = setmetatable({}, { __mode = 'k' })
                  _item_feeders[iid] = set
               end
               set[self] = true
            end
         end)
         local p = self._sperf_v078p
         local rec = p and p[id]
         if rec then
            -- Already owned: an eligible pair feeds through stock
            -- below (fed commits on success); a gated attempt means
            -- no action was added, so fed=false is the truth.
            if elig then
               rec_commit = rec
            else
               rec.fed = false
               gated = true
               _c.gated_skips = _c.gated_skips + 1
            end
            return
         end
         -- G-409 transactional arm order: the listener is created
         -- FIRST; only a live handle commits the record. A listen
         -- throw leaves nothing behind and the worker feeds normally
         -- when eligible (pure stock on the throw path). The record
         -- commits with fed=false; success below flips it (G-424).
         rec = { worker = worker, fed = false }
         local listener = V078._deps.listen(worker, 'stonehearth:job_changed', function()
            local okL = pcall(function()
               local p2 = self._sperf_v078p
               if not p2 or p2[id] ~= rec then
                  return
               end
               if not (worker.is_valid and worker:is_valid()) then
                  return
               end
               V078._reeval(self, id, rec, task, old_feed, old_unfeed)
            end)
            if not okL then _c.err = _c.err + 1 end
         end)
         rec.listener = listener
         self._sperf_v078p = self._sperf_v078p or {}
         self._sperf_v078p[id] = rec
         _live_feeders[self] = true
         if elig then
            rec_commit = rec
         else
            gated = true
            _c.gated_skips = _c.gated_skips + 1
         end
      end)
      if not okS then
         _c.err = _c.err + 1
         gated = false
      end
      if gated then
         DBG('feed-exit gated')
         return
      end
      _c.fed_normal = _c.fed_normal + 1
      DBG('feed-delegate-enter')
      local r = old_feed(self, worker)
      DBG('feed-delegate-exit')
      if rec_commit then
         -- Bound commit: only a delegate that REALLY fed flips the
         -- state (the V-060 gate finding from the full review).
         rec_commit.fed = _delegate_fed(self, worker)
      end
      return r
   end
end

-- One pair re-evaluation: drives the exact delta through the chain.
function V078._reeval(feeder, id, rec, task, old_feed, old_unfeed)
   DBG('reeval-enter id=%s', tostring(id))
   local elig = _eligible(task, rec.worker)
   if elig == nil then
      _c.failopen = _c.failopen + 1
      return
   end
   if elig and not rec.fed then
      old_feed(feeder, rec.worker)
      -- Bound commit (same V-060-gate truth as the main path): a
      -- disabled worker's late feed is gated below us and must not
      -- read fed=true; the pair stays armed and V-060's own enable
      -- branch re-feeds it through this wrap when the gate lifts.
      rec.fed = _delegate_fed(feeder, rec.worker)
      if rec.fed then
         _c.late_feeds = _c.late_feeds + 1
      else
         _c.gated_late = (_c.gated_late or 0) + 1
      end
   elseif not elig and rec.fed then
      old_unfeed(feeder, rec.worker)
      rec.fed = false
      _c.live_unfeeds = (_c.live_unfeeds or 0) + 1
   end
end

-- Composition (G-409): V-060's _sperf_fed machinery below us already
-- treats a never-fed worker correctly on unfeed -- we ALWAYS delegate
-- down the chain. C-369 two-way form: the registration is KEPT (state
-- flips to unfed) so a later eligible-flip can re-feed; ownership ends
-- only at feeder destroy.
function V078._wrap_unfeed(old_unfeed)
   return function(self, worker, ...)
      -- G-424: delegate FIRST -- a throwing old_unfeed leaves the
      -- action live, so the state must keep saying fed=true.
      local r = old_unfeed(self, worker, ...)
      pcall(function()
         if worker and worker.is_valid and worker:is_valid()
            and self._sperf_v078p then
            local rec = self._sperf_v078p[worker:get_id()]
            if rec then
               rec.fed = false
            end
         end
      end)
      return r
   end
end

function V078._wrap_destroy(old_destroy)
   return function(self, ...)
      pcall(function()
         local p = self._sperf_v078p
         if p then
            for id in pairs(p) do
               if not _reg_teardown(self, id) and not _reg_teardown(self, id) then
                  -- G-424/readback: the feeder is dying, so a second
                  -- failure moves the record to the module-owned
                  -- retry store -- never an unowned live handle.
                  local r = p[id]
                  p[id] = nil
                  if r then _orphan_add(r) end
               end
            end
         end
         -- G-602 blocker 1: the reverse item->feeder map kept the
         -- dying feeder's edge and, worse, the strong numeric outer
         -- bucket forever when no later option mutation ever looked
         -- it up. Remove this feeder from every bucket and delete
         -- buckets that end up empty.
         for iid, set in pairs(_item_feeders) do
            if set[self] then
               set[self] = nil
            end
            if next(set) == nil then
               _item_feeders[iid] = nil
            end
         end
      end)
      return old_destroy(self, ...)
   end
end

-- G-424 atomic install: BOTH hook families preflight before either
-- commits; a late commit failure rolls the first family back so no
-- partial installation can survive an options-wing fault.
function V078._atomic_install(parts)
   parts.preflight_a()
   parts.preflight_b()
   parts.commit_a()
   local ok, err = pcall(parts.commit_b)
   if not ok then
      pcall(parts.rollback_a)
      error('commit_b: ' .. tostring(err), 0)
   end
end

local function _install_live()
   local TF = radiant.mods.require('stonehearth.services.server.tasks.task_feeder')
   assert(type(TF) == 'table', 'TaskFeeder saknas')
   assert(rawget(TF, '_sperf_v078') == nil, 'already patched')
   local fd, uf, ds = TF._feed, TF._unfeed, TF.destroy
   assert(type(fd) == 'function' and type(uf) == 'function'
      and type(ds) == 'function', 'TaskFeeder-form driftad')
   -- G-409 COMPOSITION PREFLIGHT: exactly two accepted states.
   --   A) The full known chain: V-060 active (sentinel _sperf_v060)
   --      with V-180's saved stock _unfeed present -- the current
   --      _feed/_unfeed tops are OUR OWN modules' wraps and delegate
   --      correctly (their bodies live in aoc/patches).
   --   B) Pure stock (vanilla mode): both slots at their stock lines.
   -- Anything else is an unknown/3P mixture -> stock (fail-open).
   local chain = rawget(TF, '_sperf_v060') == true
      and type(rawget(TF, '_sperf_old__unfeed')) == 'function'
   V078._chain = chain
   -- G-611: full normalized d.source instead of broad short_src
   -- substrings -- a foreign file merely NAMED like an owner can
   -- never pass. Helpers shared by BOTH branches, so they live above the
   -- branch (2026-09-02: declared inside `if chain` they were nil globals
   -- in the pure-stock branch and the install fell to SKIPPED; offline
   -- control tools/tests/v078_stock_branch.test.lua).
   local function _fsrc(fn2)
      local dd = debug.getinfo(fn2, 'S')
      return tostring(dd.source):gsub('^@', ''):gsub('\\', '/'):lower(), dd
   end
   local function _ends(s, sfx) return s:sub(-#sfx) == sfx end
   if chain then
      -- C-369: the broad aoc/patches attest is replaced by the EXACT
      -- known chain: _feed top is v591_wins (:211); _unfeed top is
      -- v591_wins' own wrap (:226-259, delegating down to v180_wins'
      -- wrap over the saved stock) or v180_wins directly when v591's
      -- unfeed leg is off; the optional v590 profiler wrap is the only
      -- other accepted top. Any other AOC/3P owner -> stock.
      local fsrc = _fsrc(fd)
      local usrc = _fsrc(uf)
      assert((_ends(fsrc, 'aoc/patches/v591_wins.lua')
              or _ends(fsrc, 'aoc/patches/v590_luaprof.lua'))
         and (_ends(usrc, 'aoc/patches/v180_wins.lua')
              or _ends(usrc, 'aoc/patches/v591_wins.lua')
              or _ends(usrc, 'aoc/patches/v590_luaprof.lua')),
         'kedjeform okand: _feed=' .. fsrc .. ' _unfeed=' .. usrc)
   else
      local d1src, d1 = _fsrc(fd)
      assert(_ends(d1src, 'services/server/tasks/task_feeder.lua')
         and d1.linedefined == 75 and d1.lastlinedefined == 93,
         '_feed driftad/3P: ' .. d1src .. ':' .. tostring(d1.linedefined))
      local d2src, d2 = _fsrc(uf)
      assert(_ends(d2src, 'services/server/tasks/task_feeder.lua')
         and d2.linedefined == 95 and d2.lastlinedefined == 119,
         '_unfeed driftad/3P: ' .. tostring(d2.linedefined))
   end
   -- C-369 options generation: after a SUCCESSFUL first-party
   -- set_transform_option/add_option_overrides (transform_component
   -- :245-250 / :300-305; both invalidate _compiled_options without
   -- recreating tasks), every registered pair on that item re-evals in
   -- registration order. Unknown/direct/3P mutation stays fail-open.
   -- G-424 ATOMIC INSTALL: the options wing preflights BEFORE the
   -- TaskFeeder family commits; any fault leaves BOTH families stock
   -- (the whole install aborts loudly, never a partial state).
   local TC, oldSet, oldAdd
   local function lockT(name, lo, hi)
      local fn2 = TC[name]
      assert(type(fn2) == 'function', name .. ' saknas')
      -- G-611: full d.source for the options wing too.
      local d2 = debug.getinfo(fn2, 'S')
      local s2 = tostring(d2.source):gsub('^@', ''):gsub('\\', '/'):lower()
      local sfx = 'components/transform/transform_component.lua'
      assert(s2:sub(-#sfx) == sfx
         and d2.linedefined == lo and d2.lastlinedefined == hi,
         name .. ' driftad: ' .. s2 .. ':' .. tostring(d2.linedefined))
      return fn2
   end
   V078._atomic_install({
      preflight_a = function()
         -- TaskFeeder form already asserted above (chain/stock gate).
      end,
      preflight_b = function()
         TC = radiant.mods.require('stonehearth_ace.components.transform.transform_component')
         assert(type(TC) == 'table', 'TransformComponent saknas')
         assert(rawget(TC, '_sperf_v078o') == nil, 'options already wrapped')
         oldSet = lockT('set_transform_option', 245, 250)
         oldAdd = lockT('add_option_overrides', 300, 305)
      end,
      commit_a = function()
         TF._sperf_v078 = true
         TF._sperf_v078_old_feed = fd
         TF._sperf_v078_old_unfeed = uf
         TF._feed = V078._wrap_feed(fd, uf)
         TF._unfeed = V078._wrap_unfeed(uf)
         TF.destroy = V078._wrap_destroy(ds)
      end,
      commit_b = function()
         TC._sperf_v078o = true
         local function reeval_item(item)
            local okI, iid = pcall(function() return item:get_id() end)
            local set = okI and V078._feeders_for_id(iid) or nil
            if not set then return end
            for feeder in pairs(set) do
               local okR = pcall(function()
                  local p = feeder._sperf_v078p
                  local task = feeder._task
                  if p and task then
                     for id, rec in pairs(p) do
                        if rec.worker and rec.worker.is_valid and rec.worker:is_valid() then
                           V078._reeval(feeder, id, rec, task, fd, uf)
                        end
                     end
                     _c.option_reevals = (_c.option_reevals or 0) + 1
                  end
               end)
               if not okR then _c.err = _c.err + 1 end
            end
         end
         TC.set_transform_option = function(self, ...)
            local r = oldSet(self, ...)
            pcall(reeval_item, self._entity)
            return r
         end
         TC.add_option_overrides = function(self, ...)
            local r = oldAdd(self, ...)
            pcall(reeval_item, self._entity)
            return r
         end
      end,
      rollback_a = function()
         TF._feed = fd
         TF._unfeed = uf
         TF.destroy = ds
         TF._sperf_v078 = nil
         TF._sperf_v078_old_feed = nil
         TF._sperf_v078_old_unfeed = nil
      end,
   })
   log:always('V078 optionsving ARMAD (set_transform_option/add_option_overrides -> par-reeval; atomisk med feedergaten)')
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v078', _c)
   end)
   -- Twin-boot freeze digest (rides the synchronous window end): the
   -- registry census -- feeders, pairs, fed/unfed split and a sorted
   -- state digest -- for exact fix-on/fix-off comparison.
   local sp = rawget(_G, 'aoc')
   if sp then
      sp.benchmark_window_cbs = sp.benchmark_window_cbs or {}
      table.insert(sp.benchmark_window_cbs, function(phase)
         if phase ~= 'end' then return end
         pcall(function()
            local feeders, pairs_n, fed_n = 0, 0, 0
            local parts = {}
            for feeder in pairs(_live_feeders or {}) do
               feeders = feeders + 1
               local p = feeder._sperf_v078p
               if p then
                  for id, rec in pairs(p) do
                     pairs_n = pairs_n + 1
                     if rec.fed then fed_n = fed_n + 1 end
                     parts[#parts + 1] = tostring(id) .. '=' .. (rec.fed and 'F' or 'U')
                  end
               end
            end
            table.sort(parts)
            log:always('V078DIGEST feeders=%d pairs=%d fed=%d unfed=%d state=%s',
               feeders, pairs_n, fed_n, pairs_n - fed_n,
               table.concat(parts, ','))
         end)
      end)
   end

   if require('lib.telemetry_gate').enabled() then
      radiant.set_realtime_interval('sperf v078 live', 60000, function()
         log:always('V078LIVE SUMMARY fed=%d gated=%d late=%d failopen=%d teardown_fail=%d err=%d chain=%s',
            _c.fed_normal, _c.gated_skips, _c.late_feeds,
            _c.failopen, (_c.teardown_fail or 0), _c.err,
            tostring(rawget(TF, '_sperf_v060') == true))
      end)
   end
end

local function _run_live_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local fed = {}
   local old_feed = function(self, worker) fed[#fed + 1] = worker.__name end
   local unfed = {}
   local old_unfeed = function(self, worker) unfed[#unfed + 1] = worker.__name end
   local wrapped_feed = V078._wrap_feed(old_feed, old_unfeed)
   local wrapped_unfeed = V078._wrap_unfeed(old_unfeed)

   local listeners = {}
   local listen_boom = false
   local savedDeps = { V078._deps.listen }
   V078._deps.listen = function(obj, ev, cb)
      if listen_boom then error('listen-kast', 0) end
      local h = { obj = obj, ev = ev, cb = cb, destroyed = 0 }
      h.destroy = function()
         if h.destroy_boom then error('destroy-kast', 0) end
         h.destroyed = h.destroyed + 1
      end
      listeners[#listeners + 1] = h
      return h
   end

   local elig = {}
   local function mk_worker(name)
      return { __name = name,
               is_valid = function() return true end,
               get_id = function() return name end }
   end
   local _item_seq = 9000
   local function mk_item(has_tc)
      _item_seq = _item_seq + 1
      local iid = _item_seq
      return {
         get_id = function() return iid end,
         is_valid = function() return true end,
         get_component = function()
            if not has_tc then return nil end
            return { can_transform_with = function(_, w) return elig[w.__name] end }
         end,
      }
   end
   local function mk_feeder(activity, item)
      return {
         _task = { get_activity = function() return activity end,
                   get_args = function() return { item = item } end },
         _workers_pending_unfeed = {},
      }
   end

   -- The synthetic delegates below have no V-060 gate, so the bound
   -- commit must run in stock mode for the legacy arms; the F6 arms
   -- flip chain mode on explicitly and restore it.
   local savedChain = V078._chain
   V078._chain = false

   local ok, err = pcall(function()
      local item = mk_item(true)

      -- Arm L1: non-transform activity feeds stock.
      local f1 = mk_feeder('stonehearth:mining', item)
      wrapped_feed(f1, mk_worker('a'))
      check(fed[#fed] == 'a', 'L1: annan aktivitet gar stock')

      -- Arm L2 (C-369 two-way): transform + eligible feeds stock AND
      -- registers the pair (previously never registered at all).
      local f2 = mk_feeder('stonehearth_ace:transform_entity', item)
      elig.b = true
      wrapped_feed(f2, mk_worker('b'))
      check(fed[#fed] == 'b' and f2._sperf_v078p and f2._sperf_v078p.b
         and f2._sperf_v078p.b.fed == true,
         'L2: eligible feeds OCH registreras (fed=true)')

      -- Arm L3: transform + ineligible skips and registers.
      local w3 = mk_worker('c')
      elig.c = false
      local fed0 = #fed
      wrapped_feed(f2, w3)
      -- Two-way form: L2's eligible worker also owns a listener, so
      -- the ineligible registration here is listeners[2].
      check(#fed == fed0 and f2._sperf_v078p and f2._sperf_v078p.c
         and #listeners == 2 and listeners[2].ev == 'stonehearth:job_changed',
         'L3: ineligible skips + job listener owned')

      -- Arm L4 (C-369 two-way): a late feed delegates and the pair
      -- STAYS owned (fed=true) for the feeder's lifetime.
      elig.c = true
      listeners[2].cb()
      check(fed[#fed] == 'c' and listeners[2].destroyed == 0
         and f2._sperf_v078p.c ~= nil and f2._sperf_v078p.c.fed == true,
         'L4: late feed exakt en gang, paret behalls (fed=true)')
      listeners[2].cb()   -- no state change: nothing fires
      check(fed[#fed] == 'c' and #fed == fed0 + 1, 'L4b: oforandrad dom ofarlig')

      -- Arm L4d (the C-369 core): eligible->ineligible UNFEEDS via
      -- the chain, and back to eligible re-feeds -- the full cycle.
      local un0 = #unfed
      elig.c = false
      listeners[2].cb()
      check(unfed[#unfed] == 'c' and #unfed == un0 + 1
         and f2._sperf_v078p.c.fed == false,
         'L4d: eligible->ineligible unfeedar via kedjan')
      elig.c = true
      listeners[2].cb()
      check(fed[#fed] == 'c' and #fed == fed0 + 2
         and f2._sperf_v078p.c.fed == true,
         'L4d2: tillbaka till eligible re-feedar exakt en gang')

      -- Arm L4c: a THROWING late feed keeps the registration armed.
      local boomFeed = V078._wrap_feed(function() error('feed-kast', 0) end,
         wrapped_unfeed)
      local w4c = mk_worker('c2')
      elig.c2 = false
      boomFeed(f2, w4c)
      elig.c2 = true
      listeners[#listeners].cb()
      check(f2._sperf_v078p.c2 ~= nil and listeners[#listeners].destroyed == 0,
         'L4c: late-feed-kast behaller registreringen (retry mojlig)')

      -- Arm L5 (composition, C-369): unfeed flips the state to unfed
      -- but KEEPS the pair, and ALWAYS delegates -- the chain below
      -- (V-060) owns the skip decision; ownership ends only at the
      -- feeder's destroy.
      local w5 = mk_worker('d')
      elig.d = false
      wrapped_feed(f2, w5)
      local u0 = #unfed
      wrapped_unfeed(f2, w5)
      check(#unfed == u0 + 1 and unfed[#unfed] == 'd'
         and f2._sperf_v078p.d ~= nil and f2._sperf_v078p.d.fed == false,
         'L5: unfeed flippar staten + delegerar alltid (paret behalls)')
      wrapped_unfeed(f2, mk_worker('b'))
      check(unfed[#unfed] == 'b', 'L5b: fedd worker delegeras ocksa')

      -- Arm L6: fail-open -- item without transform component feeds.
      local f6 = mk_feeder('stonehearth_ace:transform_entity', mk_item(false))
      wrapped_feed(f6, mk_worker('e'))
      check(fed[#fed] == 'e', 'L6: fail-open utan komponent')

      -- Arm L7 (G-409 transaction): a THROWING listen leaves nothing
      -- behind -- the worker feeds normally (fail-open).
      local w7 = mk_worker('f')
      elig.f = false
      listen_boom = true
      wrapped_feed(f2, w7)
      listen_boom = false
      check(fed[#fed] == 'f' and (f2._sperf_v078p.f == nil),
         'L7: listen-kast -> normal feed, ingen kvarlamnad state')

      -- Arm F1 (G-424 blocker 1): a THROWING delegate on an eligible
      -- NEW pair leaves fed=false with the listener armed -- the state
      -- never claims a feed that did not happen.
      local f1boom = true
      local feedF1 = function(_, worker)
         if f1boom then error('feed-kast-f1', 0) end
         fed[#fed + 1] = worker.__name
      end
      local wrapF1 = V078._wrap_feed(feedF1, old_unfeed)
      local wf1 = mk_worker('h')
      elig.h = true
      local okF1 = pcall(wrapF1, f2, wf1)
      local recH = f2._sperf_v078p.h
      check(okF1 == false and recH ~= nil and recH.fed == false
         and recH.listener ~= nil,
         'F1: feed-kast pa eligible -> fed=false, lyssnare armad')
      f1boom = false
      local lh
      for _, L in ipairs(listeners) do
         if L.obj.__name == 'h' then lh = L end
      end
      lh.cb()
      check(fed[#fed] == 'h' and recH.fed == true,
         'F1b: retry-feed via lyssnaren -> fed=true')

      -- Arm F2 (G-424 blocker 2): a THROWING unfeed keeps fed=true --
      -- the action is still live, the state must say so.
      local f2boom = true
      local unfeedF2 = function(_, worker)
         if f2boom then error('unfeed-kast-f2', 0) end
         unfed[#unfed + 1] = worker.__name
      end
      local wrapUF2 = V078._wrap_unfeed(unfeedF2)
      local okF2 = pcall(wrapUF2, f2, wf1)
      check(okF2 == false and recH.fed == true,
         'F2: unfeed-kast -> staten kvar fed=true')
      f2boom = false
      wrapUF2(f2, wf1)
      check(unfed[#unfed] == 'h' and recH.fed == false,
         'F2b: retry-unfeed -> fed=false')

      -- Arm F3 (G-424 blocker 3): pending-unfeed readd -- the stock
      -- feed cancels the removal, so the owned pair must read fed=true
      -- again; a later ineligible flip then really unfeeds.
      f2._workers_pending_unfeed.d = true
      local d0 = #fed
      wrapped_feed(f2, w5)
      check(#fed == d0 + 1 and fed[#fed] == 'd'
         and f2._sperf_v078p.d.fed == true,
         'F3: pending-cancel -> stock feed + fed=true synkad')
      f2._workers_pending_unfeed.d = nil
      elig.d = false
      local ld
      for _, L in ipairs(listeners) do
         if L.obj.__name == 'd' then ld = L end
      end
      local uF3 = #unfed
      ld.cb()
      check(#unfed == uF3 + 1 and unfed[#unfed] == 'd'
         and f2._sperf_v078p.d.fed == false,
         'F3b: ineligible-flip efter readd unfeedar (ingen kvarlamnad action)')

      -- Arm F4 (G-424 blocker 4): atomic install -- an options-wing
      -- fault leaves NO partial installation.
      local ledger = {}
      local function mkparts(boomPre, boomCommit)
         return {
            preflight_a = function() ledger[#ledger + 1] = 'pa' end,
            preflight_b = function()
               ledger[#ledger + 1] = 'pb'
               if boomPre then error('pb-kast', 0) end
            end,
            commit_a = function() ledger[#ledger + 1] = 'ca' end,
            commit_b = function()
               ledger[#ledger + 1] = 'cb'
               if boomCommit then error('cb-kast', 0) end
            end,
            rollback_a = function() ledger[#ledger + 1] = 'ra' end,
         }
      end
      local okA1 = pcall(V078._atomic_install, mkparts(true, false))
      check(okA1 == false and table.concat(ledger, ',') == 'pa,pb',
         'F4: optionspreflight-kast -> ingen familj committad ('
         .. table.concat(ledger, ',') .. ')')
      ledger = {}
      local okA2 = pcall(V078._atomic_install, mkparts(false, true))
      check(okA2 == false and table.concat(ledger, ',') == 'pa,pb,ca,cb,ra',
         'F4b: commit_b-kast -> familj A aterrullad ('
         .. table.concat(ledger, ',') .. ')')

      -- Arm F6 (full review): chain mode -- a V-060-gated delegate
      -- (disabled worker: no _sperf_fed marker set) must leave
      -- fed=false; a real feed (marker set) commits true; and a gated
      -- LATE feed stays false with the listener armed.
      V078._chain = true
      local disabled = {}
      local chainFeed = function(feeder, worker)
         if disabled[worker.__name] then
            return   -- V-060's early return: nothing fed, no marker
         end
         feeder._sperf_fed = feeder._sperf_fed or {}
         feeder._sperf_fed[worker:get_id()] = true
         fed[#fed + 1] = worker.__name
      end
      local wrapChain = V078._wrap_feed(chainFeed, old_unfeed)
      local fC = mk_feeder('stonehearth_ace:transform_entity', item)
      local wC1 = mk_worker('m1')
      elig.m1 = true
      disabled.m1 = true
      wrapChain(fC, wC1)
      check(fC._sperf_v078p.m1 ~= nil and fC._sperf_v078p.m1.fed == false,
         'F6: gated delegate (disabled) -> fed=false trots eligible')
      local wC2 = mk_worker('m2')
      elig.m2 = true
      wrapChain(fC, wC2)
      check(fC._sperf_v078p.m2 ~= nil and fC._sperf_v078p.m2.fed == true,
         'F6b: verklig feed (marker satt) -> fed=true')
      -- Gated late feed: eligibility flips while still disabled.
      local wC3 = mk_worker('m3')
      elig.m3 = false
      disabled.m3 = true
      wrapChain(fC, wC3)
      elig.m3 = true
      local lm3
      for _, L in ipairs(listeners) do
         if L.obj.__name == 'm3' then lm3 = L end
      end
      lm3.cb()
      check(fC._sperf_v078p.m3 ~= nil and fC._sperf_v078p.m3.fed == false
         and lm3.destroyed == 0,
         'F6c: gated late feed -> fed=false, lyssnaren kvar')
      -- The gate lifts: V-060's enable branch re-feeds through the
      -- wrap; the marker now commits true.
      disabled.m3 = nil
      wrapChain(fC, wC3)
      check(fC._sperf_v078p.m3.fed == true,
         'F6d: enable-refeed genom wrappen -> fed=true')
      V078._chain = false

      -- Arm F5 (readback): a PERSISTENT destroy fault never leaves an
      -- unowned listener -- the record moves to the module-owned
      -- retry store, which resolves it when the fault clears.
      local w9 = mk_worker('k')
      elig.k = false
      wrapped_feed(f2, w9)
      local h9
      for _, L in ipairs(listeners) do
         if L.obj.__name == 'k' then h9 = L end
      end
      h9.destroy = function() error('destroy-kast-permanent', 0) end
      local wrapped_destroy2 = V078._wrap_destroy(function() return 'D2' end)
      local d2r = wrapped_destroy2(f2)
      check(d2r == 'D2' and f2._sperf_v078p.k == nil and #V078._orphans >= 1,
         'F5: permanent destroy-kast -> posten agd av orphanstoren, inte feedern')
      h9.destroy = function() h9.destroyed = h9.destroyed + 1 end
      V078._orphan_sweep()
      check(#V078._orphans == 0, 'F5b: orphan-retry loser och tommer storen')

      -- Arm L8: destroy tears every owned registration; a destroy
      -- throw keeps the record (loud) and the retry resolves it.
      local w8 = mk_worker('g')
      elig.g = false
      wrapped_feed(f2, w8)
      local h8 = listeners[#listeners]
      h8.destroy_boom = true
      local wrapped_destroy = V078._wrap_destroy(function() return 'D' end)
      -- First teardown attempt throws; the wrap retries once -- make
      -- the retry succeed.
      local orig_destroy = h8.destroy
      h8.destroy = function()
         if h8.destroy_boom then
            h8.destroy_boom = false   -- transient fault
            error('destroy-kast', 0)
         end
         h8.destroyed = h8.destroyed + 1
      end
      local destroyed = wrapped_destroy(f2)
      check(destroyed == 'D' and h8.destroyed == 1
         and f2._sperf_v078p.g == nil,
         'L8: destroy-kast -> retry loser och stadar')

      -- Arm G1 (G-602 blocker 2): the SHIPPED V-060->stock unfeed
      -- composition under a throwing stock. The repaired ordering
      -- keeps the fed marker on throw, so the retry performs the
      -- REAL unfeed instead of skipping and committing false.
      local V591 = require 'patches.v591_wins'
      local stock_calls, stock_boom = 0, true
      local throwing_stock = function(self, worker)
         stock_calls = stock_calls + 1
         if stock_boom then error('stock-unfeed-kast', 0) end
         unfed[#unfed + 1] = worker.__name
      end
      local mid = V591._mk_unfeed_wrap(throwing_stock)
      local chain = V078._wrap_unfeed(mid)
      local fG = mk_feeder('stonehearth_ace:transform_entity', item)
      local wG = mk_worker('gc1')
      fG._sperf_fed = { gc1 = true }
      fG._sperf_v078p = { gc1 = { worker = wG, fed = true } }
      local okT = pcall(chain, fG, wG)
      check(okT == false, 'G1: stockkastet propagerar verbatim')
      check(fG._sperf_fed.gc1 == true,
         'G1b: fed-markoren KVAR efter kast (reparerad ordning)')
      check(fG._sperf_v078p.gc1.fed == true,
         'G1c: v078-recorden behaller fed=true efter kast')
      stock_boom = false
      chain(fG, wG)
      check(stock_calls == 2 and unfed[#unfed] == 'gc1',
         'G1d: retryn gor den VERKLIGA unfeeden')
      check(fG._sperf_fed.gc1 == nil,
         'G1e: markoren rensad forst efter lyckad delegation')
      check(fG._sperf_v078p.gc1.fed == false,
         'G1f: recorden foljer den lyckade unfeeden')

      -- Arm G2 (G-602): a throwing old_destroy AFTER our cleanup --
      -- the registry/edges are already torn, the throw propagates
      -- verbatim, and nothing is retried into the dead feeder.
      local fG2 = mk_feeder('stonehearth_ace:transform_entity', item)
      elig.gc2 = false
      wrapped_feed(fG2, mk_worker('gc2'))
      check(fG2._sperf_v078p and fG2._sperf_v078p.gc2 ~= nil, 'G2-prep: par registrerat')
      local boom_destroy = V078._wrap_destroy(function() error('old-destroy-kast', 0) end)
      local okD = pcall(boom_destroy, fG2)
      check(okD == false, 'G2: old_destroy-kastet propagerar verbatim')
      check(fG2._sperf_v078p.gc2 == nil,
         'G2b: cleanupen fullbordades FORE kastet')

      -- Arm G3 (G-602 blocker 1): destroy prunes the item->feeder
      -- edge and deletes the emptied strong outer bucket.
      local itemG = mk_item(true)
      local fG3 = mk_feeder('stonehearth_ace:transform_entity', itemG)
      elig.gc3 = true
      wrapped_feed(fG3, mk_worker('gc3'))
      local iid = itemG.get_id()
      check(V078._item_feeders[iid] ~= nil and V078._item_feeders[iid][fG3],
         'G3-prep: feederedge registrerad')
      local clean_destroy = V078._wrap_destroy(function() return true end)
      clean_destroy(fG3)
      check(V078._item_feeders[iid] == nil,
         'G3: tomd stark ytterpost raderad vid destroy')
   end)
   V078._deps.listen = savedDeps[1]
   V078._chain = savedChain
   if not ok then
      log:always('V078LIVECELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V078LIVECELL %s arms=29%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V078.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v078_fix', true) == true then
      local ok, err = pcall(_install_live)
      log:always('PATCH v078_fix %s%s',
         ok and 'INSTALLED (transform-eligibility gate pa TaskFeeder, agd late-feed)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if radiant.util.get_config('v078_cell', false) == true then
      local ok, err = pcall(_run_cell)
      if not ok then
         log:always('V078CELL FAIL err=%s', tostring(err))
      end
      local ok2, err2 = pcall(_run_live_cell)
      if not ok2 then
         log:always('V078LIVECELL FAIL err=%s', tostring(err2))
      end
   end
end

return V078
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8f97cd00
