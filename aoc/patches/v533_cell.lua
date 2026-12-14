--[[
   V-533 harness fixture (route aoc:drive_v533 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). A REAL finite task (G-913 auto cell, "disposable firepit light"): a stock firepit placed for
   player_1 and its own FirepitComponent:_init_gather_wood_task(), the placement group's light_firepit task with
   :once(), so one worker (A) holds the only slot while every other placement worker's TaskAction waits. `abort`
   removes A from the placement task group (TaskGroup:remove_worker -> A's custom action leaves its AI), which stops
   A's action and frees the slot through Task:__action_stopped (work_availability_changed, async); the waiting
   workers' parents are untouched. Whether and how fast another worker retakes the slot is what the legs compare.
     state     the module counters and the installed flag (read-only)
     setup     place the firepit (root entity, real terrain height) and start its light task
     task      the task's state, running actions (worker ids), group size, lit flag, live waiters, counters
     abort     remove the running worker A from the placement group (once per generation)
     teardown  re-add A, destroy the firepit (its task with it)
]]

local Point3 = _radiant.csg.Point3
local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v533cell'))
local URI = 'stonehearth:decoration:firepit'
local fx = { generation = 0, firepit = nil, aborted = nil, group = nil }

-- server-side stamps for the retake latency (G1006: the host poll adds its own ~8 s): realtime microseconds and game
-- time at the removal of A, and at the first successful start of another worker's action on the same task, taken in
-- a wrapper on that task instance only (removed at teardown)
local function _us()
   if _host and type(_host.get_realtime_us) == 'function' then return _host:get_realtime_us() end
   return radiant.get_realtime() * 1000000
end
local function _arm_retake_stamp(task)
   fx.t_abort_us, fx.t_abort_game, fx.t_retake_us, fx.t_retake_game, fx.retake_id = _us(), radiant.gamestate.now(), nil, nil, nil
   if rawget(task, '__action_try_start') then return end
   local orig = task.__action_try_start
   rawset(task, '__action_try_start', function(self, action, worker)
      local started = orig(self, action, worker)
      if started and not fx.t_retake_us then
         local e = action and action:get_entity()
         if e and e ~= fx.aborted then
            fx.t_retake_us, fx.t_retake_game, fx.retake_id = _us(), radiant.gamestate.now(), e:get_id()
         end
      end
      return started
   end)
   fx.stamped_task = task
end

local function _counters(out)
   local V = require('patches.v533_finitewake')
   for k, v in pairs(V.counters or {}) do
      if k ~= 'n' and type(v) == 'number' then out['c_' .. k] = v end
   end
   local TA = radiant.mods.require('stonehearth.services.server.tasks.task_action')
   out.installed_n = (TA and rawget(TA, '_aoc_v533') == true) and 1 or 0
end

function CELL.state()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function _task()
   local e = fx.firepit
   if not (e and e:is_valid()) then return nil end
   local fp = e:get_component('stonehearth:firepit')
   return fp and fp._light_task, fp
end

function CELL.task()
   local out = { ok_n = 0, generation = fx.generation }
   local ok, err = pcall(function()
      _counters(out)
      local task, fp = _task()
      out.has_task = task ~= nil
      if task then
         out.task_state = tostring(rawget(task, '_state'))
         local ids = {}
         for action in pairs(task._running_actions or {}) do
            local ent = action:get_entity()
            ids[#ids + 1] = ent and ent:is_valid() and ent:get_id() or -1
         end
         table.sort(ids)
         out.running = #ids
         out.running_ids = table.concat(ids, ',')
         local group = task._task_group
         local w = 0
         for _ in pairs(group and group:get_workers() or {}) do w = w + 1 end
         out.group_workers = w
      end
      out.lit = fp ~= nil and fp:is_lit() == true
      out.aborted_id = fx.aborted and fx.aborted:is_valid() and fx.aborted:get_id() or -1
      if fx.t_abort_us and fx.t_retake_us then
         out.retake_server_ms = math.floor((fx.t_retake_us - fx.t_abort_us) / 1000 + 0.5)
         out.retake_game_s = (fx.t_retake_game - fx.t_abort_game) / 9   -- 9 ticks per calendar second
         out.retake_by = fx.retake_id
      elseif fx.t_abort_us then
         out.since_abort_server_ms = math.floor((_us() - fx.t_abort_us) / 1000 + 0.5)
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.setup()
   fx.generation = fx.generation + 1
   local out = { ok_n = 0, generation = fx.generation }
   local ok, err = pcall(function()
      assert(not (fx.firepit and fx.firepit:is_valid()), 'firepit already placed')
      fx.aborted, fx.group = nil, nil
      require('patches.v533_finitewake')._cell_active = true   -- wakes in this fixture never book the product receipt
      local town = stonehearth.town:get_town('player_1')
      local banner = town and town:get_banner()
      local origin = town and (town:get_landing_location() or (banner and radiant.entities.get_world_grid_location(banner)))
      assert(origin, 'no town origin for player_1')
      local loc = radiant.terrain.get_point_on_terrain(Point3(origin.x + 32, origin.y, origin.z + 32))
      local e = radiant.entities.create_entity(URI, { owner = 'player_1' })
      radiant.terrain.place_entity(e, loc, { force_iconic = false })
      fx.firepit = e
      local fp = e:get_component('stonehearth:firepit')
      assert(fp, 'no firepit component')
      fp:_init_gather_wood_task()   -- the component's own once() light task in the placement group
      -- the disposable firepit's sunrise/sunset alarms would replace or end this task mid-measurement (placed 32 out so the
      -- slot holder's fetch-and-light trip outlasts the abort; at +14 it lit the fire within ~14 s, cells_fix_20261002_074803)
      for _, k in ipairs({ '_sunrise_alarm', '_sunset_alarm' }) do
         if fp[k] then fp[k]:destroy(); fp[k] = nil end
      end
      out.firepit_id = e:get_id()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V533CELL setup generation=%d ok=%d firepit=%s err=%s', fx.generation, out.ok_n, tostring(out.firepit_id), tostring(out.err))
   return out
end

function CELL.abort()
   local out = { ok_n = 0, generation = fx.generation }
   local ok, err = pcall(function()
      assert(not fx.aborted, 'already aborted this generation')
      local task = _task()
      assert(task, 'no light task')
      local action = next(task._running_actions or {})
      assert(action, 'no running action to abort')
      local a = action:get_entity()
      fx.group = task._task_group
      fx.aborted = a
      _arm_retake_stamp(task)
      fx.group:remove_worker(a)
      out.aborted_id = a:get_id()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V533CELL abort generation=%d ok=%d worker=%s err=%s', fx.generation, out.ok_n, tostring(out.aborted_id), tostring(out.err))
   return out
end

-- In ONE call: when the light task has a running action, remove its worker at once (cells_fix_20261002_080635: the
-- holder lit the fire within ~9 s, faster than a detect-then-abort RPC pair). Before A holds the slot it only reports.
function CELL.abort_if_running()
   if fx.aborted then return CELL.task() end
   local task = _task()
   local action = task and next(task._running_actions or {})
   if not action then
      local out = CELL.task()
      out.waiting_for_holder = true
      return out
   end
   local before = {}
   _counters(before)
   local r = CELL.abort()
   local out = CELL.task()
   out.aborted_now = r.ok_n == 1
   out.abort_err = r.err
   out.armed_at_abort = before.c_armed or 0
   out.retired_at_abort = before.c_retired or 0
   return out
end

function CELL.teardown()
   local out = { ok_n = 0, generation = fx.generation, readded = 0, destroyed = 0 }
   local ok, err = pcall(function()
      if fx.group and fx.aborted and fx.aborted:is_valid() then
         fx.group:add_worker(fx.aborted)
         out.readded = 1
      end
      if fx.stamped_task then rawset(fx.stamped_task, '__action_try_start', nil) end
      if fx.firepit and fx.firepit:is_valid() then
         radiant.entities.destroy_entity(fx.firepit)
         out.destroyed = 1
      end
      fx.firepit, fx.aborted, fx.group, fx.stamped_task = nil, nil, nil, nil
      fx.t_abort_us, fx.t_retake_us = nil, nil
      require('patches.v533_finitewake')._cell_active = false
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V533CELL teardown generation=%d readded=%d destroyed=%d err=%s', fx.generation, out.readded, out.destroyed, tostring(out.err))
   return out
end

function CELL.drive(cmd)
   if cmd == 'state' then return CELL.state() end
   if cmd == 'task' then return CELL.task() end
   if cmd == 'setup' then return CELL.setup() end
   if cmd == 'abort' then return CELL.abort() end
   if cmd == 'abort_if_running' then return CELL.abort_if_running() end
   if cmd == 'teardown' then return CELL.teardown() end
   error('unknown V-533 command ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file eb055be5
