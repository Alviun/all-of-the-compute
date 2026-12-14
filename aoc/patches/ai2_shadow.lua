--[[
   AI2 phase 0: shadow instrumentation of the stock task chain (gate
   ai2_shadow, default OFF; server; G-773/G-775/G-776). Observer only: no
   candidate, priority, lease, path or movement decision is touched, nothing
   is saved, the game's objects are never mutated, and every wrapper, handle
   and derived table is torn down at shut-down. Normal release stays
   telemetry-quiet (nothing installs without the gate).

   What it counts, per task-group name (stonehearth:work, farming groups,
   ...) and per worker:
     feeds/unfeeds     TaskFeeder:_feed/_unfeed -> TaskAction injections into
                       a worker's AI (the Task x Worker fan-out)
     frames            TaskAction:_create_execution_frame (child frames)
     thinks            TaskAction:_start_stop_thinking transitions that THIS
                       observer saw start; live/peak child-thinks (a stop is
                       counted down only for a start it counted up, G-776 §5)
     try_ok/try_fail   Task:__action_try_start (lease attempts / failures; a
                       refusal ends in ai:abort, an error through the wrapper)
     runs/completes    TaskAction:run entered / finished
     stops_incomplete  TaskAction:stop without a completion (cancel/replan)
     live/peak actions TaskAction instances alive
     gaps              game-ms from a worker's last task stop to its next task
                       start (idle gap) and from start_thinking to start
                       (ready->run gap)
     pathfinders       _radiant.sim.create_{astar,direct,bfs}_path_finder per
                       worker, attributed to the worker's current task group
     wall              Lua wall (us) inside the wrapped bodies of the timed
                       slots (never `run`, which yields for the whole task)
     observer          the observer's own direct wall per timed slot
                       (wrapper time minus body time) and call counts per slot

   Transparency (G-775/G-776): wrappers pack/unpack with the exact value count
   (nil holes and trailing nils preserved) and rethrow the original error
   object unchanged; every wrapper carries the install generation and, when
   that generation is no longer live (torn down while a later foreign wrapper
   still calls it), delegates straight to its base as a tail call -- no
   clock, allocation or counter. The group name is cached in an observer-
   owned weak-key table, never on the action object. Install is one
   transaction (lib.txn_install): every slot is preflighted -- stock body at
   the pinned line span, or an AOC owner file matched as an exact normalized
   path suffix on a '/' boundary -- with a fault point after every mutation
   step; the handles are then armed one by one under pcall into a ledger and
   any failure destroys what was created and tears the committed install back
   to stock. Teardown is idempotent and owner-exact. Pure aggregation lives in
   AI2.stats so the offline cell drives it with fakes.
]]

local AI2 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('ai2'))
local _installed = false      -- install() ran (gate checked)
local ROW_CAP_GROUPS = 24

local function _now_us()
   local h = rawget(_G, '_host')
   if h and h.get_realtime_us then
      return h:get_realtime_us()
   end
   return radiant.get_realtime() * 1e6
end

local function _game_ms()
   local ok, v = pcall(function() return radiant.gamestate.now() end)
   return ok and tonumber(v) or 0
end

local function pack(...) return { n = select('#', ...), ... } end

-- ---------------------------------------------------------------- pure aggregation
function AI2.new_stats()
   return { groups = {}, workers = {}, pf = { astar = 0, direct = 0, bfs = 0 }, t0_ms = nil,
            slots = {},    -- slot -> { calls, obs_us, body_us }
            rounds = AI2.new_rounds() }
end

local GROUP_KEYS = { 'feeds', 'unfeeds', 'frames', 'think_start', 'think_stop', 'live_thinks', 'peak_thinks',
                     'try_ok', 'try_fail', 'runs', 'completes', 'stops_incomplete', 'destroys', 'live_actions', 'peak_actions',
                     'wall_us', 'run_ms', 'pf_astar', 'pf_direct', 'pf_bfs',
                     'gap_n', 'gap_ms', 'gap_max_ms', 'ready_n', 'ready_ms' }

function AI2.group(stats, name)
   name = tostring(name or '?')
   local g = stats.groups[name]
   if not g then
      g = {}
      for _, k in ipairs(GROUP_KEYS) do g[k] = 0 end
      stats.groups[name] = g
   end
   return g
end

function AI2.bump(stats, name, key, n)
   local g = AI2.group(stats, name)
   g[key] = g[key] + (n or 1)
   if key == 'live_thinks' and g.live_thinks > g.peak_thinks then g.peak_thinks = g.live_thinks end
   if key == 'live_actions' and g.live_actions > g.peak_actions then g.peak_actions = g.live_actions end
   return g
end

function AI2.slot(stats, name)
   local s = stats.slots[name]
   if not s then
      s = { calls = 0, obs_us = 0, body_us = 0 }
      stats.slots[name] = s
   end
   return s
end

-- Cause split of _start_stop_thinking per group (phase 1, read-only).
local CAUSE_TASK_STARTED, CAUSE_TASK_STOPPED, CAUSE_TASK_OTHER, CAUSE_STOP_SYNC, CAUSE_AVAIL, CAUSE_START_DEFERRED = 1, 2, 3, 4, 5, 6
local CAUSE_NAMES = { 'task_started', 'task_stopped', 'task_other', 'stop_sync', 'avail', 'start_deferred' }
AI2.CAUSE_NAMES = CAUSE_NAMES
function AI2.cause(g, c, outcome, us)
   local cs = g.causes
   if not cs then cs = {}; g.causes = cs end
   local e = cs[c]
   if not e then e = { start = 0, stop = 0, noop = 0, us = 0 }; cs[c] = e end
   e[outcome] = e[outcome] + 1
   e.us = e.us + (us or 0)
   return e
