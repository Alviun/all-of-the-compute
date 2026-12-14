
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v128rt'))

local V128Cell = {}

local _installed = false

local _rec = { adds = 0, removes = 0, keys = {}, distinct = 0 }
local _cell_activity = nil

local function _install_recorder()
   local AI = radiant.mods.require('stonehearth.components.ai.ai_component')
   local old = AI._queue_action_index_changed_notification
   AI._queue_action_index_changed_notification = function(self, activity_name, add_remove, key, entry, ...)
      if _cell_activity and activity_name == _cell_activity and type(key) == 'string' then
         if add_remove == 'add' then
            _rec.adds = _rec.adds + 1
         else
            _rec.removes = _rec.removes + 1
         end
         if not _rec.keys[key] then
            _rec.keys[key] = true
            _rec.distinct = _rec.distinct + 1
         end
      end
      return old(self, activity_name, add_remove, key, entry, ...)
   end
end

local function _run(nonce)
   local pop = stonehearth.population:get_population('player_1')
   assert(pop, 'ingen population')
   local citizen = nil
   for _, cz in pop:get_citizens():each() do
      citizen = cz
      break
   end
   assert(citizen, 'ingen medborgare')

   local tg = stonehearth.tasks:instantiate_task_group('aoc:task_groups:v128_cell')
   _cell_activity = tg:get_dispatcher_activity()
   tg:add_worker(citizen)

   local k = { completed = 0, order_ok = 1, concurrent_live = -1, seq = 1, err = 0 }
   local finished = false

   local function emit()
      if finished then return end
      finished = true
      pcall(function() tg:destroy() end)
      log:always('V128RTCELL RESULT nonce=%s schema=1 completed=%d order_ok=%d concurrent_live=%d adds=%d removes=%d distinct_keys=%d err=%d',
         nonce, k.completed, k.order_ok, k.concurrent_live,
         _rec.adds, _rec.removes, _rec.distinct, k.err)
   end

   radiant.set_realtime_timer('v128 cell watchdog', 150000, emit)

   -- Report progress every 15 seconds to expose a stalled leg.
   local prog = nil
   prog = radiant.set_realtime_interval('v128 cell progress', 15000, function()
      if finished then
         if prog then prog:destroy(); prog = nil end
         return
      end
      local live = 0
      for _ in pairs(tg._tasks) do live = live + 1 end
      log:always('V128RTCELL PROG completed=%d seq=%d live=%d adds=%d removes=%d',
         k.completed, k.seq, live, _rec.adds, _rec.removes)
   end)

   local function make_task(label, on_done)
      local loc = radiant.entities.get_world_grid_location(citizen)
      if not loc then
         k.err = k.err + 1
         return emit()
      end
      local ok, task = pcall(function()
         return tg:create_task('stonehearth:goto_location',
            { location = loc, reason = 'sperf v128 cell ' .. label })
      end)
      if not ok then
         k.err = k.err + 1
         return emit()
      end
      task:notify_completed(function()
         k.completed = k.completed + 1
         radiant.on_game_loop_once('v128 cell next', function()
            pcall(function() task:destroy() end)
            on_done()
         end)
      end)
      task:once()
      task:start()
      return task
   end

   local function sequential(i)
      if i > 100 then
         return emit()
      end
      make_task('seq' .. i, function()
         if k.seq ~= i then
            k.order_ok = 0
         end
         k.seq = i + 1
         sequential(i + 1)
      end)
   end

   local pending = 2
   local function one_done()
      pending = pending - 1
      if pending == 0 then
         sequential(1)
      end
   end
   make_task('con1', one_done)
   make_task('con2', one_done)
   local live = 0
   for _ in pairs(tg._tasks) do live = live + 1 end
   k.concurrent_live = live
end

-- Retirement cell (mods.aoc.v128_retire_cell, default off; G-1191): RETIRE_GROUPS real task groups, each with one
-- real citizen worker and one goto_location task run to completion, then the task and the group destroyed. Then every
-- 5 s a full GC and one untracked task whose ordinary release drives the product's sweep (never called directly);
-- the result counts the tracked groups and tasks still reachable (weak sets) and their pools. Fix (v128_retire on):
-- none of them; control (v128_retire=false): all of them.
local RETIRE_GROUPS = 20

