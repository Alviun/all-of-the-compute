
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v049cell'))

local V049Cell = {}

local _installed = false
local _c = {
   started = 0, paused = 0, completed = 0, destroyed = 0,
   stopped = 0,
   other_states = 0,
   t_created = 0, t_fired = 0, t_interval_fires = 0,
   t_predestroyed = 0,
   t_one_err = 0,       -- One-shot callback errors.
   t_int_err = 0,       -- Interval callback errors.
   t_pre_fired = 0,     -- Callbacks fired after pre-destruction.
   ferr = 0,
}

local function _census()
   local Task = require 'stonehearth.services.server.tasks.task'
   assert(type(Task) == 'table', 'Task class is missing')
   assert(type(Task._set_state) == 'function', '_set_state is missing')
   assert(rawget(Task, '_sperf_v049') == nil, 'already probed')
   Task._sperf_v049 = true

   local old_set = Task._set_state
   Task._set_state = function(self, state, ...)
      local ok = pcall(function()
         if state == 'started' then
            _c.started = _c.started + 1
         elseif state == 'paused' then
            _c.paused = _c.paused + 1
         elseif state == 'completed' then
            _c.completed = _c.completed + 1
         elseif state == 'destroyed' then
            _c.destroyed = _c.destroyed + 1
         elseif state == 'stopped' then
            _c.stopped = _c.stopped + 1
         else
            _c.other_states = _c.other_states + 1
         end
      end)
      if not ok then _c.ferr = _c.ferr + 1 end
      local ret = old_set(self, state, ...)
      return ret
   end
end

