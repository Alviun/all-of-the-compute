--[[
   V-1557 A task's wait callback no longer reads a dead thread's stack (gate v1557_fix, default on; kill switch
   mods.aoc.v1557_fix=false; server, MPGate first).

   Stock Task:wait (services/server/tasks/task.lua:153-187) builds its completion callback as a closure over the locals
   `self` and `thread` of the waiting coroutine. While the coroutine is suspended those are open upvalues that point
   into its stack. A crafting or periodic-interaction orchestrator thread is terminated while it waits (town.lua
   create_orchestrator destroy); its task is destroyed afterwards and the callback is delivered asynchronously, when the
   stack slots can hold something else. Players' reports: "task.lua:175: attempt to index upvalue 'thread' (a function
   value)" from radiant/modules/events.lua:59 (error group 6b564f2e).

   Fix: the same body, but the callback comes from a factory that takes the task and the thread as arguments, so its
   upvalues are closed when the factory returns and keep the real task and thread. Everything else is stock: the
   listeners, the order, is_finished before resume, the suspend and the return value. MP runs the game's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1557'))
local _installed = false
local _c = { waits = 0, callbacks = 0, resumed = 0, finished = 0, delegated_mp = 0 }
V.counters = _c

local SRC = 'stonehearth/services/server/tasks/task.lua'
local FROM, TO = 153, 187

-- task.lua's own state literals (:1-4); the game VM has no debug.getupvalue, so the pin is the body's place
local STARTED, COMPLETED, DESTROYED = 'started', 'completed', 'destroyed'

-- The callback of stock Task:wait (:160-178), its upvalues closed at creation.
local function make_callback(task, thread)
   return function()
      _c.callbacks = _c.callbacks + 1
      if task._completed_listener then
         task._completed_listener:destroy()
         task._completed_listener = nil
      end
      if task._destroyed_listener then
         task._destroyed_listener:destroy()
         task._destroyed_listener = nil
      end
      if not thread:is_finished() then
         _c.resumed = _c.resumed + 1
         thread:resume()
      else
         _c.finished = _c.finished + 1
      end
   end
end
V._make_callback = make_callback

function V._wrap(Task)
   if type(Task) ~= 'table' then error('Task missing', 0) end
   if rawget(Task, '_aoc_v1557') ~= nil then error('already patched', 0) end
   local old = rawget(Task, 'wait')
   if type(old) ~= 'function' then error('Task.wait missing', 0) end
   local d = debug.getinfo(old, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if not src:find(SRC, 1, true) or src:find('stonehearth_ace/', 1, true) or d.linedefined ~= FROM or d.lastlinedefined ~= TO then
      error('Task.wait is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   Task._aoc_v1557 = true
   V._old = old
   Task.wait = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ...)
      end
      assert(self._state == STARTED or self._state == COMPLETED)
      self._log:detail('user initiated wait.')
      local thread = stonehearth.threads:get_current_thread()
      assert(thread, 'no thread running in Task:wait()')

      if self:is_active() then
         _c.waits = _c.waits + 1
         local cb = make_callback(self, thread)
         self._completed_listener = radiant.events.listen_once(self, COMPLETED, cb)
         self._destroyed_listener = radiant.events.listen_once(self, DESTROYED, cb)

         thread:suspend()
         assert(not self:is_active())
      end

      return self._complete_count == self._times
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1557_fix', true) == false then
      log:always('PATCH v1557_fix SKIPPED (kill switch mods.aoc.v1557_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._wrap(radiant.mods.require('stonehearth.services.server.tasks.task'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1557', _c) end) end
   log:always('PATCH v1557_fix %s', ok and 'INSTALLED (a task\'s wait callback keeps its own task and thread; MP runs the game\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 80945c41