local function _run_retire(nonce)
   local V128 = require 'patches.v128_slots'
   local pop = stonehearth.population:get_population('player_1')
   local citizen = nil
   for _, cz in pop:get_citizens():each() do
      citizen = cz
      break
   end
   assert(citizen, 'no citizen')
   local wg = setmetatable({}, { __mode = 'k' })
   local wt = setmetatable({}, { __mode = 'k' })
   local does = {}
   local k = { completed = 0, err = 0 }
   local finished = false

   local function count(t)
      local n = 0
      for _ in pairs(t) do n = n + 1 end
      return n
   end
   local function pools_left()
      local P, n = V128._test_pools(), 0
      for _, d in ipairs(does) do
         if P[d] then n = n + 1 end
      end
      return n
   end
   local function report(reason)
      if finished then return end
      finished = true
      collectgarbage('collect')
      collectgarbage('collect')
      log:always('V128RETIRECELL RESULT nonce=%s schema=1 retire=%s groups=%d completed=%d retained_groups=%d retained_tasks=%d pools_left=%d pools_retired=%d end=%s err=%d',
         nonce, tostring(radiant.util.get_config('v128_retire', true) == true), RETIRE_GROUPS, k.completed, count(wg),
         count(wt), pools_left(), V128.counters.pools_retired, reason, k.err)
   end
   -- One untracked group and task run to completion and destroyed: its release is the product's sweep trigger.
   local function trigger()
      local tg = stonehearth.tasks:instantiate_task_group('aoc:task_groups:v128_cell')
      tg:add_worker(citizen)
      local task = tg:create_task('stonehearth:goto_location',
         { location = radiant.entities.get_world_grid_location(citizen), reason = 'aoc v128 retire cell trigger' })
      task:notify_completed(function()
         radiant.on_game_loop_once('v128 retire cell trigger done', function()
            pcall(function() task:destroy() end)
            pcall(function() tg:destroy() end)
         end)
      end)
      task:once()
      task:start()
   end
   local function settle()
      local polls = 0
      local iv
      iv = radiant.set_realtime_interval('v128 retire cell settle', 5000, function()
         polls = polls + 1
         collectgarbage('collect')
         local left = pools_left()
         if left == 0 or polls >= 16 then   -- 80 s: deferred unfeeds, native removal, GC, trigger releases
            iv:destroy()
            report(left == 0 and 'retired' or 'timeout')
         else
            local okT, errT = pcall(trigger)
            if not okT then
               k.err = k.err + 1
               log:always('V128RETIRECELL trigger error: %s', tostring(errT))
            end
         end
      end)
   end
   local function one(i)
      if finished then return end
      if i > RETIRE_GROUPS then return settle() end
      local ok, err = pcall(function()
         local tg = stonehearth.tasks:instantiate_task_group('aoc:task_groups:v128_cell')
         wg[tg] = true
         does[#does + 1] = tg:get_dispatcher_activity()
         tg:add_worker(citizen)
         local loc = radiant.entities.get_world_grid_location(citizen)
         local task = tg:create_task('stonehearth:goto_location', { location = loc, reason = 'aoc v128 retire cell ' .. i })
         wt[task] = true
         task:notify_completed(function()
            k.completed = k.completed + 1
            radiant.on_game_loop_once('v128 retire cell next', function()
               pcall(function() task:destroy() end)
               pcall(function() tg:destroy() end)
               one(i + 1)
            end)
         end)
         task:once()
         task:start()
      end)
      if not ok then
         k.err = k.err + 1
         log:always('V128RETIRECELL error: %s', tostring(err))
         report('error')
      end
   end
   radiant.set_realtime_timer('v128 retire cell watchdog', 240000, function() report('watchdog') end)
   one(1)
end

function V128Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v128_retire_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v128_nonce', 'none'))   -- bound to the run nonce by cells_boot
      log:always('PATCH v128_retire_cell ARMED nonce=%s', nonce)
      radiant.set_realtime_timer('v128 retire cell start', 45000, function()
         local ok, err = pcall(_run_retire, nonce)
         if not ok then
            log:always('V128RETIRECELL RESULT nonce=%s schema=1 retire=%s groups=%d completed=-1 retained_groups=-1 retained_tasks=-1 pools_left=-1 pools_retired=-1 end=install_error err=1 msg=%s',
               nonce, tostring(radiant.util.get_config('v128_retire', true) == true), RETIRE_GROUPS, tostring(err))
         end
      end)
   end
   if radiant.util.get_config('v128_cell', false) ~= true then
      log:always('PATCH v128_cell SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v128_cell_nonce', 'none'))
   local ok, err = pcall(_install_recorder)
   if not ok then
      log:always('V128RTCELL recorderfel: %s', tostring(err))
      return
   end
   log:always('PATCH v128_cell ARMED nonce=%s', nonce)
   radiant.set_realtime_timer('v128 cell start', 45000, function()
      local ok2, err2 = pcall(_run, nonce)
      if not ok2 then
         log:always('V128RTCELL korfel: %s', tostring(err2))
         log:always('V128RTCELL RESULT nonce=%s schema=1 completed=-1 order_ok=-1 concurrent_live=-1 adds=-1 removes=-1 distinct_keys=-1 err=1', nonce)
      end
   end)
end

return V128Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file eb6ae31e
