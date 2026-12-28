--[[
   v0.59 win batch 2.
   V-071 phase 1 moves the InventoryTracker's private
   reverse index _ids_to_keys moves from _sv (saved every save, discarded
   and rebuilt on every load by every owner) to a transient field. Live
   bodies replicated (read 2026-08-16):
     inventory_tracker.lua:18-22      initialize   (vanilla, wrapped)
     inventory_tracker.lua:30-33      restore      (vanilla, wrapped)
     inventory_tracker.lua:103-116    reevaluate_item (vanilla, replica)
     ace_inventory_tracker.lua:13-40  add_item     (ACE body, replica)
     ace_inventory_tracker.lua:44-72  remove_item  (ACE body, replica)
   Zero external readers of the field (grep over references 2026-08-16 =
   only these five sites). Owners always CREATE fresh trackers on load
   (storage_component.lua:76-82, ace_storage_component.lua:39-58), so a
   save made with this fix loads fine without the mod: initialize gives
   every live tracker its field. Controller pointer, native tracking_data,
   ACE mark-throttle and all remoting stay byte-identical. Phase 2
   (teardown) is explicitly NOT built here.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v591'))

local V591 = {}

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local RF = require 'lib.runtime_fault'
local _installed = false
local _c = {
   v71_adds = 0, v71_removes = 0, v71_reevals = 0,
   v71_legacy_discards = 0, v71_creates = 0,
   v60_feeds_skipped = 0, v60_disables = 0, v60_enables = 0,
   v60_unfeeds_on_disable = 0, v60_refeeds_on_enable = 0,
   v60_nf_skips = 0, v60_deleg_fed = 0, v60_deleg_pending = 0,
}

local function _v071()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v591_wins'), require('lib.ace_version').why('v591_wins'))
   local IT = require 'stonehearth.services.server.inventory.inventory_tracker'
   assert(type(IT) == 'table', 'InventoryTracker missing')
   assert(rawget(IT, '_sperf_v071') == nil, 'already patched')

   -- Bodyguards: the replicas below are only valid against the exact
   -- bodies read this session. ACE owns add/remove; vanilla owns the rest.
   for name, want in pairs({
      add_item = { src = 'ace_inventory_tracker', line = 13 },
      remove_item = { src = 'ace_inventory_tracker', line = 44 },
      reevaluate_item = { src = 'inventory_tracker', line = 103 },
      initialize = { src = 'inventory_tracker', line = 18 },
      restore = { src = 'inventory_tracker', line = 30 },
   }) do
      local fn = IT[name]
      assert(type(fn) == 'function', name .. ' missing')
      local di = debug.getinfo(fn, 'S')
      assert(di.short_src:find(want.src, 1, true),
         name .. ' is not owned by ' .. want.src .. ' (got ' .. tostring(di.short_src) .. ')')
      assert(di.linedefined == want.line,
         name .. ' moved: linedefined ' .. tostring(di.linedefined) .. ' != ' .. want.line)
   end
   IT._sperf_v071 = true

   -- initialize (wrap): give the fresh controller a transient index and
   -- keep the saved variables free of it from the first moment.
   local old_initialize = IT.initialize
   IT.initialize = function(self, ...)
      local rets = { old_initialize(self, ...) }
      self._ids_to_keys = {}
      self._sv._ids_to_keys = nil
      _c.v71_creates = _c.v71_creates + 1
      return unpack(rets)
   end

   -- restore (wrap): discard the legacy saved index (dead by contract --
   -- the tracker's own restore wipes tracking data and owners rebuild).
   local old_restore = IT.restore
   IT.restore = function(self, ...)
      local rets = { old_restore(self, ...) }
      self._ids_to_keys = {}
      if self._sv._ids_to_keys ~= nil then
         self._sv._ids_to_keys = nil
         _c.v71_legacy_discards = _c.v71_legacy_discards + 1; if _c.v71_legacy_discards == 1 then pcall(log.always, log, 'V071 DELIVERED #1 restored inventory tracker: legacy saved _ids_to_keys index discarded (rebuilt transiently)') end   -- one bounded receipt; kept on this line so V-131/V-691's span pins of the add/remove replicas below stay put
      end
      return unpack(rets)
   end

   -- add_item: ACE body ace_inventory_tracker.lua:13-40, index in the transient field; one key is kept as itself, not {key}
   local stock_ck   -- the stock key normalizer, set below only when its body is the pinned one
   IT.add_item = function(self, entity, storage)
      local ck = self._create_keys_for_entity
      local keys, one
      if stock_ck ~= nil and ck == stock_ck then
         -- what the normalizer answers, without its new table for the one key nearly every tracker has per item
         keys = self._sv.controller:create_key_for_entity(entity, storage)
         if keys == nil then
            return
         end
         one = type(keys) == 'string'
      else
         keys = ck(self, entity, storage)
      end

      if one or #keys > 0 then
         local changed = false
         if not self._ids_to_keys then
            self._ids_to_keys = {}
         end
         self._ids_to_keys[entity:get_id()] = keys
         _c.v71_adds = _c.v71_adds + 1

         local i, key = 1, keys
         if not one then
            key = keys[1]
         end
         while key ~= nil do
            local tracking_data = nil
            if self._sv.tracking_data:contains(key) then
               tracking_data = self._sv.tracking_data:get(key)
            end
            self._sv.tracking_data:add(key, self._sv.controller:add_entity_to_tracking_data(entity, tracking_data))
            changed = true

            radiant.events.trigger(self, 'stonehearth:inventory_tracker:item_added:sync', { key = key, item = entity })
            radiant.events.trigger_async(self, 'stonehearth:inventory_tracker:item_added', { key = key })
            i, key = i + 1, nil
            if not one then
               key = keys[i]
            end
         end

         if changed then
            self:_consider_marking_changed()
         end
      end
   end

   -- remove_item: ACE body ace_inventory_tracker.lua:44-72, same swap.
   IT.remove_item = function(self, entity_id)
      local keys = self._ids_to_keys and self._ids_to_keys[entity_id]
      if keys then
         local changed = false
         self._ids_to_keys[entity_id] = nil
         _c.v71_removes = _c.v71_removes + 1

         local one = type(keys) == 'string'
         local i, key = 1, keys
         if not one then
            key = keys[1]
         end
         while key ~= nil do
            local controller = self._sv.controller
            local tracking_data = nil
            if self._sv.tracking_data:contains(key) then
               tracking_data = self._sv.tracking_data:get(key)
            end
            local result = controller:remove_entity_from_tracking_data(entity_id, tracking_data)
            if result then
               self._sv.tracking_data:add(key, result)
            else
               self._sv.tracking_data:remove(key)
            end
            changed = true

            radiant.events.trigger(self, 'stonehearth:inventory_tracker:item_removed:sync', { key = key, item_id = entity_id })
            radiant.events.trigger_async(self, 'stonehearth:inventory_tracker:item_removed', { key = key })
            i, key = i + 1, nil
            if not one then
               key = keys[i]
            end
         end

         if changed then
            self:_consider_marking_changed()
         end
      end
   end

   -- V-1028: the stock key normalizer, only when it is the pinned body; otherwise add and reevaluate call whatever is there
   stock_ck = rawget(IT, '_create_keys_for_entity')
   do
      local d = type(stock_ck) == 'function' and debug.getinfo(stock_ck, 'S')
      if not (d and d.short_src:find('inventory_tracker', 1, true) and not d.short_src:find('ace_', 1, true)
            and d.linedefined == 248 and d.lastlinedefined == 256
            and require('lib.ace_pins').hash(stock_ck) == 'ed181714:396') then
         stock_ck = nil
      end
      V591.v71_one_key = stock_ck ~= nil
   end

   -- reevaluate_item: vanilla body inventory_tracker.lua:103-116 verbatim, same swap.
   IT.reevaluate_item = function(self, entity, storage)
      local entity_id = entity:get_id()
      _c.v71_reevals = _c.v71_reevals + 1
      if self._ids_to_keys and self._ids_to_keys[entity_id] then
         local ck = self._create_keys_for_entity
         local empty
         if stock_ck ~= nil and ck == stock_ck then
            -- the normalizer's emptiness without its one-key wrapper table
            local keys = self._sv.controller:create_key_for_entity(entity, storage)
            if type(keys) == 'string' then
               empty = false
            elseif keys == nil then
               empty = true
            else
               empty = #keys == 0
            end
         else
            local keys = ck(self, entity, storage)
            empty = #keys == 0
         end
         if empty then
            self:remove_item(entity_id)
         end
      else
         self:add_item(entity, storage)
      end
   end
end

--[[
   V-060 prevents TaskFeeder from indexing child
   actions for work-order-disabled workers. Live bodies (read 2026-08-16):
     task_feeder.lua:75-93    _feed        (wrapped: skip when disabled)
     task_feeder.lua:95-119   _unfeed      (wrapped: fed-marker bookkeeping)
     task_group.lua:196-221   _check_work_order (replica: enable = clear
                              flag -> feed active feeders -> add parent;
                              disable = remove parent -> set flag -> unfeed
                              fed workers via existing deferred path)
   Safety additions over the letter sketch: a per-feeder _sperf_fed marker
   so disable never unfeeds a never-fed worker (remove_custom_action on an
   absent action is not contract-proven), and the started sentinel
   (_worker_added_listener, set only in _start_feeding :54) so enable
   never feeds an unstarted task's feeder (its _start_feeding feeds every
   worker again at start -- double injection). Children-before-parent on
   enable is proven safe: children are unreachable while the parent is
   absent. Our z8/R-053 remove_worker cleanup (v310_wins) is untouched
   and composes.
]]

local function _v060()
   local TF = require 'stonehearth.services.server.tasks.task_feeder'
   local TG = require 'stonehearth.services.server.tasks.task_group'
   assert(type(TF) == 'table' and type(TG) == 'table', 'task classes missing')
   assert(rawget(TF, '_sperf_v060') == nil, 'already patched')

   -- _feed must be the pristine stock body. v590_luaprof also wraps it,
   -- which is why the install order puts the profiler AFTER this patch
   -- (V-179): installed first it made this guard fail and v060_fix
   -- silently SKIPPED whenever lua_subprofiler=true.
   -- _unfeed is always wrapped by the n6 fix
   -- (v180_wins.lua:34-39, the worker_removed event-typo repair), so the
   -- guard verifies the ORIGINAL body n6 saved instead.
   local df = debug.getinfo(TF._feed, 'S')
   assert(df.short_src:find('task_feeder', 1, true) and df.linedefined == 75,
      '_feed moved/wrapped: ' .. tostring(df.short_src) .. '@' .. tostring(df.linedefined))
   local unfeed_orig = rawget(TF, '_sperf_old__unfeed') or TF._unfeed
   local du = debug.getinfo(unfeed_orig, 'S')
   assert(du.short_src:find('task_feeder', 1, true) and du.linedefined == 95,
      '_unfeed original moved: ' .. tostring(du.short_src) .. '@' .. tostring(du.linedefined))
   local dg = debug.getinfo(TG._check_work_order, 'S')
   assert(dg.short_src:find('task_group', 1, true) and dg.linedefined == 196,
      '_check_work_order moved: ' .. tostring(dg.linedefined))
   TF._sperf_v060 = true

   local old_feed = TF._feed
   TF._feed = function(self, worker, ...)
      if worker and worker.is_valid and worker:is_valid() then
         local tg = self._task_group
         if tg and tg._disabled_workers and tg._disabled_workers[worker:get_id()] then
            _c.v60_feeds_skipped = _c.v60_feeds_skipped + 1
            return
         end
         if not self._sperf_fed then
            self._sperf_fed = {}
         end
         self._sperf_fed[worker:get_id()] = true
      end
      return old_feed(self, worker, ...)
   end

   local old_unfeed = TF._unfeed
   TF._unfeed = V591._mk_unfeed_wrap(old_unfeed)

   -- Replica of task_group.lua:196-221 with the reordered enable branch
   -- and the added disable unfeed. Everything else verbatim.
   TG._check_work_order = function(self, worker)
      assert(self._workers[worker:get_id()])

      if not self._work_order_tag then
         return
      end

      local is_enabled = not self._disabled_workers[worker:get_id()]
      local should_enable = worker:get_component('stonehearth:work_order'):is_work_order_enabled(self._work_order_tag)

      if is_enabled ~= should_enable then
         if should_enable then
            self._log:debug('enabling worker %s', worker)
            _c.v60_enables = _c.v60_enables + 1
            self._disabled_workers[worker:get_id()] = nil
            for _, feeder in pairs(self._tasks) do
               -- Started feeders only; unstarted ones feed at start.
               if feeder._worker_added_listener then
                  _c.v60_refeeds_on_enable = _c.v60_refeeds_on_enable + 1
                  feeder:_feed(worker)
               end
            end
            worker:get_component('stonehearth:ai')
                     :add_custom_action(self._task_group_action)
         else
            self._log:debug('disabling worker %s', worker)
            _c.v60_disables = _c.v60_disables + 1
            worker:get_component('stonehearth:ai')
                     :remove_custom_action(self._task_group_action)
            self._disabled_workers[worker:get_id()] = true
            local id = worker:get_id()
            for _, feeder in pairs(self._tasks) do
               if feeder._sperf_fed and feeder._sperf_fed[id] then
                  _c.v60_unfeeds_on_disable = _c.v60_unfeeds_on_disable + 1
                  feeder:_unfeed(worker)
               end
            end
         end
      end
   end
end

-- Factory-extracted (G-602): the V-078 composition cell must drive
-- the SHIPPED wrapper, not a simulation. Semantics unchanged.
-- V-1074: one stable classifier with explicit arguments instead of a closure per valid worker
local function _unfeed_state(self, worker)
   local id = worker:get_id()
   local fed = self._sperf_fed and self._sperf_fed[id] or false
   local pending = self._workers_pending_unfeed
      and self._workers_pending_unfeed[id] or false
   if not fed and not pending then
      return 'skip'
   elseif pending then
      return 'pending'
   end
   return 'fed'
end

function V591._mk_unfeed_wrap(old_unfeed)
   return function(self, worker, ...)
      if worker and worker.is_valid and worker:is_valid() then
         local ok, state = pcall(_unfeed_state, self, worker)
         if not ok then
            RF.once('v591.v60_state', state)
         end
         if ok and state == 'skip' then
            _c.v60_nf_skips = _c.v60_nf_skips + 1
            return
         end
         if ok and state == 'pending' then
            _c.v60_deleg_pending = _c.v60_deleg_pending + 1
         elseif ok then
            _c.v60_deleg_fed = _c.v60_deleg_fed + 1
         end
         -- G-602 blocker 2: the fed marker is cleared only AFTER the
         -- delegated unfeed returned. Clearing before it meant a
         -- throwing lower unfeed left the action live while the
         -- marker said unfed -- V-078's retry then skipped the real
         -- unfeed and could commit false with the action still
         -- indexed. On a throw the marker now keeps the truth and
         -- the retry path performs the real unfeed.
         local r = old_unfeed(self, worker, ...)
         if self._sperf_fed then
            self._sperf_fed[worker:get_id()] = nil
         end
         return r
      end
      return old_unfeed(self, worker, ...)
   end

end

function V591.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local any_ok = false

   local enabled71 = radiant.util.get_config('v071_fix', true)
   if enabled71 ~= true then
      log:always('PATCH v071_fix SKIPPED (kill switch)')
   else
      local ok, err = pcall(_v071)
      log:always('PATCH v071_fix %s%s',
         ok and ('INSTALLED (transient reverse index; legacy _sv index discarded on restore; one key per item kept ' .. (V591.v71_one_key and 'as itself)' or 'in a table)')) or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      any_ok = any_ok or ok
   end

   local enabled60 = radiant.util.get_config('v060_fix', true)
   if enabled60 ~= true then
      log:always('PATCH v060_fix SKIPPED (kill switch)')
   else
      local ok, err = pcall(_v060)
      log:always('PATCH v060_fix %s%s',
         ok and 'INSTALLED (no child actions for disabled workers; unfeed on disable, refeed on enable)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      any_ok = any_ok or ok
   end

   if not any_ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v591 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks == 1 or ticks % 12 == 0 then
         log:always('V591 %s v71_adds=%d v71_removes=%d v71_reevals=%d v71_creates=%d v71_legacy_discards=%d v60_skipped=%d v60_dis=%d v60_en=%d v60_unfeed=%d v60_refeed=%d v60_nf_skips=%d v60_deleg_fed=%d v60_deleg_pending=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.v71_adds, _c.v71_removes, _c.v71_reevals, _c.v71_creates, _c.v71_legacy_discards,
            _c.v60_feeds_skipped, _c.v60_disables, _c.v60_enables,
            _c.v60_unfeeds_on_disable, _c.v60_refeeds_on_enable,
            _c.v60_nf_skips, _c.v60_deleg_fed, _c.v60_deleg_pending)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v591', _c)
   end)
end

return V591
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f8fcb981
