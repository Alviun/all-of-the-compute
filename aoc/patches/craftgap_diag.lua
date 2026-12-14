--[[
   V-485 diagnostics (gate mods.aoc.craftgap_diag, default OFF; G-744 booked
   V-485 yellow C and STOPPED the first form as a causal oracle because it read
   next(task_group:get_workers()), an arbitrary group member).

   Player finding 2026-09-03 19:22: a crafter collecting several ingredients
   from ONE container takes item 1, turns around, walks off and comes back
   within a second, once per item. Source chain: the collect-ingredients
   orchestrator creates ONE `once` task per ingredient, waits, destroys it and
   creates the next (collect_ingredients_orchestrator.lua:31-65, ACE
   ace_collect_ingredients_orchestrator.lua:116-168).

   This form binds the exact task instance to the exact executing crafter: it
   wraps Task:__action_try_start(action, worker) (task.lua:290-328), where the
   task learns which entity's action runs it, Task:__action_completed
   (330-337) and Task:__action_stopped (347-371), all for the exact activity
   'stonehearth:collect_ingredient'. Per crafter it remembers the stop time,
   the stop position and whether that action completed; at the same crafter's
   next collect_ingredient start it logs the gap (realtime and game ms) and
   the distance the crafter moved meanwhile. Nothing is mutated; every path
   delegates exactly once; bounded rows; counters in the PLAY REPORT.
]]

local M = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('craftgap'))
local probe = require 'patches.ai_status_probe'
M.PROBE_MS = 500
local _c = { starts = 0, completes = 0, stops = 0, gaps = 0, gaps_after_complete = 0, gaps_over_250ms = 0, moved_over_1 = 0, no_entity = 0, probed = 0, err = 0 }
M.counters = _c
M.ACTIVITY = 'stonehearth:collect_ingredient'
M.SPANS = {
   try_start = { from = 290, to = 328 },
   completed = { from = 330, to = 337 },
   stopped   = { from = 347, to = 371 },
}
M.LOG_CAP = 40

local _installed = false
local _rows = 0
local _last_stop = {}       -- crafter id -> { rt, gt, pos, completed, task_id }
local _completed = setmetatable({}, { __mode = 'k' })   -- action -> true when the task counted it complete

local function _now()
   local rt, gt = 0, 0
   pcall(function() rt = radiant.get_realtime() * 1000 end)
   pcall(function() gt = radiant.gamestate.now() end)
   return rt, gt
end

local function _entity_of(action)
   local ok, e = pcall(function() return action:get_entity() end)
   return ok and e or nil
end

local function _eid(e)
   local ok, id = pcall(function() return e:get_id() end)
   return ok and id or nil
end

local function _pos(e)
   if not e then return nil end
   local ok, p = pcall(function() return radiant.entities.get_world_grid_location(e) end)
   return ok and p or nil
end

local function _is_target(task)
   return rawget(task, '_activity') == M.ACTIVITY
end

