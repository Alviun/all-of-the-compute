--[[
   Task outcome census (harness gate mods.aoc.task_census, default off; server; observation only). Investigation
   instrument for V-420 (simple-labor preemption), V-485 (ingredient collection interrupted) and the other work IDs.

   It wraps the three stock Task slots craftgap_diag uses (task.lua: __action_try_start 290-328, __action_completed
   330-337, __action_stopped 347-371; the same accepted owners, v160_wins/v300_wins replicas included), for every
   activity. Per activity it counts actions that started, completed, and stopped without completing (interrupted),
   and for an interrupted one the distance the worker had moved since its start and the game time it had held the
   task. One `TASKCENSUS SUM` row per 60 s with the top activities by interruptions; every original runs once with
   the same arguments and results. craftgap_diag may sit underneath (it installs earlier and also delegates once).
]]

local TC = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('taskcensus'))
local _installed = false
TC.SPANS = { try_start = { 290, 328 }, completed = { 330, 337 }, stopped = { 347, 371 } }
local _act = {}                                         -- activity -> { s, c, i, moved, held }
local _start = setmetatable({}, { __mode = 'k' })       -- action -> { pos, gt }
local _done = setmetatable({}, { __mode = 'k' })        -- action -> true when completed
local _c = { faults = 0, rows = 0 }
TC.counters = _c
TC.activities = _act

local function _gt()
   local ok, t = pcall(function() return radiant.gamestate.now() end)
   return ok and t or 0
end

local function _pos(action)
   local ok, p = pcall(function() return radiant.entities.get_world_grid_location(action:get_entity()) end)
   return ok and p or nil
end

local function _a(task)
   local k = tostring(rawget(task, '_activity'))
   local e = _act[k]
   if not e then e = { s = 0, c = 0, i = 0, moved = 0, held = 0 }; _act[k] = e end
   return e
end

function TC.wrap(Task)
   local o_start, o_done, o_stop = Task.__action_try_start, Task.__action_completed, Task.__action_stopped
   Task.__action_try_start = function(self, action, worker, ...)
      local r = { o_start(self, action, worker, ...) }
      if r[1] == true then
         if not pcall(function()
            _a(self).s = _a(self).s + 1
            _start[action] = { pos = _pos(action), gt = _gt() }
         end) then _c.faults = _c.faults + 1 end
      end
      return unpack(r)
   end
   Task.__action_completed = function(self, action, ...)
      if not pcall(function() _a(self).c = _a(self).c + 1; _done[action] = true end) then _c.faults = _c.faults + 1 end
      return o_done(self, action, ...)
   end
   Task.__action_stopped = function(self, action, worker, ...)
      if not pcall(function()
         if not _done[action] then
            local e = _a(self)
            e.i = e.i + 1
            local st = _start[action]
            if st then
               local p = _pos(action)
               if p and st.pos then e.moved = e.moved + p:distance_to(st.pos) end
               e.held = e.held + (_gt() - st.gt)
            end
         end
         _done[action] = nil
         _start[action] = nil
      end) then _c.faults = _c.faults + 1 end
      return o_stop(self, action, worker, ...)
   end
end

local function _span_ok(Task, fn, name)
   local spec = TC.SPANS[name]
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('\\', '/')
   if src:find('aoc/patches/craftgap_diag.lua', 1, true) then
      return rawget(Task, '_sperf_craftgap') == true, name .. ' craftgap_diag owner without its marker'
   end
   if src:find('aoc/patches/v300_wins.lua', 1, true) or src:find('aoc/patches/v160_wins.lua', 1, true) then
      return (name == 'try_start' or name == 'stopped') and rawget(Task, '_sperf_old___action_try_start') ~= nil, name .. ' unexpected AOC owner ' .. src
   end
   if not src:find('services/server/tasks/task.lua', 1, true) or src:find('stonehearth_ace/', 1, true) then return false, name .. ' foreign owner ' .. src end
   if d.linedefined ~= spec[1] or d.lastlinedefined ~= spec[2] then return false, string.format('%s moved %s@%d-%d', name, src, d.linedefined, d.lastlinedefined) end
   return true
end
TC._span_ok = _span_ok

function TC.report()
   local list = {}
   for k, e in pairs(_act) do list[#list + 1] = { k = k, e = e } end
   table.sort(list, function(a, b) return a.e.i > b.e.i end)
   local parts = {}
   for n = 1, math.min(12, #list) do
      local e = list[n].e
      parts[#parts + 1] = string.format('%s=%d/%d/%d/mv%.0f/held%.0fs', list[n].k, e.s, e.c, e.i, e.moved, e.held / 1000)
   end
   _c.rows = _c.rows + 1
   log:always('TASKCENSUS SUM n=%d activities=%d faults=%d start/complete/interrupted: %s', _c.rows, #list, _c.faults, table.concat(parts, ' '))
end

function TC.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('task_census', false) ~= true then return end
   local ok, err = pcall(function()
      local Task = radiant.mods.require('stonehearth.services.server.tasks.task')
      assert(type(Task) == 'table', 'Task class missing')
      assert(rawget(Task, '_aoc_task_census') == nil, 'slots already observed')
      for _, name in ipairs({ 'try_start', 'completed', 'stopped' }) do
         local fn = Task['__action_' .. name]
         assert(type(fn) == 'function', name .. ' missing')
         local okS, why = _span_ok(Task, fn, name)
         assert(okS, tostring(why))
      end
      rawset(Task, '_aoc_task_census', true)
      TC.wrap(Task)
      radiant.set_realtime_interval('task census', 60000, function() pcall(TC.report) end)
   end)
   log:always('PATCH task_census %s', ok and 'INSTALLED (observation only: per-activity start/complete/interrupted with displacement)' or ('SKIPPED err=' .. tostring(err)))
end

return TC
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1caf69dd
