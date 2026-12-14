--[[
   V111CELL (gate v111_cell, default OFF) -- disposable fixture for the
   G-644 p6 + G-645 p5 binding legs. Runs inline at
   aoc:benchmark:world_ready. The cell boot keeps both fix gates OFF
   (their G-645 default) and drives the installs itself through the
   fixture TXN surface, which makes the retry/fault arm testable
   against the real slots:

     retry arm : TXN with the fault arm -> must fail AND roll back
                 (sentinel slot raw-empty again); a clean TXN after it
                 must succeed -- the G-645 p2 retry rule in action.
     synthetic : factory token semantics, real task group,
                 create-throw, unknown rating passthrough, forced-wrap
                 destroy legs (all from R108b).
     natural   : spawn multi-quality wood so ACE's
                 ingredient_has_multiple_qualities(wood) turns true and
                 the REAL line-42 rating_fn reaches the seam guard;
                 wait for natural successful completion (the
                 __action_stopped -> _destroy path), verify the token
                 fell, then a late callback must answer numeric 0.
]]

local Point3 = _radiant.csg.Point3

local V111C = require 'patches.v111_collect_seam'
local V111T = require 'patches.v111_ace_teardown'

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v111cell'))
local _installed = false
local PLAYER = 'player_1'

local function _row(tag, ok, detail)
   log:always('V111CELL %s %s%s', tag, ok and 'PASS' or 'FAIL',
      detail and (' ' .. detail) or '')
   return ok
end

