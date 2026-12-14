
local quiet_log = require('lib.quiet_log')   -- V-1391: one lookup, used per task and group below
local log = quiet_log.wrap(radiant.log.create_logger('v160lazy'))

local V160Lazy = {}

local _installed = false
local _c = { task_hydrated = 0, group_hydrated = 0, task_skipped = 0, group_skipped = 0, err = 0 }
V160Lazy.counters = _c

local function _guard(cls, name, file, line)
   local fn = cls[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true) and d.linedefined == line,
      name .. ' moved/wrapped: ' .. tostring(d.short_src) .. '@' .. tostring(d.linedefined))
end

local function _install()
   local Task = radiant.mods.require('stonehearth.services.server.tasks.task')
   local TaskGroup = radiant.mods.require('stonehearth.services.server.tasks.task_group')
   local TaskFeeder = radiant.mods.require('stonehearth.services.server.tasks.task_feeder')
   assert(type(Task) == 'table' and type(TaskGroup) == 'table', 'klasser saknas')
   assert(rawget(Task, '_sperf_v160') == nil, 'already patched')

   _guard(Task, '__init', 'tasks/task.lua', 8)
   _guard(Task, 'get_model', 'tasks/task.lua', 103)
   _guard(Task, 'set_source', 'tasks/task.lua', 125)
   _guard(TaskGroup, '__init', 'tasks/task_group.lua', 11)
   _guard(TaskGroup, 'get_model', 'tasks/task_group.lua', 86)
   _guard(TaskGroup, '_create_task', 'tasks/task_group.lua', 178)
   _guard(TaskGroup, '_on_task_destroyed', 'tasks/task_group.lua', 223)
   _guard(TaskGroup, 'clear_tasks', 'tasks/task_group.lua', 160)
   _guard(TaskGroup, 'destroy', 'tasks/task_group.lua', 63)
   Task._sperf_v160 = true
   TaskGroup._sperf_v160 = true

   -- ==== Task ==============================================================
   Task.__init = function(self, task_group, activity, args, utility)
      self._task_group = task_group
      self._activity = activity
      self._args = args
      self._utility = utility
      self._id = stonehearth.tasks:get_next_task_id()
      self._name = 'TASK<' .. activity .. '>'

      self._annotation = nil
      self._times = nil
      self._notify_completed_cbs = {}
      self._notify_interrupted_cbs = {}
      self._notify_destroyed_cbs = {}

      self._complete_count = 0
      self._running_actions = {}
      self._state = 'paused'

      self._model = nil
      self._sperf_source = nil
      self._sperf_source_set = false
      self._log = quiet_log.wrap(radiant.log.create_logger('tasks.task')):set_prefix(activity .. ':' .. tostring(self._id))
      self._log:debug('creating new task for %s', task_group:get_name())
      _c.task_skipped = _c.task_skipped + 1
   end

   Task.set_source = function(self, source)
      assert(self._state == 'paused')
      self._sperf_source = source
      self._sperf_source_set = true
      if self._model then
         self._model:modify(function(o)
               o.source = source
            end)
      end
      return self
   end

   Task.get_model = function(self)
      if not self._model then
         _c.task_hydrated = _c.task_hydrated + 1
         _c.task_skipped = _c.task_skipped - 1
         self._model = radiant.create_datastore()
         self._model:modify(function(o)
               o.name = self._name
            end)
         if self._sperf_source_set then
            local source = self._sperf_source
            self._model:modify(function(o)
                  o.source = source
               end)
         end
      end
      return self._model
   end

   -- ==== TaskGroup =========================================================
   -- Preserve all remaining stock semantics.
   TaskGroup.__init = function(self, task_group_class, work_order_tag, task_specs)
      assert(task_group_class)

      self._task_group_class = task_group_class
      self._work_order_tag = work_order_tag
      self._task_specs = task_specs
      self._id = 'task_group:' .. stonehearth.tasks:get_next_task_id()
      self._task_group_action = {}
      self._task_group_action.name = self:get_name()
      self._task_group_action.does = self._task_group_class.does
      self._task_group_action.args = {}
      self._task_group_action.priority = self._task_group_class.priority
      self._task_group_action.sunk_cost_boost = self._task_group_class.sunk_cost_boost
      local TaskGroupAction = radiant.mods.require('stonehearth.services.server.tasks.task_group_action')
      self._task_group_action.instantiate_action = function(_, entity, debug_route, parent_node)
            local result = TaskGroupAction(self, entity, debug_route, parent_node)
            for k, v in pairs(self._task_group_action) do
               result[k] = v
            end
            return result
         end

      self._tasks = {}
      self._workers = {}
      self._work_order_listeners = {}
      self._disabled_workers = {}

      self._model = nil
      self._log = quiet_log.wrap(radiant.log.create_logger('tasks.group'))
                                 :set_prefix(self:get_name())
      _c.group_skipped = _c.group_skipped + 1

      for _, spec in ipairs(self._task_specs) do
         if spec.is_permanent then
            self:_create_task(spec.activity, spec.args, spec.utility)
                  :start()
         end
      end
   end

   TaskGroup.get_model = function(self)
      if not self._model then
         _c.group_hydrated = _c.group_hydrated + 1
         _c.group_skipped = _c.group_skipped - 1
         local materialized = {}
         for task, _ in pairs(self._tasks) do
            materialized[task:get_id()] = task:get_model()
         end
         self._model = radiant.create_datastore()
         self._model:modify(function(o)
               o.tasks = {}
               for id, model in pairs(materialized) do
                  o.tasks[id] = model
               end
            end)
      end
      return self._model
   end

   TaskGroup._create_task = function(self, activity, args, utility)
      assert(type(activity) == 'string')
      -- V-1438: the message only when the check fails (assert builds it, and calls get_name, for every task)
      if type(args) ~= 'table' then
         error('missing args for task ' .. activity .. ' in group ' .. self:get_name(), 0)   -- as assert raises it
      end

      local task = Task(self, activity, args, utility)
      self._tasks[task] = TaskFeeder(self, task)
      task:notify_destroyed(function()
            self:_on_task_destroyed(task)
         end)

      if self._model then
         self._model:modify(function(o)
               o.tasks[task:get_id()] = task:get_model()
            end)
      end
      self._log:debug('created task %s', task:get_name())

      return task
   end

   TaskGroup._on_task_destroyed = function(self, task)
      self._log:debug('on destroy of task %s', task:get_name())
      assert(self._tasks[task])
      self._tasks[task]:stop_feeding_and_self_destruct()
      self._tasks[task] = nil
      if self._model then
         self._model:modify(function(o)
               o.tasks[task:get_id()] = nil
            end)
      end
   end

   TaskGroup.clear_tasks = function(self)
      for task, _ in pairs(self._tasks) do
         self._log:debug('clearing task %s', task:get_name())
         task:destroy()
      end
      assert(not next(self._tasks))
      if self._model then
         self._model:modify(function(o)
               o.tasks = {}
            end)
      end
   end

   TaskGroup.destroy = function(self)
      self:clear_tasks()
      self:clear_workers()
      if self._model then
         self._model:destroy()
      end
      self._model = nil
   end
end

function V160Lazy.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v160_lazy', true) ~= true then
      log:always('PATCH v160_lazy SKIPPED (kill switch mods.aoc.v160_lazy=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v160_lazy %s%s',
      ok and 'INSTALLED (lazy task/taskgroup debug models)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v160lazy summary', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V160LAZY %s t_skip=%d t_hyd=%d g_skip=%d g_hyd=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.task_skipped, _c.task_hydrated, _c.group_skipped, _c.group_hydrated, _c.err)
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

return V160Lazy
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9879be82
