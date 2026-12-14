--[[
   V-1110 A task action that stops thinking because its finite task is full withdraws the ready offer it had published
   (kill switch v1110_fix=false; server, MPGate first). Census v1110_census (default off) counts the same events and
   the starts the task refused, with or without the fix.

   TaskAction:_start_stop_thinking (task_action.lua:54-122; live as AOC's composed chain V-160 -> V-172 -> V-533) stops
   thinking when the task no longer lets this action start, typically because another worker took the task's last
   slot (task.lua:322-324 fires work_availability_changed). The stop branch (:103-121) sets _thinking=false and stops
   the child frame; the child's unready then reaches the progress callback, which ignores it because _thinking is
   already false (:58-59). The TaskAction's own ready output, set with ai:set_think_output (:65), is never cleared and
   _ready stays true. The worker's AI may then pick this stale offer; TaskAction:start asks the task, which refuses
   (task.lua:290-311), and the action aborts ('task would not allow us to start'), which makes the worker's whole
   frame think again.

   Fix: after the composed _start_stop_thinking returns, an action that was thinking and ready, is no longer thinking
   and is still wanted by its parent (_should_think: the stop came from the task, not from the parent) sets _ready=false
   and clears its think output, the same two steps the unready branch (:70-73) takes. Nothing else is written after the
   clear. A stop asked by the parent, an action that was not ready, MP and a failing clear keep the stock behaviour.
   R-533's slot waiter (v533_finitewake.lua) and V-698's empty-table rest are untouched.
]]

local MPGate = require 'lib.mp_gate'

local V1110 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1110'))
local _installed = false
local _c = { stale = 0, withdrawn = 0, refused = 0, refused_starts = 0, mp = 0, faults = 0, delivered = 0 }
V1110.counters = _c
V1110._cell_active = false
local _fix = false

local TA_PATH = 'stonehearth.services.server.tasks.task_action'
local TASK_PATH = 'stonehearth.services.server.tasks.task'
-- the composed _start_stop_thinking owners this wrapper may sit on (as v698_typerest.lua SST_OWNERS), by file and span
local SST_OWNERS = {
   { 'task_action.lua', 54, 122 }, { 'v160_wins.lua', 101, 143 }, { 'v172_fix.lua', 296, 314 }, { 'v533_finitewake.lua', 198, 207 },
}
-- other AOC pass-throughs that may already sit on top (read-only censuses and V-698's rest), by file
local SST_PASS = { 'v698_typerest.lua', 'v698_census.lua', 'v854_census.lua' }

local function _known(fn)
   if type(fn) ~= 'function' then return nil end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('\\', '/')
   for _, o in ipairs(SST_OWNERS) do
      if src:sub(-#o[1]) == o[1] and d.linedefined == o[2] and d.lastlinedefined == o[3] then return o[1] end
   end
   for _, f in ipairs(SST_PASS) do
      if src:sub(-#f) == f then return f end
   end
   return nil
end
V1110._known = _known

local function _receipt()
   if V1110._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1110 DELIVERED #1 a task action stopped by its full task withdrew its ready offer') end)
end

function V1110._wrap_sst(orig)
   return function(self, ...)
      local was = rawget(self, '_thinking') == true and rawget(self, '_ready') == true
      local a, b = orig(self, ...)
      if was and not rawget(self, '_thinking') and rawget(self, '_should_think') == true and rawget(self, '_ready') == true then
         _c.stale = _c.stale + 1
         if _fix and not MPGate.latched() then
            local ai = rawget(self, '_ai')
            self._ready = false
            local ok = pcall(function() ai:clear_think_output() end)
            if ok then
               _c.withdrawn = _c.withdrawn + 1
               _receipt()
            else
               _c.faults = _c.faults + 1
            end
         elseif _fix then
            _c.mp = _c.mp + 1
         end
      end
      return a, b
   end
end

-- census: a start the task refused (TaskAction:start aborts after it)
function V1110._wrap_try(orig)
   return function(self, action, worker, ...)
      local ok = orig(self, action, worker, ...)
      if not ok then _c.refused_starts = _c.refused_starts + 1 end
      return ok
   end
end

local function _report()
   log:always('V1110ROW stale_offers=%d withdrawn=%d refused_starts=%d mp=%d faults=%d', _c.stale, _c.withdrawn, _c.refused_starts, _c.mp, _c.faults)
end
V1110._report = _report

function V1110._install(TA, Task, fix, census)
   assert(type(TA) == 'table' and type(TA._start_stop_thinking) == 'function', 'TaskAction missing')
   assert(rawget(TA, '_aoc_v1110') == nil, 'already patched')
   local owner = _known(TA._start_stop_thinking)
   assert(owner, '_start_stop_thinking has an unknown owner')
   if census then
      assert(type(Task) == 'table' and type(Task.__action_try_start) == 'function', 'Task.__action_try_start missing')
   end
   TA._aoc_v1110 = true
   _fix = fix
   TA._start_stop_thinking = V1110._wrap_sst(TA._start_stop_thinking)
   if census then
      Task._aoc_v1110 = true
      Task.__action_try_start = V1110._wrap_try(Task.__action_try_start)
   end
   return owner
end

function V1110.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local fix = radiant.util.get_config('v1110_fix', true) ~= false
   local census = radiant.util.get_config('v1110_census', false) == true
   if not fix then
      log:always('PATCH v1110_fix SKIPPED (kill switch mods.aoc.v1110_fix=false)')
      if not census then return end
   end
   local ok, r = pcall(function()
      return V1110._install(radiant.mods.require(TA_PATH), census and radiant.mods.require(TASK_PATH) or nil, fix, census)
   end)
   if fix then
      log:always('PATCH v1110_fix %s', ok and ('INSTALLED (a task action stopped by its full task withdraws its ready offer; over ' .. tostring(r) .. '; MP keeps stock)')
         or ('SKIPPED err=' .. tostring(r)))
   end
   if census then
      log:always('PATCH v1110_census %s', ok and 'INSTALLED (read-only counts of stale task offers and refused starts)' or ('SKIPPED err=' .. tostring(r)))
      if ok then radiant.set_realtime_interval('aoc v1110 census', 60000, function() pcall(_report) end) end
   end
   if ok then pcall(function() require('lib.perf_counters').register('v1110', _c) end) end
end

return V1110
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ed8a7aee
