--[[
   V-179 cell, oracle v2: deterministic, fully isolated carrier
   for the lua_subprofiler x v060_fix config matrix.

   Plain Lua against the LIVE composed class bodies: a bare TaskFeeder
   instance and a bare task-group table exercise stock/fixed _feed and
   _check_work_order with mock workers whose components only keep
   ledgers. Two SEPARATE descriptors keep the parent (TaskGroup) and
   child (TaskFeeder) action ledgers apart. Per-instance _feed/_unfeed
   entry wrappers count every entry -- manual and replica-generated --
   and delegate to the final live class bodies, so a profiler delta can
   be required to match feed entries EXACTLY.

   The RESULT line is deferred until two game-loop turns after the
   cell, and requires the deferred-unfeed listener to have cleared,
   the pending table to be empty, and every wrapped class body to be
   identity-unchanged. Unexpected component lookups or unknown action
   descriptors land in a trap counter that must stay zero.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v179cell'))

local V179Fixture = {}

local _installed = false

local function _run_cell()
   local c = {
      ctrl_child_adds = 0,
      dis_child_adds = 0, dis_skips = 0,
      cwo_child_adds = 0, cwo_child_removes = 0,
      cwo_parent_adds = 0, cwo_parent_removes = 0,
      unfeed_entries = 0, refeed_entries = 0,
      feed_entries = 0,
      prof_delta = -1, traps = 0, err = 0,
   }

   local TF = require 'stonehearth.services.server.tasks.task_feeder'
   local TG = require 'stonehearth.services.server.tasks.task_group'
   assert(type(TF._feed) == 'function', '_feed missing')
   assert(type(TF._unfeed) == 'function', '_unfeed missing')
   assert(type(TG._check_work_order) == 'function', '_check_work_order missing')

   local fix_on = rawget(TF, '_sperf_v060') == true
   -- Counters via the aoc global (set by v590_luaprof.install); the
   -- sibling-module require path silently failed in the L2 run.
   local sp = rawget(_G, 'aoc')
   local prof = sp and sp.v590_counters or nil
   local prof_on = prof ~= nil and type(prof.prof_task_feed_calls) == 'number'
   log:always('V179CELL prof resolve: global=%s calls=%s',
      tostring(prof ~= nil), prof and tostring(prof.prof_task_feed_calls) or 'nil')
   local prof0 = prof_on and prof.prof_task_feed_calls or 0

   -- Identity baseline for the POST digest.
   local pre_feed, pre_unfeed, pre_cwo = TF._feed, TF._unfeed, TG._check_work_order

   local cell_log = require('lib.quiet_log').wrap(radiant.log.create_logger('v179cell.rig'))

   -- Separate descriptors keep parent and child ledgers independent.
   local parent_action = { name = 'v179 parent action' }
   local child_action = { name = 'v179 child action' }

   local function mk_worker(id, wo_enabled)
      local rec = { child_adds = 0, child_removes = 0,
                    parent_adds = 0, parent_removes = 0,
                    wo_enabled = wo_enabled }
      local function classify(action, delta)
         if action == child_action then
            if delta > 0 then rec.child_adds = rec.child_adds + 1
            else rec.child_removes = rec.child_removes + 1 end
         elseif action == parent_action then
            if delta > 0 then rec.parent_adds = rec.parent_adds + 1
            else rec.parent_removes = rec.parent_removes + 1 end
         else
            c.traps = c.traps + 1   -- unknown descriptor
         end
      end
      local ai_component = {
         add_custom_action = function(_, action) classify(action, 1) end,
         remove_custom_action = function(_, action) classify(action, -1) end,
      }
      local wo_component = {
         is_work_order_enabled = function() return rec.wo_enabled end,
      }
      local function component_lookup(_, name)
         if name == 'stonehearth:ai' then
            return ai_component
         elseif name == 'stonehearth:work_order' then
            return wo_component
         end
         c.traps = c.traps + 1   -- unexpected component lookup
         return nil
      end
      rec.worker = {
         get_id = function() return id end,
         is_valid = function() return true end,
         get_component = component_lookup,
         -- _process_deferred_unfed_workers uses add_component
         -- (task_feeder.lua:137); same lookup, never creates.
         add_component = component_lookup,
      }
      return rec
   end

   local w_ctrl = mk_worker(910001, true)
   local w_dis = mk_worker(910002, true)
   local w_cwo = mk_worker(910003, true)

   local tg = {
      _workers = {
         [910001] = w_ctrl.worker,
         [910002] = w_dis.worker,
         [910003] = w_cwo.worker,
      },
      _disabled_workers = { [910002] = true },
      _work_order_tag = 'v179_mock_tag',
      _task_group_action = parent_action,
      _tasks = {},
      _log = cell_log,
      get_workers = function(self) return self._workers end,
   }
   -- Trap any field the live bodies read that the fixture did not
   -- anticipate (task/utility/completion/action-index surfaces). Known
   -- fields are populated above, so __index only fires for unknowns.
   setmetatable(tg, { __index = function()
      c.traps = c.traps + 1
      return nil
   end })

   local feeder = setmetatable({
      _task_group = tg,
      _task_action = child_action,
      _workers_pending_unfeed = {},
      _log = cell_log,
      _worker_added_listener = { sentinel = true },  -- 'started' marker for the v060 replica
   }, { __index = TF })
   tg._tasks[1] = feeder

   -- Per-instance entry wrappers shadow the class lookup, so every entry,
   -- class lookup, so EVERY entry -- ours and the replica's refeed --
   -- counts here and then delegates to the final live class body
   -- (which the profiler wraps at class level: prof_delta must equal
   -- feed_entries exactly).
   feeder._feed = function(self, worker, ...)
      c.feed_entries = c.feed_entries + 1
      return pre_feed(self, worker, ...)
   end
   feeder._unfeed = function(self, worker, ...)
      c.unfeed_entries = c.unfeed_entries + 1
      return pre_unfeed(self, worker, ...)
   end

   -- 1) Positive control: enabled worker must receive the child action.
   feeder:_feed(w_ctrl.worker)
   c.ctrl_child_adds = w_ctrl.child_adds

   -- 2) Disabled worker: the matrix pivot.
   feeder:_feed(w_dis.worker)
   c.dis_child_adds = w_dis.child_adds
   c.dis_skips = (w_dis.child_adds == 0) and 1 or 0

   -- 3) _check_work_order roundtrip. Feed w_cwo FIRST: the v060
   --    replica's unfeed-on-disable only fires for workers marked in
   --    _sperf_fed by the fix wrapper (v591_wins:214-217).
   feeder:_feed(w_cwo.worker)
   assert(w_cwo.child_adds == 1, 'cwo pre-feed did not delegate')

   local entries_before = c.unfeed_entries
   w_cwo.wo_enabled = false
   TG._check_work_order(tg, w_cwo.worker)
   local unfeed_delta = c.unfeed_entries - entries_before
   assert(tg._disabled_workers[910003], 'disable branch did not set the flag')

   local feeds_before = c.feed_entries
   w_cwo.wo_enabled = true
   TG._check_work_order(tg, w_cwo.worker)
   c.refeed_entries = c.feed_entries - feeds_before
   assert(not tg._disabled_workers[910003], 'enable branch did not clear the flag')

   c.cwo_child_adds = w_cwo.child_adds
   c.cwo_child_removes = w_cwo.child_removes
   c.cwo_parent_adds = w_cwo.parent_adds
   c.cwo_parent_removes = w_cwo.parent_removes
   -- unfeed_entries reports the roundtrip delta, not lifetime total.
   c.unfeed_entries = unfeed_delta

   if prof_on then
      c.prof_delta = prof.prof_task_feed_calls - prof0
   end

   local ctx = {
      c = c, fix_on = fix_on, prof_on = prof_on,
      feeder = feeder, tg = tg,
      pre_feed = pre_feed, pre_unfeed = pre_unfeed, pre_cwo = pre_cwo,
      w_ctrl = w_ctrl, w_dis = w_dis, w_cwo = w_cwo,
      TF = TF, TG = TG,
      -- Full identity baseline: descriptors, worker objects,
      -- taskgroup maps and feeder wiring must be the SAME objects after
      -- the cell and both post turns.
      id_parent = parent_action, id_child = child_action,
      id_workers = { w_ctrl.worker, w_dis.worker, w_cwo.worker },
      id_workers_map = tg._workers,
      id_disabled_map = tg._disabled_workers,
      id_tasks = tg._tasks,
      id_feeder_action = feeder._task_action,
   }
   return ctx