local function _timer_matrix()
   local handles = {}
   local interval_counts = {}

   -- Thirty one-shots over two game minutes, about 60 seconds at speed 2.
   for i = 1, 30 do
      local h = stonehearth.calendar:set_persistent_timer('aoc v049 oneshot', '2m', function()
         local ok = pcall(function()
            _c.t_fired = _c.t_fired + 1
         end)
         if not ok then _c.t_one_err = _c.t_one_err + 1 end
      end)
      handles['one' .. i] = h
      _c.t_created = _c.t_created + 1
      if i == 1 then
         pcall(function()
            log:always('V049CELL SNAP oneshot1 expire=%s now=%s',
               tostring(h:get_expire_time()), tostring(stonehearth.calendar:get_elapsed_time()))
         end)
      end
   end

   for i = 1, 10 do
      local key = 'int' .. i
      interval_counts[key] = 0
      local h
      h = stonehearth.calendar:set_interval('aoc v049 interval', '1m', function()
         local ok = pcall(function()
            _c.t_interval_fires = _c.t_interval_fires + 1
            interval_counts[key] = interval_counts[key] + 1
            if interval_counts[key] >= 2 and handles[key] then
               handles[key]:destroy()
               handles[key] = nil
            end
         end)
         if not ok then _c.t_int_err = _c.t_int_err + 1 end
      end)
      handles[key] = h
      _c.t_created = _c.t_created + 1
   end

   for i = 1, 10 do
      local idx = i
      local h = stonehearth.calendar:set_persistent_timer('aoc v049 predestroy', '10h', function()
         _c.t_pre_fired = _c.t_pre_fired + 1
         pcall(function()
            log:always('V049CELL SNAP PRE_FIRED idx=%d gametime=%s',
               idx, tostring(stonehearth.calendar:get_elapsed_time()))
         end)
      end)
      handles['pre' .. i] = h
      _c.t_created = _c.t_created + 1
      if i == 1 then
         pcall(function()
            log:always('V049CELL SNAP predestroy1 expire=%s now=%s',
               tostring(h:get_expire_time()), tostring(stonehearth.calendar:get_elapsed_time()))
         end)
      end
   end
   radiant.set_realtime_timer('v049 predestroy sweep', 10000, function()
      for i = 1, 10 do
         local ok = pcall(function()
            local key = 'pre' .. i
            local h = handles[key]
            if h then
               local before = h.is_active and h:is_active()
               h:destroy()
               local after = h.is_active and h:is_active()
               handles[key] = nil
               _c.t_predestroyed = _c.t_predestroyed + 1
               if i == 1 then
                  log:always('V049CELL SNAP sweep1 active_before=%s active_after=%s gametime=%s',
                     tostring(before), tostring(after),
                     tostring(stonehearth.calendar:get_elapsed_time()))
               end
            end
         end)
         if not ok then _c.ferr = _c.ferr + 1 end
      end
   end)

   radiant.set_realtime_timer('v049 task driver', 60000, function()
      local ok_d = pcall(function()
         local ground = nil
         for _, entity in pairs(_radiant.sim.get_all_entities()) do
            if entity and entity:is_valid()
                  and entity:get_component('stonehearth:trapping_grounds') then
               ground = entity
               break
            end
         end
         assert(ground, 'ingen trapping ground funnen for task-drivern')
         local town = stonehearth.town:get_town(ground)
         assert(town, 'ingen town for grounden')
         local function _make_task(leg)
            local t = town:create_task_for_group('stonehearth:task_groups:trapping',
               'stonehearth:trapping:survey_trapping_grounds',
               { trapping_grounds = ground })
            rawset(t, '_sperf_v049_tag', leg or true)
            t:start()
            return t
         end
         local legs = { 'stop', 'destroy', 'double', 'postflush', 'fault' }
         for i = 0, 4 do
            radiant.set_realtime_timer('v049 legtask ' .. i, 2000 + i * 2000, function()
               local ok_t = pcall(function()
                  local t = _make_task(legs[i + 1])
                  radiant.set_realtime_timer('v049 legtask cleanup ' .. i, 8000, function()
                     pcall(function() t:destroy() end)
                  end)
               end)
               if not ok_t then _c.ferr = _c.ferr + 1 end
            end)
         end
      end)
      if not ok_d then
         _c.ferr = _c.ferr + 1
         log:always('V049CELL STEPFEL task_driver')
      end
   end)

   radiant.set_realtime_timer('v049 result', 150000, function()
      local ok = pcall(function()
         local leftover = 0
         for key, h in pairs(handles) do
            if h and key:sub(1, 3) ~= 'one' then
               leftover = leftover + 1
               h:destroy()
               handles[key] = nil
            end
         end
         local v172 = setmetatable({}, { __index = function() return -1 end })
         pcall(function()
            local V172 = require 'patches.v172_fix'
            if type(V172.counters) == 'table' then
               -- Keep the -1 default BEHIND the real table: leg-only
               -- counters are absent when the leg fixture is unarmed,
               -- and %d on nil turned a green RESULT into INCOMPLETE
               -- (mega14b).
               v172 = setmetatable({}, { __index = function(_, k)
                  local v = V172.counters[k]
                  if v == nil then return -1 end
                  return v
               end })
            end
         end)
         log:always('V049CELL RESULT started=%d stopped=%d paused=%d completed=%d destroyed=%d other=%d t_created=%d t_fired=%d t_interval_fires=%d t_predestroyed=%d t_one_err=%d t_int_err=%d t_pre_fired=%d leftover=%d armed=%d fired=%d gen_skips=%d stop_armed=%d stop_spent=%d destroy_armed=%d destroy_spent=%d stop_tagged=%d destroy_reached=%d late=%d verr=%d ferr=%d',
            _c.started, _c.stopped, _c.paused, _c.completed, _c.destroyed,
            _c.other_states, _c.t_created, _c.t_fired, _c.t_interval_fires,
            _c.t_predestroyed, _c.t_one_err, _c.t_int_err, _c.t_pre_fired,
            leftover,
            v172.v172_armed, v172.v172_fired, v172.v172_gen_skips,
            v172.v172_stop_armed_cancels, v172.v172_stop_spent_seen,
            v172.v172_destroy_armed_cancels, v172.v172_destroy_spent_seen,
            v172.v172_stop_tagged, v172.v172_destroy_reached_tagged,
            v172.v172_late_on_destroyed, v172.v172_err, _c.ferr)
         log:always('V049CELL LEGS stop=%d destroy=%d double=%d postflush_zero=%d postflush_bad=%d gen_skips=%d net_ok=%d cb_stop=%d cb_destroy=%d cb_double=%d cb_postflush=%d cb_fault=%d fault_ok=%d distinct=%d armed=%d fired=%d restart=%d stop_c=%d destroy_c=%d pending=%d',
            v172.v172_leg_stop, v172.v172_leg_destroy, v172.v172_leg_double,
            v172.v172_leg_postflush_zero, v172.v172_leg_postflush_bad,
            v172.v172_gen_skips, v172.v172_leg_net_ok,
            v172.v172_cb_stop, v172.v172_cb_destroy, v172.v172_cb_double,
            v172.v172_cb_postflush, v172.v172_cb_fault, v172.v172_leg_fault_ok,
            v172.v172_legs_distinct,
            v172.v172_armed, v172.v172_fired, v172.v172_restart_cancels,
            v172.v172_stop_armed_cancels, v172.v172_destroy_armed_cancels,
            v172.v172_active_pending)
      end)
      if not ok then
         log:always('V049CELL RESULT INCOMPLETE ferr=%d', _c.ferr + 1)
      end
   end)
end

function V049Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local enabled = radiant.util.get_config('v049_fixture', false)
   if enabled ~= true then
      log:always('PATCH v049_cell SKIPPED (gate off)')
      return
   end

   local ok, err = pcall(_census)
   log:always('PATCH v049_state_census %s%s', ok and 'INSTALLED' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))

   radiant.set_realtime_timer('v049 arm', 60000, function()
      local ok_m, err_m = pcall(_timer_matrix)
      log:always('PATCH v049_timer_matrix %s%s', ok_m and 'ARMED' or 'FAILED',
         ok_m and '' or (' err=' .. tostring(err_m)))
   end)

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v049', _c)
   end)
end

return V049Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 248a5a2e
