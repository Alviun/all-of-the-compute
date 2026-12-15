--[[
   V-486 diagnostics (gate mods.aoc.minethrash_diag, default OFF; G-744 booked
   V-486 yellow B and STOPPED the first form as a causal oracle: it inferred
   preemption from priorities, but HumanSimpleLaborDispatcher.disable_preemption
   = true, and it never saw the dig run's start/exit or the real fabrication).

   Player finding 2026-09-03 19:58: a worker short of stone for a build mines
   ONE block, stops, hauls that stone into the build and returns for the next
   block until the building is done.

   This form observes the exact same-worker action lifecycle and changes
   nothing:
     DigAdjacent.run          run entered / run returned (natural end)
     DigAdjacent.stop         run exit; exit without a preceding return = the
                              action was stopped from outside (preempted/aborted)
     DigAdjacent._mine_block  blocks mined inside the run
     DigAdjacent._move_to_next_available_block
                              next-block search outcome (block found / nil) and,
                              at a nil, whether the zone still had work
                              (mining_zone_component:is_work_available) and
                              whether blocks were still reserved
     FabricateChunkAdjacent.run  fabrication entered / returned (actual output)
   Per worker it logs `MINETHRASH run …` at every dig exit (blocks, exit
   reason, next-block verdict, zone work left) and `MINETHRASH cycle …` when a
   dig exit is followed by a completed fabrication and a new dig within the
   window. Fail-closed on foreign bodies (stock or ACE dig spans accepted).
]]

local M = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('minethrash'))
local probe = require 'patches.ai_status_probe'
M.PROBE_MS = 500
local _c = { runs = 0, run_returned = 0, run_stopped_early = 0, blocks = 0, one_block_runs = 0,
             next_nil = 0, next_nil_work_left = 0, next_nil_reserved = 0, fab_entered = 0, fab_returned = 0,
             mine_to_build = 0, thrash_cycles = 0, stopped_in_mine = 0, stopped_in_next = 0, stopped_zone_gone = 0, err = 0,
             next_task_bound = 0, next_task_fab = 0, next_task_mine = 0, next_task_other = 0, fab_before_task = 0 }