end

-- POST runs two game-loop turns after the cell so the
-- deferred-unfeed listener has provably fired and cleared.
local function _post_and_report(nonce, ctx)
   local c = ctx.c
   local pending_empty = next(ctx.feeder._workers_pending_unfeed) == nil
   local gameloop_clear = ctx.feeder._gameloop_listener == nil
   local tgr = ctx.tg
   local digest_ok = (ctx.TF._feed == ctx.pre_feed)
      and (ctx.TF._unfeed == ctx.pre_unfeed)
      and (ctx.TG._check_work_order == ctx.pre_cwo)
      and (ctx.w_ctrl.child_adds == 1) and (ctx.w_ctrl.child_removes == 0)
      -- Control and disabled workers must be untouched by the cwo round.
      and (ctx.w_dis.child_removes == 0)
      and (ctx.w_ctrl.parent_adds == 0) and (ctx.w_dis.parent_adds == 0)
      -- Object identities: descriptors, maps and wiring unchanged.
      and rawget(tgr, '_task_group_action') == ctx.id_parent
      and ctx.feeder._task_action == ctx.id_child
      and rawget(tgr, '_workers') == ctx.id_workers_map
      and rawget(tgr, '_disabled_workers') == ctx.id_disabled_map
      and rawget(tgr, '_tasks') == ctx.id_tasks
      and tgr._workers[910001] == ctx.id_workers[1]
      and tgr._workers[910002] == ctx.id_workers[2]
      and tgr._workers[910003] == ctx.id_workers[3]
      and next(tgr._disabled_workers) == 910002
      and next(tgr._disabled_workers, 910002) == nil

   log:always('V179CELL RESULT nonce=%s prof=%d fix=%d ctrl_child_adds=%d dis_child_adds=%d dis_skips=%d cwo_child_adds=%d cwo_child_removes=%d cwo_parent_adds=%d cwo_parent_removes=%d unfeed_entries=%d refeed_entries=%d pending_empty=%d gameloop_clear=%d feed_entries=%d prof_delta=%d traps=%d digest=%d err=%d',
      nonce, ctx.prof_on and 1 or 0, ctx.fix_on and 1 or 0,
      c.ctrl_child_adds, c.dis_child_adds, c.dis_skips,
      c.cwo_child_adds, c.cwo_child_removes,
      c.cwo_parent_adds, c.cwo_parent_removes,
      c.unfeed_entries, c.refeed_entries,
      pending_empty and 1 or 0, gameloop_clear and 1 or 0,
      c.feed_entries, c.prof_delta, c.traps,
      digest_ok and 1 or 0, c.err)
end

function V179Fixture.install(ctx_name)
   if _installed or ctx_name ~= 'server' then
      return
   end
   _installed = true
   local enabled = radiant.util.get_config('v179_fixture', false)
   if enabled ~= true then
      log:always('PATCH v179_fixture SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v179_nonce', 'none'))
   log:always('PATCH v179_fixture ARMED nonce=%s', nonce)

   -- Let every install (V591, profiler) and world load settle first.
   radiant.set_realtime_timer('v179 cell start', 20000, function()
      local ctx
      local ok, err = pcall(function()
         ctx = _run_cell()
      end)
      if not ok then
         log:always('V179CELL RESULT nonce=%s err=1 msg=%s', nonce, tostring(err))
         return
      end
      radiant.on_game_loop_once('v179 post turn 1', function()
         radiant.on_game_loop_once('v179 post turn 2', function()
            local ok2, err2 = pcall(_post_and_report, nonce, ctx)
            if not ok2 then
               log:always('V179CELL RESULT nonce=%s err=1 msg=%s', nonce, tostring(err2))
            end
         end)
      end)
   end)
end

return V179Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3e408e9f