-- Exposed for the offline cell: wrap the three Task methods on any class table.
function M.wrap(Task)
   local old_start, old_completed, old_stopped = Task.__action_try_start, Task.__action_completed, Task.__action_stopped
   Task.__action_try_start = function(self, action, worker, ...)
      local r = { old_start(self, action, worker, ...) }
      if r[1] == true and _is_target(self) then
         local ok = pcall(function()
            _c.starts = _c.starts + 1
            local e = _entity_of(action)
            local id = _eid(e)
            if not id then _c.no_entity = _c.no_entity + 1; return end
            local last = _last_stop[id]
            if last then
               _last_stop[id] = nil
               local rt, gt = _now()
               local p = _pos(e)
               local moved = (p and last.pos) and p:distance_to(last.pos) or -1
               local gap_rt = rt - last.rt
               _c.gaps = _c.gaps + 1
               if last.completed then _c.gaps_after_complete = _c.gaps_after_complete + 1 end
               if gap_rt > 250 then _c.gaps_over_250ms = _c.gaps_over_250ms + 1 end
               if moved > 1 then _c.moved_over_1 = _c.moved_over_1 + 1 end
               if _rows < M.LOG_CAP then
                  _rows = _rows + 1
                  log:always('CRAFTGAP #%d crafter=%s prev_task=%s completed=%s gap_rt_ms=%d gap_game_ms=%d moved=%.1f from=%s to=%s next_task=%s after=%s',
                     _c.gaps, tostring(e), tostring(last.task_id), tostring(last.completed), gap_rt, gt - last.gt, moved,
                     tostring(last.pos), tostring(p), tostring(rawget(self, '_id')), tostring(last.after or '-'))
               end
            end
         end)
         if not ok then _c.err = _c.err + 1 end
      end
      return unpack(r)
   end
   Task.__action_completed = function(self, action, ...)
      if _is_target(self) then
         _c.completes = _c.completes + 1
         _completed[action] = true
      end
      return old_completed(self, action, ...)
   end
   Task.__action_stopped = function(self, action, worker, ...)
      if _is_target(self) then
         local ok = pcall(function()
            _c.stops = _c.stops + 1
            local e = _entity_of(action)
            local id = _eid(e)
            if not id then _c.no_entity = _c.no_entity + 1; return end
            local rt, gt = _now()
            local rec = { rt = rt, gt = gt, pos = _pos(e), completed = _completed[action] == true, task_id = rawget(self, '_id') }
            _last_stop[id] = rec
            _completed[action] = nil
            -- Interrupted (not completed) stop: name what the same crafter is
            -- doing PROBE_MS later; the key lands in this record's gap row.
            if not rec.completed then
               probe.probe(e, M.PROBE_MS, function(key, acts)
                  rec.after = key .. '|' .. acts
                  _c.probed = _c.probed + 1
               end)
            end
         end)
         if not ok then _c.err = _c.err + 1 end
      end
      return old_stopped(self, action, worker, ...)
   end
end

-- AOC's own default-on v160_wins/v300_wins replace __action_try_start and
-- __action_stopped with line-reviewed full-body replicas (same arguments,
-- same true/false return, marker `_sperf_old___action_try_start` / `_sperf_z7`),
-- so those two slots are accepted from that owner as well as from stock
-- task.lua. Any other owner or drift fails closed.
local function _span_ok(Task, fn, name)
   local spec = M.SPANS[name]
   local d = debug.getinfo(fn, 'S')
   if type(d) ~= 'table' then return false, 'no debug info' end
   local src = tostring(d.source or ''):gsub('\\', '/')
   if src:find('aoc/patches/v300_wins.lua', 1, true) or src:find('aoc/patches/v160_wins.lua', 1, true) then
      if (name == 'try_start' or name == 'stopped') and rawget(Task, '_sperf_old___action_try_start') ~= nil then
         return true
      end
      return false, name .. ' unexpected AOC owner ' .. src
   end
   if not src:find('services/server/tasks/task.lua', 1, true) or src:find('stonehearth_ace/', 1, true) then return false, name .. ' foreign owner ' .. src end
   if d.linedefined ~= spec.from or d.lastlinedefined ~= spec.to then
      return false, string.format('%s moved %s@%d-%d', name, src, d.linedefined, d.lastlinedefined)
   end
   return true
end

function M.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('craftgap_diag', false) ~= true then
      return   -- default off: telemetry-quiet, no row
   end
   local ok, err = pcall(function()
      local Task = radiant.mods.require('stonehearth.services.server.tasks.task')
      assert(type(Task) == 'table', 'Task class missing')
      assert(rawget(Task, '_sperf_craftgap') == nil, 'already installed')
      for _, name in ipairs({ 'try_start', 'completed', 'stopped' }) do
         local fn = Task['__action_' .. name]
         assert(type(fn) == 'function', name .. ' missing')
         local okS, why = _span_ok(Task, fn, name)
         assert(okS, tostring(why))
      end
      Task._sperf_craftgap = true
      M.wrap(Task)
   end)
   if ok then
      log:always('PATCH craftgap_diag INSTALLED (V-485: exact task->crafter binding via Task.__action_try_start/completed/stopped; gap + displacement per crafter; diagnostics only)')
   else
      _c.err = _c.err + 1
      log:always('PATCH craftgap_diag SKIPPED err=%s', tostring(err))
   end
end

function M.report()
   log:always('CRAFTGAP counters starts=%d completes=%d stops=%d gaps=%d gaps_after_complete=%d gaps_over_250ms=%d moved_over_1=%d no_entity=%d probed=%d err=%d',
      _c.starts, _c.completes, _c.stops, _c.gaps, _c.gaps_after_complete, _c.gaps_over_250ms, _c.moved_over_1, _c.no_entity, _c.probed, _c.err)
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 75fa369e