M.counters = _c
M.worker_runs = {}   -- worker entity id -> dig runs exited (lets a fixture bind its arm to one worker)
M.SWITCH_S = 20
M.LOG_CAP = 120   -- R325a hit the 40-row cap after 33 run rows; counters stay exact beyond the cap
M.STOCK_DIG = { file = 'ai/actions/mining/dig_adjacent_action.lua', run = { 51, 63 }, stop = { 166, 175 }, mine = { 65, 104 }, next = { 106, 151 } }
M.ACE_DIG = { file = 'monkey_patches/ace_dig_adjacent_action.lua', mine = { 31, 83 }, next = { 93, 150 } }
M.FAB_RUN = { file = 'ai/actions/fabrication/fabricate_chunk_adjacent_action.lua', from = 34, to = 38 }
-- G-928/G-936: the first successful Task start of the same worker after an external dig stop, through the same
-- Task.__action_try_start seam craftgap_diag uses (stock task.lua span, AOC v160/v300 wins or craftgap's wrapper)
M.TASK_START = { file = 'services/server/tasks/task.lua', from = 290, to = 328 }

local _installed = false
local _rows = 0
local _w = {}   -- worker id -> { run_blocks, in_run, last_dig_exit, last_fab_done, last_next }
local _pending = {}   -- worker id -> { t, why, blocks } after an external dig stop, until its next successful task start
M._task_bind = false

local function _now() local ok, t = pcall(function() return radiant.get_realtime() end); return ok and t or 0 end
local function _wid(e) local ok, id = pcall(function() return e:get_id() end); return ok and id or nil end
local function _state(id) local s = _w[id]; if not s then s = { run_blocks = 0, in_run = false }; _w[id] = s end; return s end
local function _row(fmt, ...) if _rows < M.LOG_CAP then _rows = _rows + 1; log:always(fmt, ...) end end

local function _dig_exit(entity, s, why)
   _c.runs = _c.runs + 1
   local wid = _wid(entity)
   if wid then M.worker_runs[wid] = (M.worker_runs[wid] or 0) + 1 end
   if why == 'returned' then _c.run_returned = _c.run_returned + 1 else _c.run_stopped_early = _c.run_stopped_early + 1 end
   if s.run_blocks == 1 then _c.one_block_runs = _c.one_block_runs + 1 end
   _row('MINETHRASH run worker=%s blocks=%d exit=%s last_next=%s', tostring(entity), s.run_blocks, why, tostring(s.last_next or '-'))
   s.in_run = false
   s.last_dig_exit = _now()
   s.dig_exit_blocks = s.run_blocks
   s.run_blocks = 0
   s.last_next = nil
end

function M.on_run_enter(entity)
   local id = _wid(entity); if not id then return end
   local s = _state(id)
   -- a run that never exited (killed coroutine) closes here as stopped_early
   if s.in_run then _dig_exit(entity, s, 'stopped_early(no stop)') end
   s.in_run = true
   s.run_blocks = 0
   -- fabrication in between and now mining again = one full cycle
   if s.last_fab_done and s.last_dig_exit and (s.last_fab_done - s.last_dig_exit) <= M.SWITCH_S and (_now() - s.last_fab_done) <= M.SWITCH_S then
      _c.thrash_cycles = _c.thrash_cycles + 1
      _row('MINETHRASH cycle #%d worker=%s dig(blocks=%d)->build %.1fs->dig %.1fs', _c.thrash_cycles, tostring(entity),
         s.dig_exit_blocks or -1, s.last_fab_done - s.last_dig_exit, _now() - s.last_fab_done)
      s.last_fab_done = nil
   end
end

function M.on_run_return(entity)
   local id = _wid(entity); if not id then return end
   local s = _state(id)
   if s.in_run then _dig_exit(entity, s, 'returned') end
end

-- A stop while the run never returned = the AI unwound the action from
-- outside the loop. `phase` names the wrapped step that was executing (mine =
-- inside _mine_block's mine effect, next = inside the next-block search /
-- follow_path) and `zone` whether the mining zone entity still existed.
function M.on_stop(entity, reserved, zone_valid)
   local id = _wid(entity); if not id then return end
   local s = _state(id)
   if s.in_run then
      if reserved then _c.next_nil_reserved = _c.next_nil_reserved + 1 end
      if s.phase == 'mine' then _c.stopped_in_mine = _c.stopped_in_mine + 1
      elseif s.phase == 'next' then _c.stopped_in_next = _c.stopped_in_next + 1 end
      if zone_valid == false then _c.stopped_zone_gone = _c.stopped_zone_gone + 1 end
      local why = string.format('stopped_early(%s;phase=%s;zone=%s)', reserved and 'reserved' or 'free',
         tostring(s.phase or '-'), zone_valid == false and 'gone' or 'ok')
      _dig_exit(entity, s, why)
      -- Name what the stopped worker does PROBE_MS later (the preemptor).
      local blocks = s.dig_exit_blocks or 0
      _pending[id] = { t = _now(), why = why, blocks = blocks }
      probe.probe(entity, M.PROBE_MS, function(key, acts)
         _c.after_rows = (_c.after_rows or 0) + 1
         _row('MINETHRASH after worker=%s exit=%s blocks=%d key=%s acts=%s', tostring(entity), why, blocks, tostring(key), tostring(acts))
      end)
   end
   s.phase = nil
end

function M.on_mine_enter(entity)
   local id = _wid(entity); if not id then return end
   _state(id).phase = 'mine'
end

function M.on_next_enter(entity)
   local id = _wid(entity); if not id then return end
   _state(id).phase = 'next'
end

function M.on_mine(entity)
   local id = _wid(entity); if not id then return end
   local s = _state(id)
   _c.blocks = _c.blocks + 1
   s.run_blocks = s.run_blocks + 1
end

function M.on_next(entity, block, work_left)
   local id = _wid(entity); if not id then return end
   local s = _state(id)
   s.phase = nil
   if block ~= nil then s.last_next = 'block'; return end
   _c.next_nil = _c.next_nil + 1
   if work_left == true then _c.next_nil_work_left = _c.next_nil_work_left + 1 end
   s.last_next = 'nil(work_left=' .. tostring(work_left) .. ')'
end

function M.on_fab_enter(entity)
   _c.fab_entered = _c.fab_entered + 1
   local id = _wid(entity); if not id then return end
   if M._task_bind and _pending[id] then _c.fab_before_task = _c.fab_before_task + 1 end
   local s = _state(id)
   if s.last_dig_exit and (_now() - s.last_dig_exit) <= M.SWITCH_S then _c.mine_to_build = _c.mine_to_build + 1 end
end

function M.on_fab_return(entity)
   _c.fab_returned = _c.fab_returned + 1
   local id = _wid(entity); if not id then return end
   _state(id).last_fab_done = _now()
end

-- The first successful task start of a worker whose dig was stopped from outside: which activity the worker went to,
-- and how long after the stop. A ladder built inside the ACE next-block search is MINING continuation (G-936), so only
-- a real task start after the stop is bound here.
function M.on_task_start(task, entity)
   local id = _wid(entity); if not id then return end
   local p = _pending[id]; if not p then return end
   _pending[id] = nil
   local activity = tostring(rawget(task, '_activity') or '?')
   _c.next_task_bound = _c.next_task_bound + 1
   local a = activity:lower()
   if a:find('fabricat', 1, true) or a:find('build', 1, true) then _c.next_task_fab = _c.next_task_fab + 1
   elseif a:find('mine', 1, true) or a:find('mining', 1, true) then _c.next_task_mine = _c.next_task_mine + 1
   else _c.next_task_other = _c.next_task_other + 1 end
   _row('MINETHRASH next_task worker=%s exit=%s blocks=%d gap=%.2fs activity=%s task=%s', tostring(entity), p.why, p.blocks, _now() - p.t, activity, tostring(rawget(task, '_id') or '?'))
end

-- Exposed for the offline cell: the Task seam alone.
function M.wrap_task(Task)
   local old_start = Task.__action_try_start
   Task.__action_try_start = function(self, action, worker, ...)
      local r = { old_start(self, action, worker, ...) }
      if r[1] == true then
         pcall(function() M.on_task_start(self, action:get_entity()) end)
      end
      return unpack(r)
   end
   M._task_bind = true
end

-- Exposed for the offline cell.
function M.wrap(Dig, Fab)
   local old_run, old_stop, old_mine, old_next, old_fab = Dig.run, Dig.stop, Dig._mine_block, Dig._move_to_next_available_block, Fab.run
   Dig.run = function(self, ai, entity, args, ...)
      pcall(M.on_run_enter, entity)
      local r = { old_run(self, ai, entity, args, ...) }
      pcall(M.on_run_return, entity)
      return unpack(r)
   end
   Dig.stop = function(self, ai, entity, args, ...)
      local reserved = rawget(self, '_reserved_blocks') ~= nil
      local zone_valid = nil
      pcall(function()
         local z = type(args) == 'table' and args.mining_zone or nil
         if z ~= nil then zone_valid = z:is_valid() and true or false end
      end)
      pcall(M.on_stop, entity, reserved, zone_valid)
      return old_stop(self, ai, entity, args, ...)
   end
   Dig._mine_block = function(self, ai, entity, mining_zone, block, ...)
      pcall(M.on_mine_enter, entity)
      local r = { old_mine(self, ai, entity, mining_zone, block, ...) }
      if r[1] == true then pcall(M.on_mine, entity) end
      return unpack(r)
   end
   Dig._move_to_next_available_block = function(self, ai, entity, mining_zone, current_adjacent_location, harvest_range, ...)
      pcall(M.on_next_enter, entity)
      local r = { old_next(self, ai, entity, mining_zone, current_adjacent_location, harvest_range, ...) }
      pcall(function()
         local work_left = nil
         if r[1] == nil then
            local okw, w = pcall(function() return mining_zone:get_component('stonehearth:mining_zone'):is_work_available(entity) end)
            if okw then work_left = w and true or false end
         end
         M.on_next(entity, r[1], work_left)
      end)
      return unpack(r)
   end
   Fab.run = function(self, ai, entity, args, ...)
      pcall(M.on_fab_enter, entity)
      local r = { old_fab(self, ai, entity, args, ...) }
      pcall(M.on_fab_return, entity)
      return unpack(r)
   end
end

local function _span(fn, file, span)
   local d = debug.getinfo(fn, 'S')
   if type(d) ~= 'table' then return false end
   local src = tostring(d.source or ''):gsub('\\', '/')
   return src:find(file, 1, true) ~= nil and d.linedefined == span[1] and d.lastlinedefined == span[2]
end

function M.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('minethrash_diag', false) ~= true then
      return   -- default off: telemetry-quiet, no row
   end
   local ok, err = pcall(function()
      local Dig = radiant.mods.require('stonehearth.ai.actions.mining.dig_adjacent_action')
      local Fab = radiant.mods.require('stonehearth.ai.actions.fabrication.fabricate_chunk_adjacent_action')
      assert(type(Dig) == 'table' and type(Fab) == 'table', 'action classes missing')
      assert(rawget(Dig, '_sperf_minethrash') == nil, 'already installed')
      assert(_span(Dig.run, M.STOCK_DIG.file, M.STOCK_DIG.run), 'run body foreign/moved')
      assert(_span(Dig.stop, M.STOCK_DIG.file, M.STOCK_DIG.stop), 'stop body foreign/moved')
      local mine_ok = _span(Dig._mine_block, M.STOCK_DIG.file, M.STOCK_DIG.mine) or _span(Dig._mine_block, M.ACE_DIG.file, M.ACE_DIG.mine)
      -- V-979's wrapper (its marker on the class) is a known owner too: it runs ACE's pinned body's replica
      local next_ok = _span(Dig._move_to_next_available_block, M.STOCK_DIG.file, M.STOCK_DIG.next) or _span(Dig._move_to_next_available_block, M.ACE_DIG.file, M.ACE_DIG.next)
         or (rawget(Dig, '_aoc_v979') == true and _span(Dig._move_to_next_available_block, 'aoc/patches/v979_ladderadjacent.lua', { 119, 126 }))
      assert(mine_ok and next_ok, '_mine_block/_move_to_next_available_block foreign/moved')
      local d = debug.getinfo(Fab.run, 'S'); local fsrc = tostring(d and d.source or ''):gsub('\\', '/')
      assert(fsrc:find(M.FAB_RUN.file, 1, true) and d.linedefined == M.FAB_RUN.from and d.lastlinedefined == M.FAB_RUN.to, 'fabricate run foreign/moved')
      Dig._sperf_minethrash = true
      M.wrap(Dig, Fab)
   end)
   local task_state = 'off'
   if ok then
      local okT, errT = pcall(function()
         local Task = radiant.mods.require('stonehearth.services.server.tasks.task')
         assert(type(Task) == 'table' and type(Task.__action_try_start) == 'function', '__action_try_start missing')
         assert(rawget(Task, '_sperf_minethrash_task') == nil, 'task seam already wrapped')
         local d = debug.getinfo(Task.__action_try_start, 'S')
         local src = tostring(d and d.source or ''):gsub('\\', '/')
         local own_aoc = (src:find('aoc/patches/v300_wins.lua', 1, true) or src:find('aoc/patches/v160_wins.lua', 1, true)) and rawget(Task, '_sperf_old___action_try_start') ~= nil
         local own_craftgap = src:find('aoc/patches/craftgap_diag.lua', 1, true) ~= nil and rawget(Task, '_sperf_craftgap') ~= nil
         local own_stock = src:find(M.TASK_START.file, 1, true) ~= nil and not src:find('stonehearth_ace/', 1, true) and d.linedefined == M.TASK_START.from and d.lastlinedefined == M.TASK_START.to
         assert(own_aoc or own_craftgap or own_stock, 'task seam foreign/moved: ' .. src .. '@' .. tostring(d and d.linedefined))
         Task._sperf_minethrash_task = true
         M.wrap_task(Task)
      end)
      task_state = okT and 'on' or ('off err=' .. tostring(errT))
   end
   if ok then
      log:always('PATCH minethrash_diag INSTALLED (V-486: same-worker dig run enter/return/stop, blocks, next-block verdict + zone work left, fabrication enter/return, next task start after an external stop task_bind=%s; diagnostics only)', task_state)
   else
      _c.err = _c.err + 1
      log:always('PATCH minethrash_diag SKIPPED err=%s', tostring(err))
   end
end

function M.report()
   log:always('MINETHRASH counters runs=%d run_returned=%d run_stopped_early=%d blocks=%d one_block_runs=%d next_nil=%d next_nil_work_left=%d next_nil_reserved=%d fab_entered=%d fab_returned=%d mine_to_build=%d thrash_cycles=%d stopped_in_mine=%d stopped_in_next=%d stopped_zone_gone=%d err=%d next_task_bound=%d next_task_fab=%d next_task_mine=%d next_task_other=%d fab_before_task=%d',
      _c.runs, _c.run_returned, _c.run_stopped_early, _c.blocks, _c.one_block_runs, _c.next_nil, _c.next_nil_work_left, _c.next_nil_reserved,
      _c.fab_entered, _c.fab_returned, _c.mine_to_build, _c.thrash_cycles, _c.stopped_in_mine, _c.stopped_in_next, _c.stopped_zone_gone, _c.err,
      _c.next_task_bound, _c.next_task_fab, _c.next_task_mine, _c.next_task_other, _c.fab_before_task)
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 045f0f1f