end
local function _cause_fields(g)
   local cs = g.causes
   if not cs then return nil end
   local parts = {}
   for c = 1, #CAUSE_NAMES do
      local e = cs[c]
      if e then parts[#parts + 1] = string.format('%s=%d/%d/%d/%d', CAUSE_NAMES[c], e.start, e.stop, e.noop, math.floor(e.us)) end
   end
   return table.concat(parts, ' ')
end

function AI2.worker(stats, id)
   local w = stats.workers[id]
   if not w then
      w = { group = nil, last_stop_ms = nil, think_ms = nil, pf = 0, runs = 0 }
      stats.workers[id] = w
   end
   return w
end

-- A worker starts a task action: records the idle gap since its last stop and
-- the ready->run gap since its start_thinking, both in game ms.
function AI2.on_start(stats, id, group, now_ms)
   local w = AI2.worker(stats, id)
   local g = AI2.group(stats, group)
   if w.last_stop_ms then
      local gap = now_ms - w.last_stop_ms
      if gap >= 0 then
         g.gap_n = g.gap_n + 1
         g.gap_ms = g.gap_ms + gap
         if gap > g.gap_max_ms then g.gap_max_ms = gap end
      end
      w.last_stop_ms = nil
   end
   if w.think_ms then
      local rg = now_ms - w.think_ms
      if rg >= 0 then g.ready_n = g.ready_n + 1; g.ready_ms = g.ready_ms + rg end
      w.think_ms = nil
   end
   w.group = group
   w.runs = w.runs + 1
end

function AI2.on_stop(stats, id, now_ms)
   local w = AI2.worker(stats, id)
   w.last_stop_ms = now_ms
   w.group = nil
end

function AI2.on_pathfinder(stats, id, kind)
   stats.pf[kind] = (stats.pf[kind] or 0) + 1
   local w = stats.workers[id]
   if w then
      w.pf = w.pf + 1
      if w.group then AI2.bump(stats, w.group, 'pf_' .. kind) end
   end
end

local SLOT_ORDER = { 'feed', 'unfeed', 'frame', 'think', 'start_thinking', 'start', 'run', 'stop', 'destroy', 'pf_astar', 'pf_direct', 'pf_bfs' }

-- ---------------------------------------------------------------- phase A: win/loss per deferred start (G-781, corrected per G-782)
-- A deferred start opens its record BEFORE the stock body runs (a child
-- think may report ready synchronously inside frame:start_thinking); the
-- record is confirmed when the body actually started thinking and discarded
-- otherwise. Readiness is observed at the REAL think-progress callback:
-- V-160's cached callback (the live _start_stop_thinking owner) calls
-- AI2.observe_think(action, state) for ready/unready/rejected; update_utility
-- is NOT a ready signal (the utility_changed callback calls it too). Without
-- that observer the ready fields are reported as unavailable, never guessed.
-- TaskAction:start with a granted lease = the native winner. The record
-- closes on the synchronous stop (won / lost_ready / lost_unready) or on
-- destroy (destroyed, reported separately); records still open at report
-- time are `open`. life_us is elapsed lifetime think->close, not CPU.
-- A worker's round = the deferred starts open together before a lease; a
-- start after the lease opens the next round. It resolves with a winner, with
-- no winner when every member stopped, or `censored` when a member's end was
-- a destroy. Two hypothetical short lists: readiness order (hindsight only,
-- reported as hind_*) and worker->target distance with a stable tie-break,
-- counted only on rounds where every member's distance is known.
local TOPK = 3
local WIN_KEYS = { 'starts', 'ready', 'unready', 'rejected', 'won', 'lost_ready', 'lost_unready', 'destroyed', 'life_us', 'ready_us',
                   'hind_topk_hit', 'rounds_won', 'dist_topk_hit', 'dist_all_known', 'dist_unknown' }
local _ready_source = 'none'   -- 'v160' when the live replica reports the progress callback to us

-- Second hypothetical short list: rank the round's candidates by the plain
-- distance worker -> task target (the first entity or point found in the
-- task's args; nil when the task carries no place). A broker could compute
-- this before any child think runs, so "winner among the K nearest" is the
-- lossless-coverage estimate for a pre-filter at the feeder seam.
function AI2.target_pos(args)
   if type(args) ~= 'table' then return nil end
   for _, v in pairs(args) do
      local tv = type(v)
      if tv == 'userdata' or tv == 'table' then
         if v.x ~= nil and v.y ~= nil and v.z ~= nil and type(v.x) == 'number' then return v end
         if type(v.get_component) == 'function' and type(v.is_valid) == 'function' then
            local ok, p = pcall(function() return v:is_valid() and radiant.entities.get_world_location(v) or nil end)
            if ok and p then return p end
         end
      end
   end
   return nil
end
function AI2.worker_dist(entity, args)
   local ok, d = pcall(function()
      local tp = AI2.target_pos(args)
      if not tp then return nil end
      local wp = radiant.entities.get_world_location(entity)
      if not wp then return nil end
      return wp:distance_to(tp)
   end)
   return ok and d or nil
end
function AI2.win(g)
   local w = g.win
   if not w then
      w = {}
      for _, k in ipairs(WIN_KEYS) do w[k] = 0 end
      g.win = w
   end
   return w
end
function AI2.new_rounds()
   return { rounds = 0, resolved_win = 0, resolved_nowin = 0, resolved_censored = 0, members_sum = 0, members_max = 0,
            hind_topk_hit = 0, dist_topk_hit = 0, dist_all_known = 0, dist_unknown = 0, late_starts = 0, open = {} }
end
-- rec = per action record, worker = worker id (may be nil). A start after the
-- open round already has a winner belongs to the NEXT decision: the old round
-- is detached (its remaining members still close against it) and a new one
-- opens.
function AI2.round_open(stats, rec, worker)
   local R = stats.rounds
   if worker == nil then return nil end
   local r = R.open[worker]
   if r and r.winner then
      R.late_starts = R.late_starts + 1
      R.open[worker] = nil
      r = nil
   end
   if not r then
      r = { n = 0, live = 0, ready_n = 0, winner = false, destroyed_n = 0, members = {} }
      R.open[worker] = r
      R.rounds = R.rounds + 1
   end
   r.n = r.n + 1; r.live = r.live + 1
   r.members[#r.members + 1] = rec
   R.members_sum = R.members_sum + 1
   if r.n > R.members_max then R.members_max = r.n end
   rec.round = r
   return r
end
-- A provisional record whose body did not start thinking leaves the round
-- again (exact undo of round_open for that member).
function AI2.round_unopen(stats, rec, worker)
   local R = stats.rounds
   local r = rec.round
   if not r then return end
   r.n = r.n - 1; r.live = r.live - 1
   R.members_sum = R.members_sum - 1
   for i = #r.members, 1, -1 do if r.members[i] == rec then table.remove(r.members, i); break end end
   rec.round = nil
   if r.n <= 0 then
      R.rounds = R.rounds - 1
      if worker ~= nil and R.open[worker] == r then R.open[worker] = nil end
   end
end
-- Distance rank with a stable tie-break (task id): 1 + members strictly
-- nearer, or equally near with a smaller id. nil when rec or ANY member has
-- no distance (an unknown rival never silently leaves the denominator).
function AI2.dist_rank(rec)
   local r = rec.round
   if not r or rec.dist == nil then return nil, false end
   local rank, all_known = 1, true
   for _, m in ipairs(r.members) do
      if m.dist == nil then all_known = false
      elseif m ~= rec then
         if m.dist < rec.dist or (m.dist == rec.dist and tostring(m.task_id) < tostring(rec.task_id)) then rank = rank + 1 end
      end
   end
   return rank, all_known
end
-- Readiness observed at the real think-progress callback (V-160's replica).
function AI2.observe_think(stats, rec, state)
   if not rec then return end
   local w = AI2.win(AI2.group(stats, rec.group))
   if state == 'ready' then
      if not rec.ready then
         rec.ready = true
         w.ready = w.ready + 1
         w.ready_us = w.ready_us + (_now_us() - rec.t0)
         local r = rec.round
         if r then r.ready_n = r.ready_n + 1; rec.rank = r.ready_n end
      end
   elseif state == 'unready' then
      w.unready = w.unready + 1
   elseif state == 'rejected' then
      w.rejected = w.rejected + 1
   end
end
-- The winner resolves the round; the remaining members close as lost.
-- Returns resolved, hind_topk, dist_topk, dist_all_known.
function AI2.round_won(stats, rec, worker)
   local R = stats.rounds
   local r = rec.round
   if r and not r.winner then
      r.winner = true
      R.resolved_win = R.resolved_win + 1
      local hind = (rec.rank ~= nil and rec.rank <= TOPK)
      if hind then R.hind_topk_hit = R.hind_topk_hit + 1 end
      local drank, all_known = AI2.dist_rank(rec)
      if all_known and drank ~= nil then
         R.dist_all_known = R.dist_all_known + 1
         if drank <= TOPK then R.dist_topk_hit = R.dist_topk_hit + 1 end
         return true, hind, drank <= TOPK, true
      end
      R.dist_unknown = R.dist_unknown + 1
      return true, hind, false, false
   end
   return false, false, false, false
end
-- reason: 'stop' | 'destroy'
function AI2.round_close(stats, rec, worker, reason)
   local R = stats.rounds
   local r = rec.round
   if not r then return end
   r.live = r.live - 1
   if reason == 'destroy' then r.destroyed_n = r.destroyed_n + 1 end
   if r.live <= 0 then
      if not r.winner then
         if r.destroyed_n > 0 then R.resolved_censored = R.resolved_censored + 1 else R.resolved_nowin = R.resolved_nowin + 1 end
      end
      if worker ~= nil and R.open[worker] == r then R.open[worker] = nil end
   end
end

-- Lines for the log. The first line is the V-087 family row
-- `AI2SHADOW <tag> k=v ...` with MONOTONE totals only (the window oracle
-- treats every numeric key of a *SHADOW SUMMARY/FINAL row as a cumulative
-- counter). Then `AI2SHADOW SLOTS <tag> ...` (monotone per-slot calls and
-- observer/body wall), per-group monotone lines `AI2SHADOW GROUP <tag>
-- <name> ...`, per-group gauges `AI2SHADOW GROUPGAUGE <tag> <name> ...` and
-- the global gauges `AI2SHADOW GAUGE <tag> ...`; none of those match the
-- family regex.
function AI2.report(stats, tag, cap)
   cap = cap or ROW_CAP_GROUPS
   local names = {}
   for n in pairs(stats.groups) do names[#names + 1] = n end
   table.sort(names)
   local tot = {}
   for _, k in ipairs(GROUP_KEYS) do tot[k] = 0 end
   for _, n in ipairs(names) do
      local g = stats.groups[n]
      for _, k in ipairs(GROUP_KEYS) do tot[k] = tot[k] + g[k] end
   end
   local nw, busy, pfw, live_thinks, live_actions = 0, 0, 0, 0, 0
   for _, w in pairs(stats.workers) do nw = nw + 1; if w.group then busy = busy + 1 end; pfw = pfw + w.pf end
   for _, n in ipairs(names) do local g = stats.groups[n]; live_thinks = live_thinks + g.live_thinks; live_actions = live_actions + g.live_actions end
   local lines = {}
   lines[#lines + 1] = string.format('AI2SHADOW %s feeds=%d unfeeds=%d frames=%d thinks=%d think_stops=%d try_ok=%d try_fail=%d runs=%d completes=%d stops_incomplete=%d destroys=%d pf_astar=%d pf_direct=%d pf_bfs=%d gap_n=%d gap_ms=%d ready_n=%d ready_ms=%d wall_ms=%d run_ms=%d',
      tag, tot.feeds, tot.unfeeds, tot.frames, tot.think_start, tot.think_stop, tot.try_ok, tot.try_fail, tot.runs, tot.completes, tot.stops_incomplete, tot.destroys,
      stats.pf.astar or 0, stats.pf.direct or 0, stats.pf.bfs or 0, tot.gap_n, tot.gap_ms, tot.ready_n, tot.ready_ms, math.floor(tot.wall_us / 1000), tot.run_ms)
   local sp = {}
   for _, sname in ipairs(SLOT_ORDER) do
      local s = stats.slots[sname]
      if s then sp[#sp + 1] = string.format('%s_calls=%d %s_obs_us=%d %s_body_us=%d', sname, s.calls, sname, math.floor(s.obs_us), sname, math.floor(s.body_us)) end
   end
   lines[#lines + 1] = 'AI2SHADOW SLOTS ' .. tag .. ' ' .. (#sp > 0 and table.concat(sp, ' ') or 'none=0')
   for i, n in ipairs(names) do
      if i > cap then lines[#lines + 1] = string.format('AI2SHADOW GROUP %s truncated=%d', tag, #names - cap); break end
      local g = stats.groups[n]
      lines[#lines + 1] = string.format('AI2SHADOW GROUP %s %s feeds=%d unfeeds=%d frames=%d thinks=%d/%d peak=%d try=%d/%d runs=%d completes=%d stops_incomplete=%d destroys=%d peak_actions=%d wall_ms=%.1f run_ms=%d pf=%d/%d/%d gap_n=%d gap_avg_ms=%.0f gap_max_ms=%d ready_n=%d ready_avg_ms=%.0f',
         tag, n, g.feeds, g.unfeeds, g.frames, g.think_start, g.think_stop, g.peak_thinks, g.try_ok, g.try_fail, g.runs, g.completes, g.stops_incomplete, g.destroys,
         g.peak_actions, g.wall_us / 1000, g.run_ms, g.pf_astar, g.pf_direct, g.pf_bfs,
         g.gap_n, g.gap_n > 0 and g.gap_ms / g.gap_n or 0, g.gap_max_ms, g.ready_n, g.ready_n > 0 and g.ready_ms / g.ready_n or 0)
      lines[#lines + 1] = string.format('AI2SHADOW GROUPGAUGE %s %s live_thinks=%d live_actions=%d', tag, n, g.live_thinks, g.live_actions)
   end
   -- cause=start/stop/noop/us per group (monotone; not a family row). Every
   -- group, never capped: G-780 wants the group rows to sum exactly to
   -- CAUSETOT (batch19: 2 of 26 groups fell under the GROUP cap).
   for _, n in ipairs(names) do
      local cf = _cause_fields(stats.groups[n])
      if cf then lines[#lines + 1] = string.format('AI2SHADOW CAUSE %s %s %s', tag, n, cf) end
   end
   -- totals across ALL groups (including truncated ones)
   local tc = {}
   for _, n in ipairs(names) do
      local cs = stats.groups[n].causes
      if cs then for c, e in pairs(cs) do local t = tc[c]; if not t then t = { start = 0, stop = 0, noop = 0, us = 0 }; tc[c] = t end; t.start = t.start + e.start; t.stop = t.stop + e.stop; t.noop = t.noop + e.noop; t.us = t.us + e.us end end
   end
   if next(tc) then lines[#lines + 1] = string.format('AI2SHADOW CAUSETOT %s %s', tag, _cause_fields({ causes = tc })) end
   -- phase A: per-group win/loss of deferred starts (every group) + round totals
   local wt = {}
   for _, k in ipairs(WIN_KEYS) do wt[k] = 0 end
   local any = false
   for _, n in ipairs(names) do
      local w = stats.groups[n].win
      if w then
         any = true
         for _, k in ipairs(WIN_KEYS) do wt[k] = wt[k] + w[k] end
         local open = w.starts - w.won - w.lost_ready - w.lost_unready - w.destroyed
         if open < 0 then open = 0 end
         -- %.0f for the microsecond sums: they pass 2^31 within a window and
         -- %d wraps negative in Lua 5.1 (batch25: life_us=-2147483648)
         lines[#lines + 1] = string.format('AI2SHADOW WIN %s %s starts=%d ready=%d unready=%d rejected=%d won=%d lost_ready=%d lost_unready=%d destroyed=%d open=%d life_us=%.0f ready_us=%.0f hind_topk_hit=%d rounds_won=%d dist_topk_hit=%d dist_all_known=%d dist_unknown=%d',
            tag, n, w.starts, w.ready, w.unready, w.rejected, w.won, w.lost_ready, w.lost_unready, w.destroyed, open, math.floor(w.life_us), math.floor(w.ready_us),
            w.hind_topk_hit, w.rounds_won, w.dist_topk_hit, w.dist_all_known, w.dist_unknown)
      end
   end
   if any then
      local R = stats.rounds
      local open = wt.starts - wt.won - wt.lost_ready - wt.lost_unready - wt.destroyed
      if open < 0 then open = 0 end
      lines[#lines + 1] = string.format('AI2SHADOW WINTOT %s starts=%d ready=%d unready=%d rejected=%d won=%d lost_ready=%d lost_unready=%d destroyed=%d open=%d life_us=%.0f ready_us=%.0f hind_topk_hit=%d rounds_won=%d dist_topk_hit=%d dist_all_known=%d dist_unknown=%d ready_source=%s',
         tag, wt.starts, wt.ready, wt.unready, wt.rejected, wt.won, wt.lost_ready, wt.lost_unready, wt.destroyed, open, math.floor(wt.life_us), math.floor(wt.ready_us),
         wt.hind_topk_hit, wt.rounds_won, wt.dist_topk_hit, wt.dist_all_known, wt.dist_unknown, _ready_source)
      -- a round with a winner stays open until its losers close, so it is both
      -- resolved_win and open; the exact identity is
      -- rounds == resolved_win + resolved_nowin + resolved_censored + open_unresolved
      local open_rounds, open_unresolved = 0, 0
      for _, r in pairs(R.open) do open_rounds = open_rounds + 1; if not r.winner then open_unresolved = open_unresolved + 1 end end
      lines[#lines + 1] = string.format('AI2SHADOW ROUNDS %s rounds=%d resolved_win=%d resolved_nowin=%d resolved_censored=%d open_rounds=%d open_unresolved=%d members_sum=%d members_max=%d late_starts=%d hind_topk_hit=%d dist_topk_hit=%d dist_all_known=%d dist_unknown=%d topk=%d',
         tag, R.rounds, R.resolved_win, R.resolved_nowin, R.resolved_censored, open_rounds, open_unresolved, R.members_sum, R.members_max, R.late_starts, R.hind_topk_hit, R.dist_topk_hit, R.dist_all_known, R.dist_unknown, TOPK)
   end
   lines[#lines + 1] = string.format('AI2SHADOW GAUGE %s workers_seen=%d busy_now=%d live_thinks=%d live_actions=%d pathfinders_by_worker=%d groups=%d',
      tag, nw, busy, live_thinks, live_actions, pfw, #names)
   return lines
end

-- ---------------------------------------------------------------- generation + transparent wrapper (pure)
local _gen_live = 0          -- generation of the live install; 0 = none
AI2._gen = 0                 -- last generation ever armed

-- Calls `old` with the exact arguments, hands `after` the packed results
-- (r.n values, r[1] = ok) and the body wall in us, returns exactly what `old`
-- returned (nil holes and trailing nils included) or rethrows the very same
-- error object. `before`/`after` never influence the caller's outcome.
-- While `gen` is not the live generation the wrapper is a pure tail call to
-- `old` (a later foreign wrapper may still call it after teardown, G-776 §4).
-- slot: name in stats.slots for the observer's own direct wall (timed only).
function AI2.make_wrapper(old, gen, before, after, timed, slot, stats_fn)
   if timed == nil then timed = true end
   -- Timed slots clock the BODY from inside the protected call, so pcall,
   -- the return table and pack land in the observer's own share (G-777: the
   -- earlier t1/t2 bracket booked them as body).
   local body_us = 0
   local timed_old = timed and function(self, ...)
      local a = _now_us()
      local r = pack(old(self, ...))
      body_us = _now_us() - a
      return unpack(r, 1, r.n)
   end or old
   return function(self, ...)
      if _gen_live ~= gen then return old(self, ...) end
      local t0 = timed and _now_us() or 0
      local ctx = nil
      if before then local okb, c = pcall(before, self, ...); if okb then ctx = c end end
      body_us = 0
      local r = pack(pcall(timed_old, self, ...))
      local us = body_us
      if after then pcall(after, self, ctx, us, r) end
      if slot then
         local s = AI2.slot(stats_fn(), slot)
         s.calls = s.calls + 1
         if timed then
            s.body_us = s.body_us + us
            s.obs_us = s.obs_us + ((_now_us() - t0) - us)
         end
      end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, r.n)
   end
end

-- ---------------------------------------------------------------- owners
-- Stock line spans (release-949 files) and the AOC modules that wrap the same
-- slot in a default boot; anything else is a foreign owner (SKIP).
local FEEDER_PATH = 'stonehearth.services.server.tasks.task_feeder'
local ACTION_PATH = 'stonehearth.services.server.tasks.task_action'
local FEEDER_FILE = 'stonehearth/services/server/tasks/task_feeder.lua'
local ACTION_FILE = 'stonehearth/services/server/tasks/task_action.lua'
local SLOTS = {
   feeder = {
      { key = '_feed',   file = FEEDER_FILE, span = { 75, 93 },   aoc = { 'v078_registry', 'v078_foreign', 'v217_census', 'v591_wins' } },
      { key = '_unfeed', file = FEEDER_FILE, span = { 95, 119 },  aoc = { 'v078_registry', 'v180_wins', 'v591_wins' } },
   },
   action = {
      { key = '_create_execution_frame', file = ACTION_FILE, span = { 45, 52 },   aoc = {} },
      { key = '_start_stop_thinking',    file = ACTION_FILE, span = { 54, 122 },  aoc = { 'v160_wins', 'v172_fix' } },
      { key = 'start_thinking',          file = ACTION_FILE, span = { 168, 177 }, aoc = { 'v172_fix' } },
      { key = 'start',                   file = ACTION_FILE, span = { 185, 193 }, aoc = {} },
      { key = 'run',                     file = ACTION_FILE, span = { 195, 202 }, aoc = {} },
      { key = 'stop',                    file = ACTION_FILE, span = { 204, 211 }, aoc = {} },
      { key = 'destroy',                 file = ACTION_FILE, span = { 213, 244 }, aoc = { 'v172_fix' } },   -- V-172 wraps the destroy slot
   },
   pf = { 'create_astar_path_finder', 'create_direct_path_finder', 'create_bfs_path_finder' },
}
AI2.SLOTS = SLOTS

-- Normalized source ends with `suffix` on a '/' boundary (or equals it).
local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end
AI2.ends_with_path = _ends_with_path

-- Returns true, 'stock'|'aoc:<module>' or false, reason. Never throws. An AOC
-- owner must be the exact file `aoc/patches/<module>.lua` (G-776 §2: no
-- substring match, `v160_wins_extra.lua` is refused).
function AI2.owner_of(fn, slot)
   if type(fn) ~= 'function' then return false, 'not a function (' .. type(fn) .. ')' end
   local ok, d = pcall(debug.getinfo, fn, 'S')
   if not ok or type(d) ~= 'table' then return false, 'getinfo failed' end
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   -- stock: the exact normalized path suffix on a '/' boundary AND the pinned span (G-777 §2)
   if _ends_with_path(src, slot.file) and d.linedefined == slot.span[1] and d.lastlinedefined == slot.span[2] then
      return true, 'stock'
   end
   for _, m in ipairs(slot.aoc or {}) do
      if _ends_with_path(src, 'aoc/patches/' .. m .. '.lua') then return true, 'aoc:' .. m end
   end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

-- ---------------------------------------------------------------- live state
local _s = AI2.new_stats()
AI2.stats = _s
local function _stats() return _s end
local _live = setmetatable({}, { __mode = 'k' })      -- action -> { group, running, completed, started_ms }
local _group_cache = setmetatable({}, { __mode = 'k' })   -- action -> group name (observer-owned, G-776 §1)
local _thinking = setmetatable({}, { __mode = 'k' })  -- action -> true while a start THIS observer counted is open (G-776 §5)
local _tstart = setmetatable({}, { __mode = 'k' })    -- action -> phase A win/loss record of its open deferred start (G-781)
local _observer_fn, _observer_owner = nil, nil       -- our V-160 think_observer and the module that holds it
local _owned = {}     -- { tbl, key, wrapper, base } written by the last committed install
local _handles = {}   -- timer / listener handles owned by the live install
local _live_install = false

-- Group name resolved once per action and cached in the observer's own weak
-- table (the task drops its group at destroy; the game's action object is
-- never written to).
local function _group_of_action(a)
   local cached = _group_cache[a]
   if cached then return cached end
   local ok, name = pcall(function() return a._task._task_group:get_name() end)
   name = (ok and name) or '?'
   _group_cache[a] = name
   return name
end
local function _feeder_group(self)
   local ok, name = pcall(function() return self._task._task_group:get_name() end)
   return (ok and name) or '?'
end
local function _id_of(e)
   local ok, v = pcall(function() return e:get_id() end)
   return ok and v or nil
end
-- Known worker record for an entity, or nil; no pcall (get_id is a plain
-- method on every entity handed to the pathfinder constructors).
local function stats_worker_of(entity)
   local get_id = entity.get_id
   if type(get_id) ~= 'function' then return nil end
   return _s.workers[get_id(entity)]
end

-- Builds every wrapper for generation `gen` against the given classes; pure
-- apart from the stats tables it feeds. deps: { feeder, action, sim }.
function AI2.build_wrappers(deps, gen)
   local W = { feeder = {}, action = {}, pf = {} }
   local F, A, sim = deps.feeder, deps.action, deps.sim
   local mk = function(old, before, after, timed, slot) return AI2.make_wrapper(old, gen, before, after, timed, slot, _stats) end
   W.feeder._feed = mk(F._feed, function(self) return _feeder_group(self) end,
      function(self, group, us) local g = AI2.bump(_s, group, 'feeds'); g.wall_us = g.wall_us + us end, true, 'feed')
   W.feeder._unfeed = mk(F._unfeed, function(self) return _feeder_group(self) end,
      function(self, group, us) local g = AI2.bump(_s, group, 'unfeeds'); g.wall_us = g.wall_us + us end, true, 'unfeed')
   -- `before` returns a scalar (the group is cached in the weak table, ids
   -- are re-read in `after`): no per-call context tables on the hot slots.
   W.action._create_execution_frame = mk(A._create_execution_frame,
      function(self) return self._execution_frame ~= nil end,
      function(self, had) if not had and self._execution_frame then AI2.bump(_s, _group_of_action(self), 'frames') end end, false, 'frame')
   -- Phase 1 cause split (G-779): every _start_stop_thinking call is classed
   -- by what reached it, read from the call itself (no getinfo, no tables):
   --   task_started/task_stopped/task_other  a Task state event (payload = the task)
   --   stop_sync      TaskAction:stop_thinking set _should_think=false and called synchronously
   --   availability   'work_availability_changed' while already thinking
   --   start_deferred the on_game_loop_once callback from start_thinking
   -- and by its outcome (start | stop | noop). `before` packs cause*2+was.
   -- Phase A (G-782): a deferred start opens its record here, BEFORE the body,
   -- so a synchronous ready inside frame:start_thinking is seen; `after`
   -- confirms it on outcome 'start' and discards it otherwise.
   W.action._start_stop_thinking = mk(A._start_stop_thinking,
      function(self, payload)
         local was = (self._thinking == true) and 1 or 0
         local c
         if type(payload) == 'table' then
            local st = rawget(payload, '_state')
            c = (st == 'started' and CAUSE_TASK_STARTED) or (st == 'stopped' and CAUSE_TASK_STOPPED) or CAUSE_TASK_OTHER
         elseif self._should_think == false then c = CAUSE_STOP_SYNC
         elseif was == 1 then c = CAUSE_AVAIL
         else c = CAUSE_START_DEFERRED end
         if c == CAUSE_START_DEFERRED and not _tstart[self] then
            local group = _group_of_action(self)
            local rec = { t0 = _now_us(), group = group, worker = _id_of(self._entity), ready = false, won = false, provisional = true,
                          task_id = (self._task and self._task._id) or 0 }
            rec.dist = AI2.worker_dist(self._entity, self._task and self._task._args)
            _tstart[self] = rec
            AI2.round_open(_s, rec, rec.worker)
         end
         return c * 2 + was
      end,
      function(self, packed, us)
         local was = packed % 2 == 1
         local cause = (packed - (was and 1 or 0)) / 2
         local now = self._thinking == true
         local group = _group_of_action(self)
         local g = AI2.group(_s, group)
         g.wall_us = g.wall_us + us
         local outcome = 'noop'
         if now and not was then
            outcome = 'start'
            AI2.bump(_s, group, 'think_start')
            if not _thinking[self] then _thinking[self] = true; AI2.bump(_s, group, 'live_thinks', 1) end
            local rec = _tstart[self]
            if rec and rec.provisional then
               rec.provisional = false
               AI2.win(g).starts = AI2.win(g).starts + 1
            end
         else
            local rec = _tstart[self]
            if rec and rec.provisional then
               -- the body did not start thinking after all: exact undo
               AI2.round_unopen(_s, rec, rec.worker)
               _tstart[self] = nil
            end
            if was and not now then
               outcome = 'stop'
               AI2.bump(_s, group, 'think_stop')
               -- only a start this observer counted comes down (V-172's captured path can start a think unseen)
               if _thinking[self] then _thinking[self] = nil; AI2.bump(_s, group, 'live_thinks', -1) end
               rec = _tstart[self]
               if rec then
                  local w = AI2.win(AI2.group(_s, rec.group))
                  w.life_us = w.life_us + (_now_us() - rec.t0)
                  if not rec.won then
                     if rec.ready then w.lost_ready = w.lost_ready + 1 else w.lost_unready = w.lost_unready + 1 end
                  end
                  AI2.round_close(_s, rec, rec.worker, 'stop')
                  _tstart[self] = nil
               end
            end
         end
         AI2.cause(g, cause, outcome, us)
      end, true, 'think')
   W.action.start_thinking = mk(A.start_thinking,
      function(self) _group_of_action(self); return _id_of(self._entity) end,
      function(self, id) if id then AI2.worker(_s, id).think_ms = _game_ms() end end, false, 'start_thinking')
   W.action.start = mk(A.start,
      function(self) return (self._task and self._task._running_actions and self._task._running_actions[self]) and true or false end,
      function(self, was_running, us, r)
         local group = _group_of_action(self)
         local g = AI2.group(_s, group)
         g.wall_us = g.wall_us + us
         local started = r[1] and self._task and self._task._running_actions and self._task._running_actions[self]
         if started and not was_running then
            AI2.bump(_s, group, 'try_ok')
            local id = _id_of(self._entity)
            if id then AI2.on_start(_s, id, group, _game_ms()) end
            local rec = _live[self]; if not rec then rec = {}; _live[self] = rec; AI2.bump(_s, group, 'live_actions', 1) end
            rec.group, rec.running, rec.completed, rec.started_ms = group, true, false, _game_ms()
            -- phase A: the lease is the native winner of the worker's round
            local tr = _tstart[self]
            if tr and not tr.won and not tr.provisional then
               tr.won = true
               local w = AI2.win(AI2.group(_s, tr.group))
               w.won = w.won + 1
               local resolved, hind, dist_topk, all_known = AI2.round_won(_s, tr, tr.worker)
               if resolved then w.rounds_won = w.rounds_won + 1 end
               if hind then w.hind_topk_hit = w.hind_topk_hit + 1 end
               if resolved then
                  if all_known then w.dist_all_known = w.dist_all_known + 1 else w.dist_unknown = w.dist_unknown + 1 end
               end
               if dist_topk then w.dist_topk_hit = w.dist_topk_hit + 1 end
            end
         else
            AI2.bump(_s, group, 'try_fail')
         end
      end, true, 'start')
   -- run yields for the whole task: its elapsed time is duration (game ms), never Lua wall.
   W.action.run = mk(A.run,
      function(self) AI2.bump(_s, _group_of_action(self), 'runs'); return true end,
      function(self, _, us, r)
         if not r[1] then return end
         local g = AI2.bump(_s, _group_of_action(self), 'completes')
         local rec = _live[self]; if rec then rec.completed = true; g.run_ms = g.run_ms + math.max(0, _game_ms() - (rec.started_ms or _game_ms())) end
      end, false, 'run')
   W.action.stop = mk(A.stop,
      nil,
      function(self, _, us)
         local group = _group_of_action(self)
         local g = AI2.group(_s, group)
         g.wall_us = g.wall_us + us
         local rec = _live[self]
         if rec and rec.running then
            rec.running = false
            if not rec.completed then AI2.bump(_s, group, 'stops_incomplete') end
            local id = _id_of(self._entity)
            if id then AI2.on_stop(_s, id, _game_ms()) end
         end
      end, true, 'stop')
   W.action.destroy = mk(A.destroy,
      function(self) return _group_of_action(self) end,
      function(self, group)
         AI2.bump(_s, group, 'destroys')
         local rec = _live[self]
         if rec then _live[self] = nil; AI2.bump(_s, rec.group or group, 'live_actions', -1) end
         if _thinking[self] then _thinking[self] = nil; AI2.bump(_s, group, 'live_thinks', -1) end
         -- phase A: a destroy without an observed stop closes the record as
         -- `destroyed` and censors its round (never a native no-winner)
         local tr = _tstart[self]
         if tr then
            if not tr.provisional then
               local w = AI2.win(AI2.group(_s, tr.group))
               w.destroyed = w.destroyed + 1
               w.life_us = w.life_us + (_now_us() - tr.t0)
               AI2.round_close(_s, tr, tr.worker, 'destroy')
            else
               AI2.round_unopen(_s, tr, tr.worker)
            end
            _tstart[self] = nil
         end
         _group_cache[self] = nil
      end, false, 'destroy')
   if type(sim) == 'table' then
      for _, fname in ipairs(SLOTS.pf) do
         local old = sim[fname]
         local kind = fname:match('^create_(%a+)_path_finder$')
         if type(old) == 'function' and kind then
            local slot = 'pf_' .. kind
            -- Pure tail call: exact returns and errors by construction, no
            -- pcall or allocation on the hottest slot (~100-250 starts/s);
            -- a dead generation delegates before touching anything.
            W.pf[fname] = function(entity, ...)
               if _gen_live ~= gen then return old(entity, ...) end
               local w = entity and stats_worker_of(entity)
               local pf = _s.pf
               pf[kind] = (pf[kind] or 0) + 1
               local s = _s.slots[slot]; if not s then s = AI2.slot(_s, slot) end
               s.calls = s.calls + 1
               if w then
                  w.pf = w.pf + 1
                  if w.group then AI2.bump(_s, w.group, 'pf_' .. kind) end
               end
               return old(entity, ...)
            end
         end
      end
   end
   return W
end

-- Transactional install body. opts.deps: { feeder, action, sim } for the
-- offline cell; the live install resolves the real classes and _radiant.sim.
function AI2.txn_body(t, opts)
   opts = opts or {}
   local F, A, sim
   t:preflight(function()
      F = (opts.deps and opts.deps.feeder) or radiant.mods.require(FEEDER_PATH)
      A = (opts.deps and opts.deps.action) or radiant.mods.require(ACTION_PATH)
      sim = (opts.deps and opts.deps.sim) or (rawget(_G, '_radiant') and _radiant.sim) or nil
      assert(type(F) == 'table' and type(A) == 'table', 'task classes missing')
      assert(rawget(A, '_sperf_ai2') == nil, 'already installed')
      assert(not _live_install, 'partial state: a previous install was not torn down')
      for _, s in ipairs(SLOTS.feeder) do local ok, why = AI2.owner_of(F[s.key], s); assert(ok, 'TaskFeeder.' .. s.key .. ' foreign owner (fail-open by design): ' .. tostring(why)) end
      for _, s in ipairs(SLOTS.action) do local ok, why = AI2.owner_of(A[s.key], s); assert(ok, 'TaskAction.' .. s.key .. ' foreign owner (fail-open by design): ' .. tostring(why)) end
      assert(type(sim) == 'table', '_radiant.sim missing')
      assert(rawget(sim, '_sperf_ai2') == nil, 'pathfinder slots already owned')
      for _, fname in ipairs(SLOTS.pf) do assert(type(sim[fname]) == 'function', fname .. ' missing') end
   end)
   local gen = AI2._gen + 1
   local W = AI2.build_wrappers({ feeder = F, action = A, sim = sim }, gen)
   local owned = {}
   local function own(tbl, key, wrapper)
      local base = t:mut(tbl, key, wrapper)
      owned[#owned + 1] = { tbl = tbl, key = key, wrapper = wrapper, base = base }
   end
   t:sentinel(A, '_sperf_ai2', true)
   t:fault('after_sentinel')
   for _, s in ipairs(SLOTS.feeder) do own(F, s.key, W.feeder[s.key]) end
   t:fault('after_feeder')
   for _, s in ipairs(SLOTS.action) do own(A, s.key, W.action[s.key]) end
   t:fault('after_action')
   t:sentinel(sim, '_sperf_ai2', true)
   for _, fname in ipairs(SLOTS.pf) do own(sim, fname, W.pf[fname]) end
   t:fault('after_pf')
   t:commit()
   _owned = owned
   _owned.sentinels = { { tbl = A, key = '_sperf_ai2' }, { tbl = sim, key = '_sperf_ai2' } }
   _live_install = true
   AI2._gen = gen
   _gen_live = gen
   _s.t0_ms = _game_ms()
   -- Phase A readiness source (G-782): V-160's cached think-progress callback
   -- reports ready/unready/rejected to whoever owns `think_observer`. Only
   -- taken when the slot is free; released owner-exactly at teardown. Without
   -- it the WIN ready fields stay at zero and ready_source says so.
   _ready_source = 'none'
   local V160 = opts.v160
   if V160 == nil then
      -- env.lua's require resolves the owning mod from debug level 3 = the Lua
      -- caller; `pcall(require, name)` puts a C frame there and the lookup falls
      -- through to a prefix-less host require that returns nil (batch25:
      -- ready_source=none for a whole window). The call site must be Lua code
      -- in this file AND not a tail call (`return require(...)` erases the
      -- closure's frame in Lua 5.1; batch26 lost a second window to that).
      local okr, mod = pcall(function()
            local m = require('patches.v160_wins')
            return m
         end)
      if okr and type(mod) == 'table' then V160 = mod end
   end
   if type(V160) == 'table' and V160.think_observer == nil then
      local mygen = gen
      _observer_fn = function(action, state) if _gen_live == mygen then AI2.observe_think(_s, _tstart[action], state) end end
      V160.think_observer = _observer_fn
      _observer_owner = V160
      _ready_source = 'v160'
   end
end

-- Idempotent, owner-exact teardown: handles destroyed, each slot restored
-- only while it still holds our wrapper (a later foreign wrapper is named
-- and left in place; its calls into our dead-generation wrapper delegate
-- straight to the base), sentinels cleared, derived state dropped. Returns
-- a ledger { restored, left, handles }.
function AI2.teardown()
   local ledger = { restored = 0, left = 0, handles = 0, left_keys = {} }
   _gen_live = 0
   for i = #_handles, 1, -1 do
      local h = _handles[i]
      pcall(function() h:destroy() end)
      ledger.handles = ledger.handles + 1
      _handles[i] = nil
   end
   if _live_install then
      for i = #_owned, 1, -1 do
         local o = _owned[i]
         if rawget(o.tbl, o.key) == o.wrapper then
            o.tbl[o.key] = o.base
            ledger.restored = ledger.restored + 1
         else
            ledger.left = ledger.left + 1
            ledger.left_keys[#ledger.left_keys + 1] = tostring(o.key)
            log:always('AI2SHADOW TEARDOWN slot %s not ours any more (later wrapper kept)', tostring(o.key))
         end
      end
      for _, sn in ipairs(_owned.sentinels or {}) do
         if rawget(sn.tbl, sn.key) == true then sn.tbl[sn.key] = nil end
      end
   end
   _owned = {}
   _live_install = false
   _s = AI2.new_stats(); AI2.stats = _s
   for k in pairs(_live) do _live[k] = nil end
   for k in pairs(_group_cache) do _group_cache[k] = nil end
   for k in pairs(_thinking) do _thinking[k] = nil end
   for k in pairs(_tstart) do _tstart[k] = nil end
   -- the readiness observer is released only while it is still ours
   -- (reported apart from the 12 slots: ledger.observer = released|left|none)
   ledger.observer = 'none'
   if _observer_owner and _observer_fn then
      if rawget(_observer_owner, 'think_observer') == _observer_fn then _observer_owner.think_observer = nil; ledger.observer = 'released'
      else ledger.observer = 'left' end
   end
   _observer_fn, _observer_owner = nil, nil
   _ready_source = 'none'
   return ledger
end
function AI2.ready_source() return _ready_source end

function AI2.is_live() return _live_install end
function AI2.live_generation() return _gen_live end

pcall(function()
   require('lib.txn_registry').add{
      name = 'ai2_shadow',
      body = function(t) return AI2.txn_body(t) end,
      faults = { 'after_sentinel', 'after_feeder', 'after_action', 'after_pf' },
      is_stock = function() return rawget(radiant.mods.require(ACTION_PATH), '_sperf_ai2') == nil and not _live_install end,
      is_installed = function() return rawget(radiant.mods.require(ACTION_PATH), '_sperf_ai2') == true and _live_install end,
   }
end)

local function report(tag)
   for _, line in ipairs(AI2.report(_s, tag)) do log:always('%s', line) end
end

-- Handle factories, armed one by one under pcall (G-776 §3). opts.handles
-- overrides them for the offline cell.
local function _default_handle_factories()
   return {
      function() return radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function() report('FINAL') end) end,
      function() return radiant.set_realtime_interval('aoc ai2 shadow summary', 60000, function() report('SUMMARY') end) end,
      function() return radiant.events.listen(radiant, 'radiant:shut_down', function()
         local ledger = AI2.teardown()
         log:always('AI2SHADOW TEARDOWN restored=%d left=%d handles=%d', ledger.restored, ledger.left, ledger.handles)
      end) end,
   }
end

-- Arms the observer: one transaction, then every handle into the ledger
-- under pcall; a failing handle destroys what was created and tears the
-- committed install back to stock, so nothing is ever half-armed.
function AI2.arm(opts)
   opts = opts or {}
   if _live_install then return false, 'already live' end
   local TXN = require 'lib.txn_install'
   local ok, err = TXN.run('ai2_shadow', function(t) AI2.txn_body(t, opts) end)
   if not ok then
      return false, tostring(err)
   end
   local factories = opts.handles or _default_handle_factories()
   for i, mkh in ipairs(factories) do
      local okh, h = pcall(mkh)
      -- A handle must be destroyable, else it can never be owned (G-777 §1).
      local usable = okh and h ~= nil and (type(h) == 'table' or type(h) == 'userdata') and type(h.destroy) == 'function'
      if usable then
         _handles[#_handles + 1] = h
      else
         local why = okh and (h == nil and 'nil handle' or 'handle without destroy') or tostring(h)
         local ledger = AI2.teardown()
         return false, string.format('handle %d failed (%s); install torn down: restored=%d left=%d handles=%d', i, why, ledger.restored, ledger.left, ledger.handles)
      end
   end
   return true
end

function AI2.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('ai2_shadow', false) ~= true then
      return
   end
   local ok, err = AI2.arm()
   if not ok then
      log:always('AI2SHADOW SKIPPED (unsupported shape, fail-open by design: %s)', tostring(err))
      return
   end
   log:always('AI2SHADOW INSTALLED (observer only, transactional gen=%d: feeds, frames, thinks, leases, runs, stops, gaps, pathfinders per task group)', _gen_live)
   -- the readiness source is a boot-visible fact: a window without it has
   -- no ready/unready/rejected axis and must not be judged as one
   log:always('AI2SHADOW OBSERVER ready_source=%s', _ready_source)
end

return AI2
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fc0ea599