local function _run()
   local pass, fail = 0, 0
   local function chk(tag, ok, detail)
      if _row(tag, ok, detail) then pass = pass + 1 else fail = fail + 1 end
   end

   -- 0) Retry/fault arms against the REAL slots (fix gates are off in
   -- the cell boot, so nothing is installed yet).
   local TaskGroup = radiant.mods.require('stonehearth.services.server.tasks.task_group')
   local okF, errF = V111C._test_txn('v111_collect_fix:after_sentinel')
   chk('collect_fault_rollback', (not okF) and rawget(TaskGroup, '_sperf_v111c') == nil,
      'err=' .. tostring(errF))
   local okC, errC = V111C._test_txn()
   chk('collect_retry_install', okC == true and rawget(TaskGroup, '_sperf_v111c') == true,
      okC and '' or ('err=' .. tostring(errC)))
   local svc = stonehearth.presence
   local okF2, errF2 = V111T._test_txn('v111_teardown_fix:before_mut')
   chk('presence_fault_rollback', (not okF2) and rawget(svc, 'is_multiplayer') == nil,
      'err=' .. tostring(errF2))
   local okC2, errC2 = V111T._test_txn()
   chk('presence_retry_install', okC2 == true and rawget(svc, 'is_multiplayer') ~= nil,
      okC2 and '' or ('err=' .. tostring(errC2)))

   -- 1) Factory token semantics.
   local calls = 0
   local orig_fn = function(a) calls = calls + 1; return 0.7 end
   local token = { alive = true }
   local g = V111C._test_make(token, orig_fn)
   local r1 = g('x')
   chk('factory_live_delegation', r1 == 0.7 and calls == 1, 'r=' .. tostring(r1) .. ' calls=' .. calls)
   token.alive = false
   local r2 = g('x')
   chk('factory_dead_zero', r2 == 0 and type(r2) == 'number' and calls == 1,
      'r=' .. tostring(r2) .. ' calls=' .. calls)

   -- 2-4) Task group, create-throw, unknown rating.
   local tg = stonehearth.tasks:instantiate_task_group('stonehearth:task_groups:orchestrated_crafting')
   chk('taskgroup_created', tg ~= nil)
   local okT, errT = pcall(function()
      return tg:create_task('aoc:finns_ej', {})
   end)
   chk('create_throw', (not okT) and tostring(errT):find('not declared', 1, true) ~= nil,
      'err=' .. tostring(errT))
   V111C._spy = {}
   local own_fn = function() return 1 end
   local okU, taskU = pcall(function()
      return tg:create_task('stonehearth:collect_ingredient', { rating_fn = own_fn })
   end)
   chk('unknown_rating_passthrough', okU and taskU ~= nil
      and (V111C._spy.unwrapped or 0) == 1 and #V111C._spy == 0,
      'unwrapped=' .. tostring(V111C._spy.unwrapped) .. ' wrapped=' .. #V111C._spy)
   if okU and taskU then pcall(function() taskU:destroy() end) end

   -- 5) Destroy/token legs through the exact wrap code (forced path).
   local force_calls = 0
   local force_fn = function() force_calls = force_calls + 1; return 0.5 end
   V111C._spy.force_fn = force_fn
   local okW, taskW = pcall(function()
      return tg:create_task('stonehearth:collect_ingredient', { rating_fn = force_fn })
   end)
   local entry = (#V111C._spy >= 1) and V111C._spy[#V111C._spy] or nil
   chk('forced_wrap_capture', okW and taskW ~= nil and entry ~= nil and entry.task == taskW)
   if entry then
      local gLive = entry.guarded('a', 'b', 'c', 'd')
      chk('wrapped_live_delegation', gLive == 0.5 and force_calls == 1,
         'r=' .. tostring(gLive) .. ' calls=' .. force_calls)
      local okD = pcall(function() entry.task:destroy() end)
      chk('abort_destroy_token', okD and entry.token.alive == false,
         'alive=' .. tostring(entry.token.alive))
      local okD2 = pcall(function() entry.task:destroy() end)
      chk('double_destroy', okD2 and entry.token.alive == false)
      local okL, rL = pcall(entry.guarded, nil, nil, nil, nil)
      chk('late_callback_zero', okL and rL == 0 and type(rL) == 'number' and force_calls == 1,
         'r=' .. tostring(rL) .. ' calls=' .. force_calls)
   end
   -- 5b) G-646 p6 foreign-raw-slot legs, through the exact wrap code
   -- via the fixture pre_wrap hook (a foreign _destroy planted in the
   -- raw instance slot BEFORE the wrap decision).
   local foreign_calls = 0
   local foreign_saw_alive = nil
   local fEntry = nil
   V111C._spy.pre_wrap = function(task)
      local class_destroy = task._destroy
      rawset(task, '_destroy', function(tself, ...)
         foreign_calls = foreign_calls + 1
         foreign_saw_alive = fEntry and fEntry.token.alive
         return class_destroy(tself, ...)
      end)
   end
   local force2_calls = 0
   local force_fn2 = function() force2_calls = force2_calls + 1; return 0.4 end
   V111C._spy.force_fn = force_fn2
   local okW2, taskW2 = pcall(function()
      return tg:create_task('stonehearth:collect_ingredient', { rating_fn = force_fn2 })
   end)
   V111C._spy.pre_wrap = nil
   fEntry = (#V111C._spy >= 1) and V111C._spy[#V111C._spy] or nil
   chk('foreign_raw_capture', okW2 and taskW2 ~= nil and fEntry ~= nil and fEntry.task == taskW2)
   if fEntry then
      pcall(function() fEntry.task:destroy() end)
      chk('foreign_called_once_token_first', foreign_calls == 1 and foreign_saw_alive == false,
         'calls=' .. foreign_calls .. ' saw_alive=' .. tostring(foreign_saw_alive))
      local okL3, rL3 = pcall(fEntry.guarded, nil, nil, nil, nil)
      chk('foreign_late_callback_zero', okL3 and rL3 == 0 and type(rL3) == 'number' and force2_calls == 0,
         'r=' .. tostring(rL3) .. ' orig_calls=' .. force2_calls)
   end
   -- Non-callable raw slot: the token must die immediately (fail
   -- closed) since no terminal exists.
   V111C._spy.pre_wrap = function(task)
      rawset(task, '_destroy', 42)
   end
   local force3_fn = function() return 0.3 end
   V111C._spy.force_fn = force3_fn
   local okW3, taskW3 = pcall(function()
      return tg:create_task('stonehearth:collect_ingredient', { rating_fn = force3_fn })
   end)
   V111C._spy.pre_wrap = nil
   V111C._spy.force_fn = nil
   local nEntry = (#V111C._spy >= 1) and V111C._spy[#V111C._spy] or nil
   chk('noncallable_raw_failclosed', okW3 and nEntry ~= nil and nEntry.token.alive == false,
      'alive=' .. tostring(nEntry and nEntry.token.alive))
   if okW3 and taskW3 then
      pcall(function()
         rawset(taskW3, '_destroy', nil)
         taskW3:destroy()
      end)
   end

   -- Fresh spy list: the natural leg must never read the fixture entries.
   V111C._spy = {}

   -- 6) G-646 p7: the REAL craft pipeline, end to end. The cell spawns
   -- BOTH qualities (q1+q2) of the same iconic wood URI into the
   -- player inventory, waits until the usable-item tracker actually
   -- shows two distinct qualities for that URI, then queues a genuine
   -- carpenter recipe through the player's ordinary order list. No
   -- fake rating_fn, no direct helper calls: the seam must be hit by
   -- ACE's own line-42 closure, rate live, complete via _destroy, and
   -- only then answer 0 on a late callback.
   local LOG_URI = 'stonehearth:resources:wood:oak_log'
   local fdata = radiant.entities.get_component_data(LOG_URI, 'stonehearth:entity_forms')
   local iconic_uri = fdata and fdata.iconic_form or LOG_URI
   local spawned = {}
   local okQ, errQ = pcall(function()
      local inv = stonehearth.inventory:get_inventory(PLAYER)
      local iq_lib = require 'stonehearth_ace.lib.item_quality.item_quality_lib'
      for i = 1, 6 do
         local q = (i <= 3) and 1 or 2
         local e = radiant.entities.create_entity(LOG_URI, { owner = PLAYER })
         local world = e
         local forms = e:get_component('stonehearth:entity_forms')
         if forms and forms:get_iconic_entity() then
            world = forms:get_iconic_entity()
         end
         if q > 1 then
            -- ACE's canonical quality path (fires the tracker's
            -- item_quality_added flow; raw initialize_quality does not).
            iq_lib.apply_quality(world, q)
         end
         radiant.terrain.place_entity(world, Point3(2 + i, 1, 2))
         inv:add_item(world)
         spawned[#spawned + 1] = world
      end
   end)
   chk('quality_pair_spawned', okQ, okQ and '' or ('err=' .. tostring(errQ)))

   -- The tracker may key iconics on either the root or the iconic uri
   -- (the material branch iterates catalog uris); accept two distinct
   -- qualities under EITHER key, and log what the keys actually hold.
   local function _key_qualities(td, key)
      if not td:contains(key) then return -1 end
      local entry = td:get(key)
      local c = 0
      local names = {}
      for k in pairs(entry.item_qualities or {}) do
         c = c + 1
         names[#names + 1] = tostring(k)
      end
      return c, table.concat(names, ',')
   end
   local _dumped = false
   local function _tracker_qualities()
      local best = -1
      local okT = pcall(function()
         local inv = stonehearth.inventory:get_inventory(PLAYER)
         local td = inv:get_item_tracker('stonehearth:usable_item_tracker'):get_tracking_data()
         local cR, nR = _key_qualities(td, LOG_URI)
         local cI, nI = _key_qualities(td, iconic_uri)
         if not _dumped then
            _dumped = true
            log:always('V111CELL tracker_keys root=%d(%s) iconic=%d(%s)',
               cR, tostring(nR), cI, tostring(nI))
         end
         best = math.max(cR, cI)
      end)
      if not okT then return -1 end
      return best
   end

   local phase = 'tracker'
   local ordered = false
   local checks = 0
   local iv
   iv = stonehearth.calendar:set_interval('v111cell natural poll', '20m', function()
      checks = checks + 1
      local done = false
      if phase == 'tracker' then
         local nq = _tracker_qualities()
         if nq >= 2 then
            local t1 = _row('tracker_two_qualities', true, 'qualities=' .. nq .. ' checks=' .. checks)
            if t1 then pass = pass + 1 else fail = fail + 1 end
            -- Queue ONE real carpenter order through the ordinary list
            -- (the exact village_setup form).
            local okO, errO = pcall(function()
               -- queue_order_if_possible resolves the recipe from the
               -- job's own craftable list (already normalized), so the
               -- order carries the exact shape every ACE order check
               -- expects -- hand-built recipe tables broke on a nil
               -- workshop uri in _has_valid_workshop (R117/R118).
               local job_info = stonehearth.job:get_job_info(PLAYER, 'stonehearth:jobs:carpenter')
               -- Returns the queued order object (truthy) on success.
               local queued = job_info:queue_order_if_possible('stonehearth:furniture:not_much_of_a_bed', 1)
               assert(queued, 'queue_order_if_possible=' .. tostring(queued))
            end)
            if _row('real_order_queued', okO, okO and '' or ('err=' .. tostring(errO))) then
               pass = pass + 1
            else
               fail = fail + 1
            end
            ordered = okO
            phase = 'capture'
         elseif checks >= 30 then
            _row('tracker_two_qualities', false, 'trackern nadde aldrig tva kvaliteter (nq=' .. tostring(nq) .. ')')
            fail = fail + 1
            done = true
         end
      elseif phase == 'capture' then
         local spy = V111C._spy
         if spy and #spy >= 1 then
            local e = spy[1]
            if e.token.alive == false then
               local n1 = _row('natural_line42_completion_token', true, 'checks=' .. checks)
               local okL2, rL2 = pcall(e.guarded, nil, nil, nil, nil)
               local n2 = _row('natural_late_callback_zero', okL2 and rL2 == 0 and type(rL2) == 'number',
                  'r=' .. tostring(rL2))
               if n1 then pass = pass + 1 else fail = fail + 1 end
               if n2 then pass = pass + 1 else fail = fail + 1 end
               done = true
            elseif checks >= 70 then
               _row('natural_line42_completion_token', false, 'task fangad men completion uteblev')
               fail = fail + 1
               done = true
            end
         elseif checks >= 70 then
            _row('natural_line42_capture', false, 'ingen naturlig line-42-task inom fonstret')
            fail = fail + 1
            done = true
         end
      end
      if done then
         V111C._spy = nil
         iv:destroy()
         -- Cleanup without save residue: drop leftover spawned items.
         pcall(function()
            for _, w in ipairs(spawned) do
               if w and w:is_valid() then
                  radiant.entities.destroy_entity(w)
               end
            end
         end)
         log:always('V111CELL FINAL pass=%d fail=%d ordered=%s', pass, fail, tostring(ordered))
      end
   end)

   log:always('V111CELL ARMED (retry+synthetic done: pass=%d fail=%d; natural line-42 leg polling)', pass, fail)
end

function CELL.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v111_cell', false) ~= true then
      return
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
      local ok, err = pcall(_run)
      if not ok then
         log:always('V111CELL FAIL korfel=' .. tostring(err))
      end
   end)
   log:always('PATCH v111_cell ARMED (world_ready-rutten)')
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9bb076dc
