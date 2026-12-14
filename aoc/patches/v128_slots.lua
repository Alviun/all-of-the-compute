
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v128'))

local V128 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _enabled = false
-- v128_retire: constructors reach their task and pools their group only weakly, and pools of collected groups are
-- dropped, so finally destroyed task groups no longer stay reachable through released slots.
local _retire = false
local WEAK_V = { __mode = 'v' }
local SWEEP_GAME_MS = 10000   -- at most one dead-pool sweep per 10 game seconds, run from a successful release
local _last_sweep = -SWEEP_GAME_MS
local _c = {
   acquired = 0, fresh = 0, reused = 0, released = 0,
   sched_add = 0, sched_remove = 0, native_ack = 0, notify_done = 0,
   ai_purged = 0, release_blocked = 0, form_rejects = 0,
   distinct_keys = 0, err = 0, pools_retired = 0, slots_retired = 0,
   ai_destroy_invalid = 0, orphan_groups = 0,
}
V128.counters = _c

local _slots = {}       -- ctor -> { does, feeder, retired, per_ai = {[ai]={sched,done,member}}, keys }
local _pools = {}       -- does -> { free = {ctor...}, live = 0, high = 0, gref = weak {group} }
local _key_to_ctor = {} -- 'custom action for ...' string -> constructor.
local _keys_seen = {}   -- Bounded distinct-key census.

local STOCK_FIELDS = { name = true, does = true, args = true, priority = true, instantiate_action = true }

local function _stock_shape(t)
   local n = 0
   for k in pairs(t) do
      if not STOCK_FIELDS[k] then
         return false
      end
      n = n + 1
   end
   return n == 5
end

-- Ledger primitives exposed to the fault matrix.

function V128._pool_for(does)
   local p = _pools[does]
   if not p then
      p = { free = {}, live = 0, high = 0 }
      _pools[does] = p
   end
   return p
end

function V128._state(ctor)
   return _slots[ctor]
end

function V128._acquire(does, stock_ctor, feeder, mk_closure, group)
   local pool = V128._pool_for(does)
   if _retire and group and not pool.gref then
      pool.gref = setmetatable({ group }, WEAK_V)
   end
   local n = #pool.free
   local ctor
   if n > 0 then
      ctor = pool.free[n]
      pool.free[n] = nil
      _c.reused = _c.reused + 1
      ctor.name = stock_ctor.name
      ctor.args = stock_ctor.args
      ctor.priority = stock_ctor.priority
   else
      ctor = stock_ctor
      _c.fresh = _c.fresh + 1
   end
   ctor.instantiate_action = mk_closure(ctor)
   local st = _slots[ctor]
   if not st then
      st = { does = does, per_ai = {} }
      _slots[ctor] = st
   end
   st.feeder = feeder
   st.retired = false
   st.active = true
   _c.acquired = _c.acquired + 1
   pool.live = pool.live + 1
   if pool.live > pool.high then
      pool.high = pool.live
   end
   return ctor
end

local function _entry(st, ai)
   local e = st.per_ai[ai]
   if not e then
      e = { sched = 0, acked = 0, done = 0, adds = 0, rem_done = 0 }
      st.per_ai[ai] = e
   end
   return e
end

function V128._on_sched(ctor, ai, op)
   local st = _slots[ctor]
   if not st or not st.active then return end
   local e = _entry(st, ai)
   e.sched = e.sched + 1
   if op == 'add' then
      e.adds = e.adds + 1
      _c.sched_add = _c.sched_add + 1
   else
      _c.sched_remove = _c.sched_remove + 1
   end
end

function V128._on_native_ack(key, ctor_or_nil, ai)
   local ctor = ctor_or_nil or _key_to_ctor[key]
   local own = ctor_or_nil and _slots[ctor_or_nil]
   if own then
      _key_to_ctor[key] = ctor_or_nil
      own.keys = own.keys or {}
      own.keys[key] = true
   end
   local st = ctor and _slots[ctor]
   if not st or not st.active then return end
   local e = _entry(st, ai)
   e.acked = e.acked + 1
   _c.native_ack = _c.native_ack + 1
end

function V128._on_notify_done(key, ai, op)
   local ctor = _key_to_ctor[key]
   local st = ctor and _slots[ctor]
   if not st or not st.active then return end
   local e = _entry(st, ai)
   e.done = e.done + 1
   if op == 'remove' then
      e.rem_done = e.rem_done + 1
   end
   _c.notify_done = _c.notify_done + 1
   V128._try_release(ctor)
