--[[
   Benchmark v3 layer B: the scripted mini-village (server only). Each scenario places a fixed fixture on the flat
   bench3 world (citizens, oak logs, a stockpile, a wooden wall), gives every citizen a fixed command list and is
   measured as `ticks` over a fixed window of game loops at a fixed game speed.

   Determinism:
     - Work is scripted, not chosen. Every citizen gets one custom `stonehearth:top` action at priority 1 (the
       autotest compel shape, autotest_ai_server.lua:31-62) that runs its command list through ai:execute and then
       parks with ai:suspend. Work, free time, idle, conversation and basic needs are lower-priority top-level
       units, so their RNG draws (idle_action, wander, conversation) never steer the work.
     - Movement has no asynchronous pathfinding. Script:run computes every leg's path synchronously with the
       citizen's own sync A* (pathfinder_component get_sync_pathfinder + search_until_travelled, the form
       world_path_astar runs live) and hands it to stonehearth:follow_path; pickups and drops are the stock
       adjacent actions (pickup_item_adjacent, drop_carrying_adjacent). Goals are transient entities whose
       destination and adjacent regions are their own cell (find_path_to_location's form); a pickup paths to the
       item itself; a drop paths to a fixed stand cell beside its stockpile cell. The path is the same on every
       run and its A* runs inside the AI thread, inside the Lua span. Both earlier boots stalled in the async
       chains: goto_location / pickup_item / drop_carrying_at (and the compounds that replaced them) never
       received a solved path, while the component A* probe and fabricate_chunk (find_path_to_reachable_entity)
       did. opts.move='stock' keeps the stock chains for an A/B proof.
     - Citizens are male (one animation set), traitless, without item preferences, worker job, mind/body/spirit
       fixed and the effective `speed` pinned by a min=max modifier: base_human.json derives speed from body and
       the private random_range speed_adjustment, which set_attribute refuses.
     - Each citizen owns its items, drop cells, park cell and building; nothing is contended, so the order in which
       the engine resumes AI threads inside one loop cannot change the outcome.
     - The builder works alone. The wall's whole cost is banked in one step when the building reaches BUILDING
       (ACE banking; the stock material-conservation roll is unused).
   Window: at the end of loop `window` the scenario sets game speed 0 (a paused server runs no gameloop), so the
   core sums exactly `window` loop spans. Command lists finish well inside the window and the citizens stay parked
   afterwards; poll fails the run when work is unfinished at the window end or when more than MAX_OVERSHOOT loops
   ran after the pause request. The fingerprint is the complete end state (citizen cells, item cells and stock
   state, wall blocks, command and abort counts); loop timings are diagnostics only.
   Rows: BENCH3 MV SETUP / END / CLEAN. END carries done_loop (calibration of `window`), the span probes, a
   topology probe (are_connected from citizen 1 to its first target at setup, loop 5, loop 60 and the end) and a
   compact per-citizen AI diagnostic; BENCH3 MV DIAG rows carry the full diagnostic at loops 5, 60 and the end
   (top frame present and state, run stack, active activities, spin count, status text, script think/run/stop
   counts, command index, executes started/finished, wait condition, loop the current command began).

   Loop time beside the core's spans (BENCH3 MV LOOPTIME, and busy_us / busy_src / wall_us / gap_us on END and in the
   final poll reply). The engine's per-bucket times cannot be differenced over a window: radiant:get_task_manager is
   a UI progress stream of per-publication bucket times (perf_probe.js:90-105, task_manager.js:35-49), a fixed
   ~200-unit epoch per ~300 ms delivery (research/INSTRUMENTKATALOG_2026-08-20.md 1.8), not a cumulative counter.
   Exact readings at the two Lua-visible loop boundaries are taken instead, over exactly the window's loops:
     own span  host clock at our start and end hooks (they run ahead of the core's, so it contains our hooks)
     gap       host clock from each span end to the next span start (native work outside the span plus pacer sleep)
     wall      first span start to the last span end
     engine    _radiant.sim.gameloop_time_remaining() at both boundaries with _radiant.sim.get_game_tick_interval();
               validated in the boot: the engine-clock span must match the host span, and the smallest
               tick - remaining at a span start must be near zero (remaining counts from the loop's wake)
     job list  the mv_walk A* probe callback is placed between a span end and the next span start
   busy_us = engine pre-span time + own span, published only when the engine clock validated and the job list was
   seen before the span start; otherwise -1 with busy_src naming the reason. No average or estimate stands in.
]]

local Clock = require 'lib.host_clock'
local Point3 = _radiant.csg.Point3
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('bench3'))

local PLAYER = 'player_1'
local SESSION = { player_id = PLAYER }
local LOG_URI = 'stonehearth:resources:wood:oak_log'
local TRANSIENT = 'stonehearth:object:transient'
local ASTAR_RANGE = 200        -- search_until_travelled bound (world_path_astar uses the same)
local WORKER = 'stonehearth:jobs:worker'
local WALL_BRUSH = 'stonehearth:build:brushes:wall:wooden_wall'
local BANK_URI = { ['wood resource'] = LOG_URI }
local SPEED = 4                -- game speed of every window
local PINNED_SPEED = 90        -- effective `speed` attribute of every citizen
local FIXED_ATTRS = { { 'mind', 3 }, { 'body', 3 }, { 'spirit', 3 } }
local MAX_OVERSHOOT = 2        -- loops tolerated between the pause request and the paused world
local MAX_FAB = 200            -- fabricate_chunk executions per builder
local MAX_BANK_ITEMS = 64
local CLOCK = { hour = 8, minute = 0, second = 0 }   -- time of day at every window start
local REASON = 'aoc bench3 minivillage'

local M = {}
local SCRIPTS = {}             -- citizen entity id -> script state, read by the custom action
M.SCRIPTS = SCRIPTS
M.SPEED, M.PINNED_SPEED, M.MAX_OVERSHOOT, M.LOG_URI, M.WORKER = SPEED, PINNED_SPEED, MAX_OVERSHOOT, LOG_URI, WORKER

---------------------------------------------------------------------------------------------------------------------
-- plans: pure data, identical on every load (xz cells; y comes from the flat terrain at setup)

local function _square(key, x0, z0, side, laps)
   local corners = { { x0 + side, z0 }, { x0 + side, z0 + side }, { x0, z0 + side }, { x0, z0 } }
   local cmds = {}
   for _ = 1, laps do
      for _, c in ipairs(corners) do cmds[#cmds + 1] = { op = 'goto', at = { x = c[1], z = c[2] } } end
   end
   return { key = key, start = { x = x0, z = z0 }, park = { x = x0, z = z0 }, cmds = cmds }
end

-- hauler k carries its own logs one at a time into its own two stockpile columns, then returns to its start cell.
-- Rows fill from sp.z upward, so the stand cell one row above a drop cell is always empty when it is used.
local function _haulers(plan, prefix, xs, start_z, item_zs)
   local sp = plan.stockpile
   for k, cx in ipairs(xs) do
      local key = prefix .. k
      local cmds = {}
      for j, iz in ipairs(item_zs) do
         local ikey = key .. '_' .. j
         plan.items[#plan.items + 1] = { key = ikey, owner = key, at = { x = cx, z = iz } }
         cmds[#cmds + 1] = { op = 'pickup', item = ikey }
         local slot = { x = sp.x + 2 * (k - 1) + (j - 1) % 2, z = sp.z + math.floor((j - 1) / 2) }
         cmds[#cmds + 1] = { op = 'drop', item = ikey, at = slot, stand = { x = slot.x, z = slot.z + 1 } }
      end
      cmds[#cmds + 1] = { op = 'goto', at = { x = cx, z = start_z } }
      plan.citizens[#plan.citizens + 1] = { key = key, start = { x = cx, z = start_z }, park = { x = cx, z = start_z },
                                            cmds = cmds }
   end
end

local function _builder(plan, key, start, park)
   plan.citizens[#plan.citizens + 1] = { key = key, start = start, park = park,
      cmds = { { op = 'wait', cond = 'banked' }, { op = 'build' }, { op = 'goto', at = park } } }
end

local PLANS = {}
M.PLANS = PLANS
M.ORDER = { 'mv_walk', 'mv_haul', 'mv_build', 'mv_mixed' }

-- four walkers, two laps each around their own 12-block square: pathfinding and movement only
function PLANS.mv_walk()
   local p = { name = 'mv_walk', window = 110, citizens = {}, items = {} }
   local bases = { { -48, -48 }, { 36, -48 }, { -48, 36 }, { 36, 36 } }
   for k, b in ipairs(bases) do p.citizens[k] = _square('w' .. k, b[1], b[2], 12, 2) end
   -- one A* search from a fixed cell to an unowned marker log: shows whether its solved callback runs inside a span
   p.probe = { from = { x = -46, z = -46 }, to = { x = -42, z = -42 } }
   return p
end

-- four haulers, five logs each, into their own columns of one 8x4 stockpile
function PLANS.mv_haul()
   local p = { name = 'mv_haul', window = 190, citizens = {}, items = {}, stockpile = { x = -4, z = -24, w = 8, d = 4 } }
   _haulers(p, 'h', { -6, -2, 2, 6 }, -19, { -16, -15, -14, -13, -12 })
   return p
end

-- one builder, one wooden wall 9 long and 2 high (18 blocks)
function PLANS.mv_build()
   local p = { name = 'mv_build', window = 90, citizens = {}, items = {},
               wall = { x1 = -12, x2 = -4, z = 24, height = 2 } }
   _builder(p, 'b1', { x = -8, z = 27 }, { x = -14, z = 27 })
   return p
end

-- two haulers (four logs each), one builder (7x2 wall) and one walker, each in its own area
function PLANS.mv_mixed()
   local p = { name = 'mv_mixed', window = 160, citizens = {}, items = {},
               stockpile = { x = 24, z = -8, w = 4, d = 4 }, wall = { x1 = 24, x2 = 30, z = 12, height = 2 } }
   _haulers(p, 'm', { 22, 30 }, -11, { -14, -15, -16, -17 })
   _builder(p, 'mb', { x = 27, z = 15 }, { x = 32, z = 15 })
   p.citizens[#p.citizens + 1] = _square('mw', 36, 24, 10, 2)
   return p
end

-- every planned xz cell (for the flat-terrain precondition)
function M.points(plan)
   local pts = {}
   local function add(p) pts[#pts + 1] = p end
   for _, c in ipairs(plan.citizens) do
      add(c.start); add(c.park)
      for _, cmd in ipairs(c.cmds) do
         if cmd.at then add(cmd.at) end
         if cmd.stand then add(cmd.stand) end
      end
   end
   for _, it in ipairs(plan.items) do add(it.at) end
   local s = plan.stockpile
   if s then add({ x = s.x, z = s.z }); add({ x = s.x + s.w - 1, z = s.z + s.d - 1 }) end
   local w = plan.wall
   if w then add({ x = w.x1, z = w.z }); add({ x = w.x2, z = w.z }) end
   if plan.probe then add(plan.probe.from); add(plan.probe.to) end
   return pts
end

---------------------------------------------------------------------------------------------------------------------
-- the custom action: one per citizen, keyed by the shared class

local Script = radiant.class()
Script.name = 'aoc bench3 minivillage script'
Script.does = 'stonehearth:top'
Script.args = {}
Script.priority = 1

function Script:start_thinking(ai, entity, args)
   local s = SCRIPTS[entity:get_id()]
   if s then s.thinks = s.thinks + 1 end
   ai:set_think_output()
end

-- Resumable: a restart after an abort continues at the current command (s.i) and is counted in s.runs.
function Script:run(ai, entity, args)
   local s = SCRIPTS[entity:get_id()]
   if not s then
      M.no_script = (M.no_script or 0) + 1
      ai:suspend(REASON .. ': no script')
      return
   end
   s.runs = s.runs + 1
   while s.i <= #s.cmds do
      s.ex = s.ex + 1
      s.cur_loop = s.st.loops
      M.exec(ai, s, s.cmds[s.i])
      s.xd = s.xd + 1
      s.done_at[s.i] = s.st.loops
      M.note_ai(s.st)
      s.i = s.i + 1
   end
   if not s.finished then
      s.finished = true
      s.finished_loop = s.st.loops
   end
   ai:suspend(REASON .. ': parked')
end

function Script:stop(ai, entity, args)
   local s = SCRIPTS[entity:get_id()]
   if s then
      s.stops = s.stops + 1
      s.waiting = nil
   end
end
M.Script = Script

-- One synchronous A* from `from` to `dest` with the citizen's own sync pathfinder (pathfinder_component.lua:99-106,
-- the world_path_astar form). Never throws; nil when no path lies within ASTAR_RANGE.
function M.sync_path(s, from, dest)
   local st = s.st
   if st.open then st.probe.sp_in = st.probe.sp_in + 1 else st.probe.sp_out = st.probe.sp_out + 1 end
   local ok, path = pcall(function()
      local pf = s.finder:get_sync_pathfinder()
      pf:set_source(from)
      pf:add_destination(dest)
      pf:start()
      local p = pf:search_until_travelled(ASTAR_RANGE)
      pf:stop()
      pf:reset()
      return p
   end)
   if not ok then
      s.path_err = tostring(path)
      return nil
   end
   return path
end

function M.note_path(s, path)
   pcall(function()
      s.legs = s.legs + 1
      s.pts = s.pts + #path:get_points()
      s.dist = s.dist + path:get_distance()
      local f = path:get_finish_point()
      s.fin = string.format('%d,%d', f.x, f.z)
   end)
end

-- Walk to `dest` (a goal entity or the item itself) along a synchronously computed path. A missing path parks the
-- citizen for good: poll then reports it unfinished with pf>0.
function M.walk(ai, s, dest)
   local from = radiant.entities.get_world_grid_location(s.e)
   local path = from and M.sync_path(s, from, dest)
   if not path then
      s.path_fail = s.path_fail + 1
      ai:suspend(REASON .. ': no path')
      return false
   end
   M.note_path(s, path)
   ai:execute('stonehearth:follow_path', { path = path, stop_distance = 0 })
   return true
end

-- Runs inside the citizen's AI thread: only ai:execute/ai:suspend may yield or abort; nothing else may throw.
function M.exec(ai, s, c)
   local stock = s.st.move == 'stock'
   if c.op == 'goto' then
      if stock then ai:execute('stonehearth:goto_location', { location = c.p, reason = REASON })
      else M.walk(ai, s, c.goal) end
   elseif c.op == 'pickup' then
      if stock then ai:execute('stonehearth:pickup_item', { item = c.item })
      elseif M.walk(ai, s, c.item) then ai:execute('stonehearth:pickup_item_adjacent', { item = c.item }) end
   elseif c.op == 'drop' then
      if stock then ai:execute('stonehearth:drop_carrying_at', { location = c.p })
      elseif M.walk(ai, s, c.goal) then ai:execute('stonehearth:drop_carrying_adjacent', { location = c.p }) end
   elseif c.op == 'wait' then
      s.waiting = { ai = ai, cond = c.cond }
      ai:suspend(REASON .. ': wait ' .. tostring(c.cond))
   elseif c.op == 'build' then
      while s.fab < MAX_FAB and M.remaining_blocks(s.st) > 0 do
         ai:execute('stonehearth:fabricate_chunk', {})
         s.fab = s.fab + 1
      end
   end
end

function M.note_ai(st)
   if st.open then st.probe.ai_in = st.probe.ai_in + 1 else st.probe.ai_out = st.probe.ai_out + 1 end
end

---------------------------------------------------------------------------------------------------------------------
-- diagnostics (read-only; every native read is protected)

local DIAG_AT = { [5] = true, [60] = true }

local function _short(v)
   local s = tostring(v):gsub('aoc:bench3:', 'mv:')
   s = s:gsub('stonehearth:', 'sh:')
   return s
end

-- topology.are_connected from citizen 1 to its first target (the A* probe marker or its first item): 1, 0, -1 none, -2 error
function M.topo(st)
   local c = st.cits[1]
   local target = st.probe_item
   if not target and c and c.script then
      for _, cmd in ipairs(c.script.cmds) do
         if cmd.item then target = cmd.item; break end
      end
   end
   if not (c and target) then return -1 end
   local ok, r = pcall(function() return _radiant.sim.topology.are_connected(c.e, target) end)
   if not ok then return -2 end
   return r and 1 or 0
end

-- Where the citizen's AI stands (ai_component.lua: _execution_frame :652-655, run stack :121-124, active activities
-- :109-117, spin_count :536, status text :220) plus the script's own counters.
function M.diag_cit(c)
   local s = c.script or {}
   local fr, fs, rs, aa, sp, tx = 0, '-', '-', '-', '-', '-'
   local e = c.e
   local aic = e and e:is_valid() and e:get_component('stonehearth:ai')
   if aic then
      pcall(function()
         local f = aic._execution_frame
         if f then fr = 1; fs = tostring(f:get_state()) end
      end)
      pcall(function()
         local stack, parts = aic._run_stack, {}
         for i = 0, math.min(stack:get_size(), 10) - 1 do parts[#parts + 1] = _short(stack:get(i):get_activity()) end
         rs = (#parts > 0) and table.concat(parts, '>') or 'empty'
      end)
      pcall(function()
         local keys = {}
         for k in pairs(aic:get_active_activities()) do keys[#keys + 1] = _short(k) end
         table.sort(keys)
         aa = (#keys > 0) and table.concat(keys, ','):sub(1, 240) or 'none'
      end)
      pcall(function() sp = tostring(aic._sv.spin_count) end)
      pcall(function()
         local k = aic:get_status_text_key()
         tx = (k and k ~= '') and _short(k) or 'none'
      end)
   end
   local cur = s.cmds and s.cmds[s.i]
   return string.format('%s|fr=%d|fs=%s|th=%d|ru=%d|so=%d|i=%d|op=%s|ex=%d/%d|wt=%s|cl=%d|lg=%d|pp=%d|pd=%.2f|pf=%d|fin=%s|sp=%s|tx=%s|rs=%s|aa=%s',
      tostring(c.key), fr, fs, s.thinks or -1, s.runs or -1, s.stops or -1, s.i or -1, cur and cur.op or '-',
      s.ex or -1, s.xd or -1, s.waiting and tostring(s.waiting.cond) or '-', s.cur_loop or -1, s.legs or 0, s.pts or 0,
      s.dist or 0, s.path_fail or 0, tostring(s.fin or '-'), sp, tx, rs, aa)
end

-- Counters of the AOC patches on the async pathfinding seam, read only when those modules are already loaded:
-- V452 (FindPathToEntity terminal guard: starts and dropped terminals) and V187 (native A* adds). Per window they
-- show whether async A* was used and whether its solved paths were dropped.
local EXT = {
   { mod = 'patches.v452_fix', keys = { 'starts', 'stale_success', 'stopped_success', 'stale_exhausted', 'stopped_exhausted', 'dual_terminal' } },
   { mod = 'patches.v187_astar', keys = { 'native_adds', 'ordinary_joins' } },
}

function M.ext_counters()
   local out = {}
   for i, x in ipairs(EXT) do
      local m = rawget(package.loaded, x.mod)
      local c = type(m) == 'table' and m.counters
      if type(c) == 'table' then
         local v = {}
         for j, k in ipairs(x.keys) do v[j] = tonumber(c[k]) or 0 end
         out[i] = v
      end
   end
   return out
end

-- deltas since setup as 'a/b/c', '-' when the module is not loaded
function M.ext_deltas(st)
   local now, out = M.ext_counters(), {}
   for i = 1, #EXT do
      local a, b = st.ext0 and st.ext0[i], now[i]
      if a and b then
         local d = {}
         for j = 1, #b do d[j] = tostring(b[j] - (a[j] or 0)) end
         out[i] = table.concat(d, '/')
      else
         out[i] = '-'
      end
   end
   return out[1], out[2]
end

function M.diag_all(st)
   local out = {}
   for i, c in ipairs(st.cits) do out[i] = M.diag_cit(c) end
   return out
end

-- key:thinks/runs:index:op:executes started/finished:top frame state
function M.diag_short(c)
   local s = c.script or {}
   local fs = '-'
   pcall(function()
      local f = c.e:get_component('stonehearth:ai')._execution_frame
      fs = f and tostring(f:get_state()) or 'noframe'
   end)
   local cur = s.cmds and s.cmds[s.i]
   return string.format('%s:%d/%d:%d:%s:%d/%d:%s:pf%d', tostring(c.key), s.thinks or -1, s.runs or -1, s.i or -1,
      cur and cur.op or 'done', s.ex or -1, s.xd or -1, fs, s.path_fail or 0)
end

---------------------------------------------------------------------------------------------------------------------
-- fixture

function M.set_speed(speed)
   local ok, r = pcall(function() return stonehearth.game_speed:set_game_speed(speed, false) end)
   return ok and r ~= false
end

-- Time-of-day alarms (meals, drinks, midnight) then fire at the same loops in every run; interval timers keep
-- counting game ticks (calendar_service.lua:637-650). Diagnostic only when the API is missing.
function M.set_clock()
   local ok = pcall(function() stonehearth.calendar:set_time_unit_test_only({ hour = CLOCK.hour, minute = CLOCK.minute, second = CLOCK.second }) end)
   return ok and 1 or 0
end

function M.verify_flat(plan)
   local y0
   for _, p in ipairs(M.points(plan)) do
      local g = radiant.terrain.get_point_on_terrain(Point3(p.x, 0, p.z))
      assert(g, string.format('no terrain at %d,%d', p.x, p.z))
      if y0 == nil then y0 = g.y end
      assert(g.y == y0, string.format('terrain not flat at %d,%d (y=%s, expected %s)', p.x, p.z, tostring(g.y), tostring(y0)))
   end
   return y0
end

function M.cmd(name, ...)
   local r = {}
   function r:resolve(o) self.result = o end
   function r:reject(o) self.rejected = o end
   stonehearth.building:do_command(SESSION, r, name, ...)
   assert(not r.rejected, name .. ' rejected: ' .. tostring(r.rejected))
   return r.result
end

function M.place_item(st, at, owned)
   local e = radiant.entities.create_entity(LOG_URI, owned and { owner = PLAYER } or nil)
   st.made[#st.made + 1] = e
   radiant.terrain.place_entity(e, Point3(at.x, st.y0, at.z), { facing = 0 })
   if owned then
      local inv = stonehearth.inventory:get_inventory(PLAYER)
      if inv and not inv:contains_item(e) then inv:add_item(e) end
   end
   return e
end

function M.make_stockpile(st, sp)
   local inv = assert(stonehearth.inventory:get_inventory(PLAYER), 'no player_1 inventory')
   local e = assert(inv:create_stockpile(Point3(sp.x, st.y0, sp.z), { x = sp.w, y = sp.d }), 'create_stockpile failed')
   st.made[#st.made + 1] = e
   st.stockpile = e
end

-- Build2's real path (the V-679 fixture form); the planner then runs as a background job inside the window.
function M.make_wall(st, w)
   local BS = stonehearth.building
   local bid = BS:_create_new_building(PLAYER)
   st.wall = { building_id = bid, extra = {}, banked = false, bank_items = 0 }
   local y = st.y0
   local r = M.cmd('add_wall_command', bid, { x = w.x1, y = y, z = w.z }, { x = w.x2, y = y, z = w.z }, w.height, WALL_BRUSH)
   if r and r.building_id and r.building_id ~= bid then
      st.wall.extra[#st.wall.extra + 1] = bid
      st.wall.building_id = r.building_id
   end
   local status = BS:build(st.wall.building_id)
   st.wall.plan_status = status
   assert(status == stonehearth.constants.building.plan_job_status.WORKING, 'build() returned plan_job_status ' .. tostring(status))
end

-- A path goal at one cell: a transient entity whose destination and adjacent regions are that cell, as
-- find_path_to_location builds it and world_path_astar uses it live. One shared one-cell region for all goals.
function M.goal(st, at)
   if not st.cell then
      st.cell = _radiant.sim.alloc_region3()
      st.cell:modify(function(cursor) cursor:add_point(Point3(0, 0, 0)) end)
   end
   local g = radiant.entities.create_entity(TRANSIENT, { destination_region = st.cell, adjacent_region = st.cell })
   st.made[#st.made + 1] = g
   radiant.entities.add_child(radiant._root_entity, g, Point3(at.x, st.y0, at.z))
   return g
end

-- Command data for the run: points, items and (sync movement only) the goal entity of every goto and drop stand.
function M.resolve(st, cmds)
   local out = {}
   for i, c in ipairs(cmds) do
      local r = { op = c.op, cond = c.cond }
      if c.at then r.p = Point3(c.at.x, st.y0, c.at.z) end
      if c.item then r.item = assert(st.items[c.item], 'unknown item ' .. tostring(c.item)) end
      if st.move ~= 'stock' then
         if c.op == 'goto' then r.goal = M.goal(st, c.at) end
         if c.op == 'drop' then r.goal = M.goal(st, assert(c.stand, 'drop without a stand cell')) end
      end
      out[i] = r
   end
   return out
end

function M.make_citizen(st, c)
   local pop = stonehearth.population:get_population(PLAYER)
   local e = pop:create_new_citizen(nil, 'male', { suppress_traits = true, suppress_item_preferences = true })
   assert(e, 'create_new_citizen returned nothing')
   st.made[#st.made + 1] = e
   local cit = { e = e, id = e:get_id(), key = c.key }
   st.cits[#st.cits + 1] = cit
   radiant.terrain.place_entity(e, Point3(c.start.x, st.y0, c.start.z), { facing = 0 })
   e:add_component('stonehearth:job'):promote_to(WORKER, { skip_visual_effects = true })
   local attrs = assert(e:get_component('stonehearth:attributes'), 'citizen has no attributes')
   for _, a in ipairs(FIXED_ATTRS) do pcall(attrs.set_attribute, attrs, a[1], a[2]) end
   cit.speed_mod = attrs:modify_attribute('speed', { min = PINNED_SPEED, max = PINNED_SPEED })
   cit.script = { st = st, e = e, key = c.key, cmds = M.resolve(st, c.cmds), i = 1, runs = 0, done_at = {}, fab = 0,
                  thinks = 0, stops = 0, ex = 0, xd = 0, cur_loop = -1,
                  finder = e:add_component('stonehearth:pathfinder'), legs = 0, pts = 0, dist = 0, path_fail = 0, fin = '-' }
   SCRIPTS[cit.id] = cit.script
   e:add_component('stonehearth:ai'):add_custom_action(Script)
end

function M.listen(st)
   local L = st.listeners
   L[#L + 1] = radiant.events.listen(radiant, 'radiant:gameloop:start', function() M.on_start(st) end)
   L[#L + 1] = radiant.events.listen(radiant, 'radiant:gameloop:end', function() M.on_end(st) end)
   L[#L + 1] = radiant.events.listen(radiant, 'radiant:gameloop', function() M.on_lua_loop(st) end)
end

-- Verify every precondition first; mutate only after the flat check passed.
function M.fixture(st)
   local plan = st.plan
   assert(stonehearth.population:get_population(PLAYER), 'no player_1 population')
   st.y0 = M.verify_flat(plan)
   st.speed0 = stonehearth.game_speed:get_game_speed()
   st.clock_set = M.set_clock()
   if plan.stockpile then M.make_stockpile(st, plan.stockpile) end
   for _, it in ipairs(plan.items) do st.items[it.key] = M.place_item(st, it.at, true) end
   if plan.probe then st.probe_item = M.place_item(st, plan.probe.to, false) end
   if plan.wall then M.make_wall(st, plan.wall) end
   for _, c in ipairs(plan.citizens) do M.make_citizen(st, c) end
   st.topo.s = M.topo(st)
   assert(M.set_speed(st.speed), 'game speed ' .. tostring(st.speed) .. ' refused')
   -- registered before the core's span listeners, so these loop hooks run ahead of each span timestamp
   M.listen(st)
   -- every window starts from a collected Lua heap
   collectgarbage('collect')
end

function M.setup(plan, ctx)
   local opts = (ctx and ctx.opts) or {}
   local st = { plan = plan, name = plan.name, made = {}, cits = {}, items = {}, listeners = {},
                window = tonumber(opts.loops) or plan.window, speed = tonumber(opts.speed) or SPEED, loops = 0,
                open = false, move = (opts.move == 'stock') and 'stock' or 'sync', topo = {}, diag = {}, lt = M.lt_new(),
                ext0 = M.ext_counters(),
                probe = { lua_in = 0, lua_out = 0, ai_in = 0, ai_out = 0, astar = 'none', astar_in = -1, astar_loop = -1,
                          sp_in = 0, sp_out = 0 } }
   assert(st.window >= 1 and st.speed > 0, 'window and speed must be positive')
   local ok, err = pcall(M.fixture, st)
   if not ok then
      pcall(M.teardown, st)
      error('setup ' .. plan.name .. ': ' .. tostring(err), 0)
   end
   log:always('BENCH3 MV SETUP name=%s citizens=%d items=%d stockpile=%d wall=%d window=%d speed=%s speed0=%s y0=%s clock=%d move=%s topo=%s',
      st.name, #st.cits, #plan.items, st.stockpile and 1 or 0, st.wall and 1 or 0, st.window, tostring(st.speed),
      tostring(st.speed0), tostring(st.y0), st.clock_set, st.move, tostring(st.topo.s))
   return st
end

-- Never throws: the A* probe is a diagnostic.
function M.start(st, ctx)
   st.started = true
   local pr = st.plan.probe
   if not (pr and st.probe_item and st.cits[1]) then return end
   local ok, err = pcall(function()
      st.probe.astar = 'started'
      st.probe_handle = st.cits[1].e:add_component('stonehearth:pathfinder'):find_path_to_entity(
         Point3(pr.from.x, st.y0, pr.from.z), st.probe_item,
         function() M.on_probe(st, 'solved') end, function() M.on_probe(st, 'exhausted') end)
   end)
   if not ok then
      st.probe.astar = 'unavailable'
      st.probe.astar_err = tostring(err)
   end
end

function M.on_probe(st, what)
   if st.probe.astar ~= 'started' then return end
   M.lt_probe(st)
   st.probe.astar = what
   st.probe.astar_in = st.open and 1 or 0
   st.probe.astar_loop = st.loops
end

---------------------------------------------------------------------------------------------------------------------
-- building

function M.building_comp(st)
   local e = stonehearth.building:get_building(st.wall.building_id)
   return e and e:get_component('stonehearth:build2:building')
end

function M.blocks(st)
   local bc = M.building_comp(st)
   if not bc then return -1, -1 end
   local built, desired = 0, 0
   for _, s in pairs(bc:get_all_structures()) do
      local sc = s and s:is_valid() and s:get_component('stonehearth:build2:structure')
      if sc then
         built = built + sc:get_current_color_region():get_area()
         desired = desired + sc:get_desired_color_region():get_area()
      end
   end
   return built, desired
end

function M.remaining_blocks(st)
   local ok, built, desired = pcall(M.blocks, st)
   if not ok then
      if st.err == nil then st.err = 'blocks: ' .. tostring(built) end
      return -1
   end
   if built < 0 or desired <= 0 then return -1 end
   return desired - built
end

-- Bank the whole remaining cost at once when the building starts (ACE AceBuilding:try_bank_resource).
function M.try_bank(st)
   local bc = M.building_comp(st)
   if not bc or bc:get_building_status() ~= stonehearth.constants.building.building_status.BUILDING then return end
   assert(type(bc.try_bank_resource) == 'function', 'building has no try_bank_resource (ACE banking missing)')
   local mats = {}
   for m, n in pairs(bc:get_remaining_resource_cost() or {}) do
      if type(n) == 'number' and n > 0 then mats[#mats + 1] = m end
   end
   table.sort(mats)
   for _, m in ipairs(mats) do
      local uri = assert(BANK_URI[m], 'no bank item for material ' .. tostring(m))
      while ((bc:get_remaining_resource_cost() or {})[m] or 0) > 0 do
         assert(st.wall.bank_items < MAX_BANK_ITEMS, 'banking did not converge for ' .. m)
         local item = radiant.entities.create_entity(uri)
         local ok, banked = pcall(bc.try_bank_resource, bc, item, m)
         radiant.entities.destroy_entity(item)
         assert(ok and banked, 'try_bank_resource refused ' .. m .. ': ' .. tostring(banked))
         st.wall.bank_items = st.wall.bank_items + 1
      end
   end
   st.wall.banked = true
   st.wall.banked_loop = st.loops
end

---------------------------------------------------------------------------------------------------------------------
-- loop time: exact readings at the two Lua-visible loop boundaries, window loops only (see the header)

local function _int(x) return math.floor(x + 0.5) end

local function _engine_remaining()
   local ok, v = pcall(function() return _radiant.sim.gameloop_time_remaining() end)
   if ok and type(v) == 'number' and v == v then return v end
   return nil
end

local function _engine_tick()
   local ok, v = pcall(function() return _radiant.sim.get_game_tick_interval() end)
   if ok and type(v) == 'number' and v == v and v > 0 then return v end
   return nil
end

function M.lt_new()
   return { n = 0, span = 0, gap = 0, wall = -1, first = nil, cur = nil, last_end = nil, clock_bad = false,
            tick = _engine_tick(), rem_n = 0, rem_s = nil, rs_sum = 0, re_sum = 0, pre_min = nil, pre_max = nil }
end

-- after our hooks, as close as possible to the core's own start stamp
function M.lt_start(st)
   local lt = st.lt
   local now = Clock.now_us()
   if not now then lt.clock_bad = true return end
   if lt.first == nil then lt.first = now end
   if lt.last_end then lt.gap = lt.gap + (now - lt.last_end) end
   if lt.cb and not lt.cb.in_span and lt.cb.before_start == nil then lt.cb.before_start = now - lt.cb.t end
   lt.cur = now
   lt.rem_s = _engine_remaining()
end

function M.lt_end(st)
   local lt = st.lt
   local now = Clock.now_us()
   local rem = _engine_remaining()
   if not (now and lt.cur) then
      if not now then lt.clock_bad = true end
      lt.cur, lt.rem_s = nil, nil
      return
   end
   lt.span = lt.span + (now - lt.cur)
   lt.n = lt.n + 1
   lt.last_end = now
   lt.wall = now - lt.first
   if rem and lt.rem_s and lt.tick then
      if rem ~= math.floor(rem) or lt.rem_s ~= math.floor(lt.rem_s) then lt.rem_frac = true end
      lt.rem_n = lt.rem_n + 1
      lt.rs_sum = lt.rs_sum + lt.rem_s
      lt.re_sum = lt.re_sum + rem
      local pre = lt.tick - lt.rem_s
      if lt.pre_min == nil or pre < lt.pre_min then lt.pre_min = pre end
      if lt.pre_max == nil or pre > lt.pre_max then lt.pre_max = pre end
   end
   lt.cur, lt.rem_s = nil, nil
end

-- The probe's solved callback runs inside the native job list: stamp it between a span end and the next span start.
function M.lt_probe(st)
   local lt = st.lt
   local now = Clock.now_us()
   if not now then return end
   lt.cb = { t = now, in_span = st.open, after_end = (not st.open and lt.last_end) and (now - lt.last_end) or nil }
end

-- The pacer sleep (most of the 50 ms slot in this world) separates post-span work from pre-span work.
function M.lt_jobpos(lt)
   local cb = lt.cb
   if not cb then return nil end
   if cb.in_span then return 'in_span' end
   if not (cb.after_end and cb.before_start) then return nil end
   return (cb.before_start < cb.after_end) and 'before_start' or 'after_end'
end

function M.loop_metrics(st)
   local lt = st.lt
   local m = { n = lt.n, own_span_us = _int(lt.span), gap_us = _int(lt.gap), wall_us = _int(lt.wall), tick = lt.tick or -1,
               rem_n = lt.rem_n, eng_span_us = -1, eng_pre_us = -1, pre_min_us = -1, pre_max_us = -1, eng_ok = 0,
               jobpos = M.jobpos or 'unknown', busy_us = -1, busy_src = '' }
   if lt.clock_bad or lt.n == 0 then m.busy_src = 'host_clock' return m end
   -- engine clock unit from the tick interval's magnitude: seconds, milliseconds or microseconds
   local scale = lt.tick and ((lt.tick < 1 and 1000000) or (lt.tick < 1000 and 1000) or 1) or nil
   if not scale or lt.rem_n == 0 then m.busy_src = 'engine_clock_unavailable' return m end
   m.eng_span_us = _int(scale * (lt.rs_sum - lt.re_sum))
   m.eng_pre_us = _int(scale * (lt.tick * lt.rem_n - lt.rs_sum))
   m.pre_min_us, m.pre_max_us = _int(scale * lt.pre_min), _int(scale * lt.pre_max)
   if lt.rem_n ~= lt.n then
      m.busy_src = 'engine_clock_partial'
   elseif not lt.rem_frac and scale >= 1000 then
      -- whole engine-clock units only (boot cells_fix_20261005_164108: 1 ms steps against ~0.3 ms spans)
      m.busy_src = 'engine_clock_coarse'
   elseif math.abs(m.eng_span_us - lt.span) > 0.1 * lt.span + 50 * lt.n then
      m.busy_src = 'engine_span_mismatch'
   elseif m.pre_min_us < -100 or m.pre_min_us > 1000 then
      m.busy_src = 'engine_reference_offset'
   else
      m.eng_ok = 1
      if m.jobpos == 'before_start' then
         m.busy_us = m.eng_pre_us + m.own_span_us
         m.busy_src = 'engine_pre+span'
      else
         m.busy_src = 'joblist_' .. m.jobpos
      end
   end
   return m
end

function M.result(st)
   local m = st.lm or M.loop_metrics(st)
   return { busy_us = m.busy_us, busy_src = m.busy_src, wall_us = m.wall_us, gap_us = m.gap_us, own_span_us = m.own_span_us }
end

---------------------------------------------------------------------------------------------------------------------
-- per-loop hooks (never throw: a failure is stored and raised by poll)

function M.cond(st, cond)
   if cond == 'banked' then return st.wall ~= nil and st.wall.banked == true end
   return false
end

function M.loop_hooks(st)
   if st.wall and not st.wall.banked then M.try_bank(st) end
   for _, c in ipairs(st.cits) do
      local s = c.script
      local w = s and s.waiting
      if w and M.cond(st, w.cond) then
         s.waiting = nil
         w.ai:resume(REASON .. ': ' .. tostring(w.cond))
      end
   end
   if st.probe_handle and st.probe.astar ~= 'started' then
      local h = st.probe_handle
      st.probe_handle = nil
      h:destroy()
   end
end

-- the state at the end of loop N, read at the start of loop N+1 (ahead of the core's span stamp)
function M.snapshot(st)
   local ok, d = pcall(M.diag_all, st)
   st.diag[st.loops] = ok and d or { 'diag error: ' .. tostring(d) }
   st.topo['l' .. st.loops] = M.topo(st)
end

function M.on_start(st)
   st.open = true
   if st.halt_requested then return end
   if DIAG_AT[st.loops] and not st.diag[st.loops] then M.snapshot(st) end
   local ok, err = pcall(M.loop_hooks, st)
   if not ok and st.err == nil then st.err = 'loop hook: ' .. tostring(err) end
   M.lt_start(st)
end

function M.on_end(st)
   if not st.halt_requested then M.lt_end(st) end
   st.open = false
   st.loops = st.loops + 1
   if st.loops >= st.window and not st.halt_requested then
      st.halt_requested = true
      st.halt_ok = M.set_speed(0)
   end
end

function M.on_lua_loop(st)
   if st.open then st.probe.lua_in = st.probe.lua_in + 1 else st.probe.lua_out = st.probe.lua_out + 1 end
end

---------------------------------------------------------------------------------------------------------------------
-- poll, end state, teardown

function M.unfinished(st)
   local miss = {}
   for _, c in ipairs(st.cits) do
      if not (c.script and c.script.finished) then miss[#miss + 1] = M.diag_short(c) end
   end
   if st.wall then
      local rem = M.remaining_blocks(st)
      if rem ~= 0 then miss[#miss + 1] = 'wall_remaining=' .. tostring(rem) end
   end
   return table.concat(miss, ',')
end

function M.poll(st, ctx, core_loops)
   st.core_loops = core_loops
   if st.err then error(st.err, 0) end
   local done = 0
   for _, c in ipairs(st.cits) do if c.script.finished then done = done + 1 end end
   local info = string.format('loops=%d/%d done=%d/%d', st.loops, st.window, done, #st.cits)
   if st.loops < st.window then return false, info end
   st.overshoot = st.loops - st.window
   if not st.halt_ok then error('game speed 0 refused at the window end', 0) end
   if st.overshoot > MAX_OVERSHOOT then
      error(string.format('%d loops ran after the window end (pause not effective)', st.overshoot), 0)
   end
   local miss = M.unfinished(st)
   if miss ~= '' then error(string.format('work incomplete at loop %d: %s', st.window, miss), 0) end
   return true, info
end

function M.grid(e)
   if not (e and e:is_valid()) then return 'x' end
   local p = radiant.entities.get_world_grid_location(e)
   if not p then return '-' end
   return string.format('%d,%d,%d', p.x, p.y, p.z)
end

function M.stocked(st)
   local set = {}
   local sp = st.stockpile
   local c = sp and sp:is_valid() and sp:get_component('stonehearth:stockpile')
   if c then for id in pairs(c:get_items() or {}) do set[id] = true end end
   return set
end

-- s stocked, b inside the stockpile bounds but not stocked, c carried, g on the ground elsewhere, x gone
function M.item_state(st, e, stocked)
   if not (e and e:is_valid()) then return 'x' end
   if stocked[e:get_id()] then return 's' end
   if radiant.entities.is_carried(e) then return 'c' end
   local p = radiant.entities.get_world_grid_location(e)
   local sp = st.plan.stockpile
   if p and sp and p.x >= sp.x and p.x < sp.x + sp.w and p.z >= sp.z and p.z < sp.z + sp.d then return 'b' end
   return 'g'
end

function M.end_state(st)
   local t = { v = 2, name = st.name, window = st.window, move = st.move, cit = {}, paths = {}, items = {}, aborts = 0,
               cmds = 0, fab = 0 }
   for i, c in ipairs(st.cits) do
      local s = c.script
      local carrying = c.e:is_valid() and radiant.entities.get_carrying(c.e) ~= nil
      t.cit[i] = string.format('%s@%s:%d:%d', c.key, M.grid(c.e), s.finished and 1 or 0, carrying and 1 or 0)
      -- the synchronous paths: legs, points and distance are deterministic for fixed inputs
      t.paths[i] = string.format('%s:%d:%d:%.2f:%d', c.key, s.legs, s.pts, s.dist, s.path_fail)
      t.aborts = t.aborts + math.max(0, s.runs - 1)
      t.cmds = t.cmds + (s.i - 1)
      t.fab = t.fab + s.fab
   end
   local stocked = M.stocked(st)
   for i, it in ipairs(st.plan.items) do
      local e = st.items[it.key]
      t.items[i] = string.format('%s@%s:%s', it.key, M.grid(e), M.item_state(st, e, stocked))
   end
   if st.wall then
      local okB, built, desired = pcall(M.blocks, st)
      local okS, status = pcall(function() local bc = M.building_comp(st); return bc and bc:get_building_status() end)
      t.wall = { built = okB and built or -1, desired = okB and desired or -1,
                 status = (okS and type(status) == 'number') and status or -1, banked = st.wall.bank_items }
   end
   return t
end

function M.done_loop(st)
   local last = 0
   for _, c in ipairs(st.cits) do
      if not c.script.finished then return -1 end
      if c.script.finished_loop > last then last = c.script.finished_loop end
   end
   return last
end

function M.check(st, Core)
   local t = M.end_state(st)
   local fp = Core.fingerprint(t)
   local wall = t.wall and string.format('%d/%d:%d:%d', t.wall.built, t.wall.desired, t.wall.status, t.wall.banked) or '-'
   local pr = st.probe
   st.topo.e = M.topo(st)
   local okD, fin = pcall(M.diag_all, st)
   st.diag['end'] = okD and fin or { 'diag error: ' .. tostring(fin) }
   local short = {}
   for i, c in ipairs(st.cits) do short[i] = M.diag_short(c) end
   local topo = string.format('s:%s,5:%s,60:%s,e:%s', tostring(st.topo.s), tostring(st.topo.l5), tostring(st.topo.l60), tostring(st.topo.e))
   for _, at in ipairs({ 5, 60, 'end' }) do
      for _, line in ipairs(st.diag[at] or {}) do log:always('BENCH3 MV DIAG name=%s at=%s %s', st.name, tostring(at), line) end
   end
   -- the job-list position is an engine property: the first scenario that places it (mv_walk's probe) settles it
   local pos = M.lt_jobpos(st.lt)
   if pos and not M.jobpos then M.jobpos = pos end
   local lm = M.loop_metrics(st)
   st.lm = lm
   local cb = st.lt.cb or {}
   log:always('BENCH3 MV LOOPTIME name=%s n=%d own_span_us=%d gap_us=%d wall_us=%d tick=%s rem_n=%d eng_span_us=%d eng_pre_us=%d pre_min_us=%d pre_max_us=%d eng_ok=%d jobpos=%s cb_in_span=%s cb_after_end_us=%s cb_before_start_us=%s busy_us=%d busy_src=%s',
      st.name, lm.n, lm.own_span_us, lm.gap_us, lm.wall_us, tostring(lm.tick), lm.rem_n, lm.eng_span_us, lm.eng_pre_us,
      lm.pre_min_us, lm.pre_max_us, lm.eng_ok, lm.jobpos, tostring(cb.in_span), tostring(cb.after_end),
      tostring(cb.before_start), lm.busy_us, lm.busy_src)
   local v452, v187 = M.ext_deltas(st)
   log:always('BENCH3 MV END name=%s fp=%s loops=%d core_loops=%s window=%d overshoot=%s done_loop=%d banked_loop=%s cmds=%d aborts=%d fab=%d wall=%s move=%s lua_in=%d lua_out=%d ai_in=%d ai_out=%d sp_in=%d sp_out=%d astar=%s astar_in=%d astar_loop=%d v452=%s v187=%s busy_us=%d busy_src=%s wall_us=%d gap_us=%d topo=%s no_script=%d diag=%s paths=%s cit=%s items=%s',
      st.name, fp, st.loops, tostring(st.core_loops), st.window, tostring(st.overshoot), M.done_loop(st),
      tostring(st.wall and st.wall.banked_loop), t.cmds, t.aborts, t.fab, wall, st.move, pr.lua_in, pr.lua_out, pr.ai_in,
      pr.ai_out, pr.sp_in, pr.sp_out, tostring(pr.astar), pr.astar_in, pr.astar_loop, v452, v187, lm.busy_us, lm.busy_src,
      lm.wall_us, lm.gap_us, topo, M.no_script or 0, table.concat(short, ';'), table.concat(t.paths, ' '),
      table.concat(t.cit, ' '), table.concat(t.items, ' '))
   return fp
end

-- Idempotent and tolerant of a partial setup: citizens first (their AI holds item leases), then items, stockpile and
-- buildings; the game speed goes back to its value before setup. Raises when anything the scenario made survives.
function M.teardown(st)
   for _, h in ipairs(st.listeners or {}) do pcall(function() h:destroy() end) end
   st.listeners = {}
   if st.probe_handle then pcall(function() st.probe_handle:destroy() end) end
   st.probe_handle = nil
   for _, c in ipairs(st.cits or {}) do if c.id then SCRIPTS[c.id] = nil end end
   local made = st.made or {}
   local out = { made = #made, destroyed = 0, already = 0, still = 0, errs = {} }
   for i = #made, 1, -1 do
      local e = made[i]
      if e and e:is_valid() then
         local ok, err = pcall(radiant.entities.destroy_entity, e)
         if not ok then out.errs[#out.errs + 1] = tostring(err) end
         if e:is_valid() then out.still = out.still + 1 else out.destroyed = out.destroyed + 1 end
      else
         out.already = out.already + 1
      end
   end
   if st.wall then
      local ids = { st.wall.building_id }
      for _, id in ipairs(st.wall.extra or {}) do ids[#ids + 1] = id end
      for _, id in ipairs(ids) do
         local ok, err = pcall(function()
            if stonehearth.building:get_building(id) then stonehearth.building:destroy_building(id) end
         end)
         if not ok then out.errs[#out.errs + 1] = tostring(err) end
         local okG, left = pcall(function() return stonehearth.building:get_building(id) end)
         if not okG or left then out.still = out.still + 1 end
      end
   end
   local restored = 1
   if st.speed0 ~= nil then restored = M.set_speed(st.speed0) and 1 or 0 end
   log:always('BENCH3 MV CLEAN name=%s made=%d destroyed=%d already=%d still=%d speed_restored=%d errs=%s',
      tostring(st.name), out.made, out.destroyed, out.already, out.still, restored, table.concat(out.errs, ';'))
   if out.still > 0 then error(string.format('teardown left %d fixture entities', out.still), 0) end
   if restored ~= 1 then error('game speed not restored to ' .. tostring(st.speed0), 0) end
end

---------------------------------------------------------------------------------------------------------------------

return function(Core, vm)
   if vm ~= 'server' then return end
   for _, name in ipairs(M.ORDER) do
      local plan = PLANS[name]()
      Core.register({
         name = name, group = 'minivillage', kind = 'ticks', plan = plan, mv = M,
         setup = function(ctx) return M.setup(plan, ctx) end,
         start = function(st, ctx) M.start(st, ctx) end,
         poll = function(st, ctx, loops) return M.poll(st, ctx, loops) end,
         check = function(st) return M.check(st, Core) end,
         result = function(st) return M.result(st) end,
         teardown = function(st) M.teardown(st) end,
      })
   end
end
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a6e66f58