end

function V128._on_ai_destroy(ai)
   for ctor, st in pairs(_slots) do
      if st.per_ai[ai] then
         st.per_ai[ai] = nil
         _c.ai_purged = _c.ai_purged + 1
         V128._try_release(ctor)
      end
   end
end

function V128._on_feeder_retired(ctor)
   local st = _slots[ctor]
   if not st then return end
   st.retired = true
   V128._try_release(ctor)
end

function V128._releasable(ctor)
   local st = _slots[ctor]
   if not st or not st.active then return false, 'not-active' end
   if not st.retired then return false, 'not-retired' end
   local f = st.feeder
   if f and f._workers_pending_unfeed and next(f._workers_pending_unfeed) ~= nil then
      return false, 'pending-unfeed'
   end
   for ai, e in pairs(st.per_ai) do
      if e.sched > e.acked then return false, 'unacked' end
      if e.acked > e.done then return false, 'unnotified' end
      if e.adds > e.rem_done then return false, 'member' end
   end
   return true, 'ok'
end

function V128._try_release(ctor)
   local st = _slots[ctor]
   if not st then return false end
   local ok, why = V128._releasable(ctor)
   if not ok then
      _c.release_blocked = _c.release_blocked + 1
      return false
   end
   st.active = false
   st.per_ai = {}
   st.feeder = nil
   local pool = V128._pool_for(st.does)
   pool.free[#pool.free + 1] = ctor
   pool.live = pool.live - 1
   _c.released = _c.released + 1
   if _retire then
      -- Releases happen throughout play; a timer armed at install is not reliable on every world path.
      local gs = radiant.gamestate
      local now = gs and gs.now and gs.now() or 0
      if now - _last_sweep >= SWEEP_GAME_MS then
         _last_sweep = now
         V128._sweep_dead_pools()
      end
   end
   return true
end

-- A pool's dispatcher activity is its group's unique 'task_group:<n>' id, so once the group has been collected the
-- pool can never be fed again: drop its free constructors and their key indexes. A pool with a live slot stays.
function V128._sweep_dead_pools()
   local n = 0
   for does, p in pairs(_pools) do
      if p.gref and p.gref[1] == nil and p.live == 0 then
         for _, ctor in ipairs(p.free) do
            local st = _slots[ctor]
            for key in pairs(st and st.keys or {}) do
               if _key_to_ctor[key] == ctor then
                  _key_to_ctor[key] = nil
               end
               _keys_seen[key] = nil
            end
            _slots[ctor] = nil
            _c.slots_retired = _c.slots_retired + 1
         end
         _pools[does] = nil
         n = n + 1
      end
   end
   _c.pools_retired = _c.pools_retired + n
   return n
end

-- Stock AI teardown removes personal task groups through its injector (ai_injector.lua:104-128 ->
-- ai_component.lua:266-275), but the injector returns at once when the entity is already invalid; those groups are then
-- never destroyed and their active slots keep feeder -> group alive. For exactly that branch, destroy the tasks of this
-- AI's own personal groups (their feeders unfeed only valid workers, task_feeder.lua:59-61/:96) and the groups'
-- work-order listeners, so the slots release; the group itself is not touched further (remove_worker reads the
-- invalid worker's components).
function V128._retire_orphan_groups(ai)
   local groups = rawget(ai, '_personal_task_groups')
   if type(groups) ~= 'table' or next(groups) == nil then return 0 end
   local ent = rawget(ai, '_entity')
   local okv, valid = pcall(function() return ent ~= nil and ent:is_valid() end)
   if okv and valid then return 0 end
   _c.ai_destroy_invalid = _c.ai_destroy_invalid + 1
   local n = 0
   for _, tg in pairs(groups) do
      if type(tg) == 'table' and rawget(tg, '_aoc_v128_orphaned') == nil then
         rawset(tg, '_aoc_v128_orphaned', true)
         local okc, errc = pcall(function() tg:clear_tasks() end)
         if okc then
            n = n + 1
         else
            RF.once('v128.orphan_clear', errc)
         end
         local ls = rawget(tg, '_work_order_listeners')
         if type(ls) == 'table' then
            for id, l in pairs(ls) do
               pcall(function() l:destroy() end)
               ls[id] = nil
            end
         end
      end
   end
   _c.orphan_groups = _c.orphan_groups + n
   return n
end

function V128._test_reset()
   _slots = {}
   _pools = {}
   _key_to_ctor = {}
   for k in pairs(_c) do _c[k] = 0 end
end
function V128._test_pools() return _pools end

-- ==== INSTALLATION ========================================================

local function _install_pool()
   local TF = radiant.mods.require('stonehearth.services.server.tasks.task_feeder')
   local AI = radiant.mods.require('stonehearth.components.ai.ai_component')
   local TaskAction = radiant.mods.require('stonehearth.services.server.tasks.task_action')
   assert(type(TF) == 'table' and type(AI) == 'table' and TaskAction, 'klasser saknas')
   assert(rawget(TF, '_sperf_v128') == nil, 'already patched')

   local di = debug.getinfo(TF.__init, 'S')
   assert(di.short_src:find('task_feeder', 1, true) and di.linedefined == 6,
      '__init moved/wrapped: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   local dname = type(rawget(TF, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local dd = debug.getinfo(TF[dname], 'S')
   assert(dd.short_src:find('task_feeder', 1, true) and dd.linedefined == 35,
      'destroy moved: ' .. tostring(dd.linedefined))
   local dq = debug.getinfo(AI._queue_action_index_changed_notification, 'S')
   assert(dq.short_src:find('ai_component', 1, true) and dq.linedefined == 428,
      '_queue moved: ' .. tostring(dq.linedefined))
   local dn = debug.getinfo(AI._notify_action_index_changed, 'S')
   assert(dn.short_src:find('ai_component', 1, true) and dn.linedefined == 456,
      '_notify moved: ' .. tostring(dn.linedefined))
   local dk = debug.getinfo(AI._get_key_and_constructor_for_action, 'S')
   assert(dk.short_src:find('ai_component', 1, true) and dk.linedefined == 404,
      '_get_key moved: ' .. tostring(dk.linedefined))
   local da = debug.getinfo(AI.add_custom_action, 'S')
   local n4old = rawget(AI, '_sperf_old_add_custom_action')
   if n4old then
      local dn4 = debug.getinfo(n4old, 'S')
      assert(dn4.short_src:find('ai_component', 1, true) and dn4.linedefined == 380,
         'n4-sparat original har fel form: ' .. tostring(dn4.linedefined))
   else
      assert(da.short_src:find('ai_component', 1, true) and da.linedefined == 380,
         'add_custom_action okand wrapper: ' .. tostring(da.short_src) .. '@' .. tostring(da.linedefined))
   end
   local aname = type(rawget(AI, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   assert(type(AI[aname]) == 'function', 'AI destroy-slot saknas')
   TF._sperf_v128 = true

   local old_init = TF.__init
   TF.__init = function(self, task_group, task, ...)
      local r = old_init(self, task_group, task, ...)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, err = pcall(function()
         local stock = self._task_action
         if type(stock) ~= 'table' or not _stock_shape(stock) then
            _c.form_rejects = _c.form_rejects + 1
            log:always('V128 FORM-REJECT: constructor outside the stock shape -- the slot is not pooled')
            return
         end
         local mk
         if _retire then
            -- The feeder holds the task while the slot is active (task_feeder.lua:9 and the slot's feeder field);
            -- after release only this reference would remain.
            local ref = setmetatable({ task }, WEAK_V)
            mk = function(ctor)
               return function(_, entity, debug_route, parent_node)
                  local result = TaskAction(ref[1], entity, debug_route, parent_node)
                  for k, v in pairs(ctor) do
                     result[k] = v
                  end
                  return result
               end
            end
         else
            mk = function(ctor)
               return function(_, entity, debug_route, parent_node)
                  local result = TaskAction(task, entity, debug_route, parent_node)
                  for k, v in pairs(ctor) do
                     result[k] = v
                  end
                  return result
               end
            end
         end
         self._task_action = V128._acquire(stock.does, stock, self, mk, task_group)
      end)
      if not ok then
         _c.err = _c.err + 1
         log:always('V128 __init-fel: %s', tostring(err))
      end
      return r
   end

   -- 2) feeder-retire.
   local old_destroy = TF[dname]
   TF[dname] = function(self, ...)
      local ctor = self._task_action
      local rets = { old_destroy(self, ...) }
      local okR, errR = pcall(function()
         if ctor and _slots[ctor] and _slots[ctor].feeder == self then
            V128._on_feeder_retired(ctor)
         end
      end)
      if not okR then
         RF.once('v128.retire', errR)
      end
      return unpack(rets)
   end

   -- 3) Add/remove: record scheduled queues in the outer wrapper, composed with N4.
   local old_add = AI.add_custom_action
   AI.add_custom_action = function(self, action_ctor, ...)
      local okA, errA = pcall(function()
         if _slots[action_ctor] then
            V128._on_sched(action_ctor, self, 'add')
         end
      end)
      if not okA then
         RF.once('v128.sched_add', errA)
      end
      return old_add(self, action_ctor, ...)
   end
   local old_remove = AI.remove_custom_action
   AI.remove_custom_action = function(self, action_ctor, ...)
      local okB, errB = pcall(function()
         if _slots[action_ctor] then
            V128._on_sched(action_ctor, self, 'remove')
         end
      end)
      if not okB then
         RF.once('v128.sched_remove', errB)
      end
      return old_remove(self, action_ctor, ...)
   end

   -- V-1075: stable helpers with explicit arguments instead of a pcall closure per queued or notified change
   local function _native_ack(self, key, entry)
      if type(key) == 'string' then
         if not _keys_seen[key] then
            _keys_seen[key] = true
            _c.distinct_keys = _c.distinct_keys + 1
         end
         V128._on_native_ack(key, entry, self)
      end
   end
   local function _notify_done(self, key, add_remove)
      if type(key) == 'string' then
         V128._on_notify_done(key, self, add_remove)
      end
   end

   local old_queue = AI._queue_action_index_changed_notification
   AI._queue_action_index_changed_notification = function(self, activity_name, add_remove, key, entry, ...)
      local okC, errC = pcall(_native_ack, self, key, entry)
      if not okC then
         RF.once('v128.native_ack', errC)
      end
      return old_queue(self, activity_name, add_remove, key, entry, ...)
   end

   local old_notify = AI._notify_action_index_changed
   AI._notify_action_index_changed = function(self, activity_name, add_remove, key, entry, ...)
      local rets = { old_notify(self, activity_name, add_remove, key, entry, ...) }
      local okD, errD = pcall(_notify_done, self, key, add_remove)
      if not okD then
         RF.once('v128.notify_done', errD)
      end
      return unpack(rets)
   end

   local old_ai_destroy = AI[aname]
   AI[aname] = function(self, ...)
      local rets = { old_ai_destroy(self, ...) }
      local okE, errE = pcall(function()
         V128._on_ai_destroy(self)
      end)
      if not okE then
         RF.once('v128.ai_destroy', errE)
      end
      if _retire then
         local okO, errO = pcall(V128._retire_orphan_groups, self)
         if not okO then
            RF.once('v128.orphan_groups', errO)
         end
      end
      return unpack(rets)
   end

   _enabled = true
end

function V128.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v128_pool', true) ~= true then
      log:always('PATCH v128_pool SKIPPED (kill switch mods.aoc.v128_pool=false)')
      return
   end
   _retire = radiant.util.get_config('v128_retire', true) == true
   local ok, err = pcall(_install_pool)
   log:always('PATCH v128_pool %s%s',
      ok and 'INSTALLED (stable-slot pool per dispatcher)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      _retire = false
      return
   end
   if _retire then
      log:always('PATCH v128_retire INSTALLED (weak task/group refs; dead-pool sweep on release, at most every %d game ms)', SWEEP_GAME_MS)
   else
      log:always('PATCH v128_retire SKIPPED (kill switch mods.aoc.v128_retire=false)')
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v128 summary', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         local pools = 0
         local high = 0
         local free = 0
         for _, p in pairs(_pools) do
            pools = pools + 1
            high = high + p.high
            free = free + #p.free
         end
         log:always('V128 %s acq=%d fresh=%d reused=%d released=%d pools=%d high_sum=%d free=%d keys=%d sched=%d/%d ack=%d notif=%d purge=%d blocked=%d formrej=%d retired=%d/%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.acquired, _c.fresh, _c.reused, _c.released, pools, high, free,
            _c.distinct_keys, _c.sched_add, _c.sched_remove, _c.native_ack,
            _c.notify_done, _c.ai_purged, _c.release_blocked, _c.form_rejects,
            _c.pools_retired, _c.slots_retired, _c.err)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V128
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4e57af93
