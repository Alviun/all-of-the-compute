--[[
   V-784 recovery cell (route aoc:drive_v784 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). A positive recovery check for the retry policy (patches/v784_reachbackoff.lua): a terrain change makes
   a target that the native A* gave up on reachable, and the worker must still actually pick it up.

   The carrier is the Ottoman mechanism, not a sealed room (a sealed room is topology-disconnected, so stock
   wait_until_reachable never starts a search): a log at the dead end of a sealed underground serpentine tunnel
   (36 x 30-block segments, one stair entrance), the worker on the surface right above it. Topology is connected, the
   straight-line estimate is small, the only path is ~1200 blocks, so every search ends at the native cost bound
   max(1024, 20 x estimate).

   setup    every precondition before the first mutation: landing location, rock block type, the footprint's lowest
            surface, a standable worker spot. Then: the footprint is filled with rock below the surface, the tunnel and
            its stair entrance are carved, a disposable worker gets the log leased and one real pickup order through
            its unit_control task group (pickup_item_into_backpack, the trappers' declared task -> pickup_item ->
            goto_entity -> wait_until_reachable -> FindPathToEntity)
   state    carrying / log moved (into the backpack it leaves the world), the memo's record for (worker, log), the wait the memo holds for the worker's
            current query, module counter deltas, game and real time
   open     carves a short stair from the worker's surface down to the dead end: a topology change the memo does not
            observe
   cleanup  order cleared, lease released, log and worker destroyed, the carved space refilled with rock
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v784_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local WORKER = 'stonehearth:jobs:worker'
local LOG_URI = 'stonehearth:resources:wood:oak_log'
local SEGMENTS, SEG_LEN, PITCH, DEPTH = 36, 30, 4, 10

local fx = {}

local function _ground(x, z)
   return radiant.terrain.get_point_on_terrain(Point3(x, 0, z))
end

local function _rock_tag()
   local bt = radiant.terrain.get_block_types() or {}
   if bt.rock_layer_1 then return bt.rock_layer_1, 'rock_layer_1' end
   local names = {}
   for name in pairs(bt) do names[#names + 1] = name end
   table.sort(names)
   for _, name in ipairs(names) do
      if radiant.terrain.get_block_kind_from_tag(bt[name]) == 'rock' then return bt[name], name end
   end
   return nil
end

local function _V()
   local V = require 'patches.v784_reachbackoff'
   return V
end
local function _now() return stonehearth.calendar:get_elapsed_time() end

-- a stair 3 wide (z0..z0+2) and 4 tall rising one block per step towards -x from (x0, y0) until it meets the surface
local function _stair(x0, y0, z0, carve)
   local steps = 0
   for k = 0, 80 do
      local x, y = x0 - k, y0 + k
      carve(Cube3(Point3(x, y, z0), Point3(x + 1, y + 4, z0 + 3)))
      steps = steps + 1
      local g = _ground(x - 1, z0 + 1)
      if g and g.y <= y + 1 then break end
   end
   return steps
end

function CELL.setup(arg)
   assert(fx.worker == nil, 'already set up')
   local V = _V()
   -- every precondition before the first mutation
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   assert(o, 'no landing location')
   local tag, tag_name = _rock_tag()
   assert(tag, 'no rock block type')
   local sx, sz = o.x + (tonumber(arg and arg.dx) or 40), o.z - math.floor(SEGMENTS * PITCH / 2)
   local ymin
   for x = sx - 2, sx + SEG_LEN + 2, 2 do
      for z = sz - 2, sz + SEGMENTS * PITCH + 2, 2 do
         local g = _ground(x, z)
         assert(g, 'no ground at ' .. x .. ',' .. z)
         if not ymin or g.y < ymin then ymin = g.y end
      end
   end
   local d = ymin - DEPTH
   local zl = sz + 1 + PITCH * (SEGMENTS - 1)        -- last segment
   local top = _ground(sx + 2, zl + 1)
   assert(top and radiant.terrain.is_standable(top), 'worker spot not standable')
   fx.fill = Cube3(Point3(sx, d - 2, sz), Point3(sx + SEG_LEN + 2, d + 6, sz + SEGMENTS * PITCH + 2), tag)
   -- mutations
   radiant.terrain.add_cube(fx.fill)
   fx.carved = {}
   local function carve(c) radiant.terrain.subtract_cube(c); fx.carved[#fx.carved + 1] = c end
   for i = 0, SEGMENTS - 1 do
      local z = sz + 1 + PITCH * i
      carve(Cube3(Point3(sx + 1, d, z), Point3(sx + 1 + SEG_LEN, d + 4, z + 3)))
      if i < SEGMENTS - 1 then
         local xa = (i % 2 == 0) and (sx + SEG_LEN - 2) or (sx + 1)
         carve(Cube3(Point3(xa, d, z + 3), Point3(xa + 3, d + 4, z + PITCH)))
      end
   end
   local entrance = _stair(sx, d, sz + 1, carve)
   -- the last segment is entered at the high end when SEGMENTS is even; its dead end is at the low end
   fx.item_at = Point3(sx + 2, d, zl + 1)
   fx.open_at = { x = sx, y = d, z = zl }
   fx.carve = carve
   local item = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
   radiant.terrain.place_entity_at_exact_location(item, fx.item_at)
   fx.item = item
   local c = stonehearth.population:get_population('player_1'):create_new_citizen()
   fx.worker = c
   c:add_component('stonehearth:job'):promote_to(WORKER)
   radiant.terrain.place_entity(c, top)
   fx.lease = stonehearth.ai:acquire_ai_lease(item, c)
   fx.c0 = {}
   for k, v in pairs(V.counters) do fx.c0[k] = v end
   fx.task = c:get_component('stonehearth:ai'):get_task_group('stonehearth:task_groups:solo:unit_control')
      :create_task('stonehearth:pickup_item_into_backpack', { item = item })
      :once()
      :start()
   fx.t_setup, fx.r_setup = _now(), radiant.get_realtime()
   local FPRE = radiant.mods.require('stonehearth.ai.actions.find_path_to_reachable_entity')
   return { worker = c:get_id(), item = item:get_id(), depth = top.y - d, entrance_steps = entrance, carved = #fx.carved,
            site = string.format('%d,%d,%d', sx - o.x, d, sz - o.z), rock = tag_name, leased_n = fx.lease and 1 or 0,
            wrapped_n = rawget(FPRE, '_aoc_v784') == true and 1 or 0, game_t = fx.t_setup }
end

function CELL.state()
   local V = _V()
   local c, item = fx.worker, fx.item
   assert(c and c:is_valid() and item and item:is_valid(), 'fixture gone')
   local carrying = radiant.entities.get_carrying(c)
   local wid, iid = c:get_id(), item:get_id()
   local keys, top = V.memo.pair_stats(wid, iid)
   local hold = 0
   pcall(function()
      hold = V.memo.wait_s(V.memo.key(wid, radiant.entities.get_world_grid_location(c), iid, radiant.entities.get_world_grid_location(item)), V.memo.now())
   end)
   local at = radiant.entities.get_world_grid_location(item)
   local moved = at == nil or at.x ~= fx.item_at.x or at.y ~= fx.item_at.y or at.z ~= fx.item_at.z
   local out = { carrying_item_n = (carrying ~= nil and carrying:get_id() == iid) and 1 or 0, moved_n = moved and 1 or 0,
                 memo_keys = keys, memo_top = top, memo_hold_s = hold, game_t = _now(), real_t = radiant.get_realtime() }
   for _, k in ipairs({ 'memo_records', 'memo_fpe', 'memo_fpre', 'memo_fired', 'memo_multi', 'waited', 'stale_fire', 'memo_faults' }) do
      out['d_' .. k] = (V.counters[k] or 0) - (fx.c0[k] or 0)
   end
   return out
end

function CELL.open()
   assert(fx.open_at, 'not set up')
   local before = CELL.state()
   before.open_steps = _stair(fx.open_at.x + 1, fx.open_at.y, fx.open_at.z, fx.carve)
   fx.t_open, fx.r_open = _now(), radiant.get_realtime()
   before.opened_n = 1
   return before
end

function CELL.cleanup()
   local out = { destroyed_n = 0, refilled = 0 }
   pcall(function() if fx.task then fx.task:destroy() end end)
   pcall(function()
      if fx.worker and fx.worker:is_valid() then
         fx.worker:get_component('stonehearth:ai'):get_task_group('stonehearth:task_groups:solo:unit_control'):clear_tasks()
         if fx.item and fx.item:is_valid() then stonehearth.ai:release_ai_lease(fx.item, fx.worker) end
      end
   end)
   for _, key in ipairs({ 'item', 'worker' }) do
      pcall(function()
         local e = fx[key]
         if e and e:is_valid() then
            radiant.entities.destroy_entity(e)
            if not e:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
         end
      end)
   end
   local tag = _rock_tag()
   for _, cube in ipairs(fx.carved or {}) do
      pcall(function()
         radiant.terrain.add_cube(Cube3(cube.min, cube.max, tag))
         out.refilled = out.refilled + 1
      end)
   end
   fx = {}
   log:always('V784CELL cleanup destroyed=%d refilled=%d', out.destroyed_n, out.refilled)
   return out
end

-- admit: the worker-bound admission (patches/v784_admit.lua) through the LIVE RestockDirector._are_reachable of
-- player_1's RESTOCK director, with a real worker and real logs on the ground beside it. A failure record is planted
-- through the module's own VA.record (the A* terminal wrapper books the same entry on a genuine exhaustion); the
-- answers are then read from the live slot: the recorded (worker, item) is refused, and every other case answers as
-- before -- another worker, another item, the item moved, an expired record. With the module off
-- (control) the slot is ACE's/V-206's and the planted record changes nothing (POSITIVE CONTROL for the refusal).
function CELL.admit()
   local VA = require 'patches.v784_admit'
   local out = { ok_n = 1, active_n = rawget(VA, '_sweeper') ~= nil and 1 or 0 }
   local inv = stonehearth.inventory:get_inventory('player_1')
   assert(inv, 'no player_1 inventory')
   local rd = nil
   for _, d in pairs(inv._restock_directors or {}) do if rawget(d, '_director_name') == 'RESTOCK' then rd = d end end
   assert(rd, 'no RESTOCK director')
   local workers = {}
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      if c and c:is_valid() and c:get_component('stonehearth:ai') and radiant.entities.get_world_grid_location(c) then workers[#workers + 1] = c end
      if #workers == 2 then break end
   end
   assert(#workers == 2, 'need two placed citizens')
   local w1, w2 = workers[1], workers[2]
   local p = radiant.entities.get_world_grid_location(w1)
   local function log_at(dx)
      local e = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
      radiant.terrain.place_entity(e, radiant.terrain.get_point_on_terrain(Point3(p.x + dx, p.y, p.z + 1)))
      return e
   end
   local a, b = log_at(1), log_at(2)
   fx.admit_items = { a, b }
   VA._cell_active = true
   local ok, err = pcall(function()
      local now = stonehearth.calendar:get_elapsed_time()
      local function reach(item, who) return rd:_are_reachable(item, who) and 1 or 0 end
      out.base_n = reach(a, w1)
      local skipped0 = VA.counters.skipped
      VA.record(w1:get_id(), a:get_id(), radiant.entities.get_world_grid_location(a), radiant.entities.get_world_grid_location(w1), now)
      out.recorded_n = reach(a, w1)
      out.skip_booked = VA.counters.skipped - skipped0
      out.other_worker_n = reach(a, w2)
      out.other_item_n = reach(b, w1)
      -- the item moves: the record no longer applies
      radiant.terrain.place_entity(a, radiant.terrain.get_point_on_terrain(Point3(p.x + 4, p.y, p.z + 3)))
      out.moved_n = reach(a, w1)
      -- an expired record
      VA.record(w1:get_id(), b:get_id(), radiant.entities.get_world_grid_location(b), radiant.entities.get_world_grid_location(w1), now - VA.TTL_S - 1)
      out.expired_n = reach(b, w1)
   end)
   VA._cell_active = false
   out.err = ok and '' or tostring(err)
   out.ok_n = ok and 1 or 0
   log:always('V784CELL admit active=%d base=%s recorded=%s skip=%s other_worker=%s other_item=%s moved=%s expired=%s err=%s',
      out.active_n, tostring(out.base_n), tostring(out.recorded_n), tostring(out.skip_booked), tostring(out.other_worker_n),
      tostring(out.other_item_n), tostring(out.moved_n), tostring(out.expired_n), out.err)
   return out
end

function CELL.admit_cleanup()
   local n = 0
   for _, e in ipairs(fx.admit_items or {}) do
      if e and e:is_valid() then pcall(radiant.entities.destroy_entity, e); n = n + 1 end
   end
   fx.admit_items = nil
   return { ok_n = 1, destroyed_n = n }
end

-- Dead destination at the deferred start (rule-9 addendum on V-784, players 0.98.7/0.99.3: get_id threw on a dead
-- reference). The live FindPathToReachableEntity with V-784's start: a disposable worker, an oak log as destination,
-- one earlier exhaustion so the start waits; during the wait the destroy listener is dropped (the pre_destroy that
-- never reached it) and the log destroyed. dead_state reads what the wait's end did.
local dx = {}
function CELL.dead(arg)
   assert(dx.inst == nil, 'dead already armed')
   local V = _V()
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   assert(o, 'no landing location')
   local at = radiant.terrain.find_placement_point(o, 4, 12)
   local to = radiant.terrain.find_placement_point(o, 6, 14)
   assert(at and to, 'no placement point')
   local FPRE = radiant.mods.require('stonehearth.ai.actions.find_path_to_reachable_entity')
   assert(rawget(FPRE, '_aoc_v784') == true, 'V-784 not installed on the live class')
   local c = stonehearth.population:get_population('player_1'):create_new_citizen()
   radiant.terrain.place_entity(c, at)
   local item = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
   radiant.terrain.place_entity(item, to)
   dx.worker, dx.item, dx.item_id = c, item, item:get_id()
   dx.d0 = V.counters.dead_destination or 0
   local ai = { CURRENT = { location = radiant.entities.get_world_grid_location(c) }, rejects = {}, outputs = 0 }
   function ai:unprotect_argument() end
   function ai:protect_argument() end
   function ai:reject(msg) self.rejects[#self.rejects + 1] = tostring(msg) end
   function ai:set_think_output() self.outputs = self.outputs + 1 end
   dx.ai = ai
   local inst = FPRE()
   dx.inst = inst
   -- one earlier exhaustion toward this destination, so the next start waits (V784.wait_ms). V-821 keeps the count per
   -- destination and swaps it in at the start (lib/per_dst_backoff.lua swap: the bank's entry for the destination, 0
   -- for a new one), so it is banked there as well as on the instance (runs 20261207_230301/_230741 set only the
   -- instance: the swap loaded 0, the search started at once and ended exhausted when the log was destroyed)
   inst._aoc_v784_exhausted = 1
   rawset(inst, '_aoc_v821_bank', { [item:get_id()] = 1 })
   rawset(inst, '_aoc_v821_n', 1)
   -- V-870's far hold answers a search after an exhaustion at once; held off for this one call so the start waits
   local fh = V.far_hold
   V.far_hold = nil
   local before = {}
   for k, v in pairs(V.counters) do before[k] = v end
   local okS, errS = pcall(function() inst:start_thinking(ai, c, { destination = item }) end)
   V.far_hold = fh
   assert(okS, tostring(errS))
   -- which branch the start took: every counter it moved
   local moved = {}
   for k, v in pairs(V.counters) do
      if type(v) == 'number' and v ~= (before[k] or 0) then moved[#moved + 1] = k .. '+' .. tostring(v - (before[k] or 0)) end
   end
   table.sort(moved)
   dx.moved = table.concat(moved, ',')
   local waiting = inst._wait_timer ~= nil and inst._pathfinder == nil
   -- the pre_destroy that never reached the listener: drop the listener, then destroy the destination
   if inst._destroy_listener then inst._destroy_listener:destroy(); inst._destroy_listener = nil end
   radiant.entities.destroy_entity(item)
   dx.r0 = radiant.get_realtime()
   return { waiting_n = waiting and 1 or 0, exists_n = radiant.entities.exists(item) and 1 or 0, rejects = table.concat(ai.rejects, ' / '),
            moved = dx.moved, exhausted_after = tonumber(inst._aoc_v784_exhausted) or -1,
            wait_ms = V.wait_ms(1, c:get_id()), check_n = V.dead_check() and 1 or 0 }
end

function CELL.dead_state()
   local V = _V()
   local inst, ai = dx.inst, dx.ai
   if not inst then return { armed_n = 0 } end
   return { armed_n = 1, waiting_n = inst._wait_timer ~= nil and 1 or 0, pathfinder_n = inst._pathfinder ~= nil and 1 or 0,
            rejects = table.concat(ai.rejects, ' / '), outputs = ai.outputs,
            dead_destination = (V.counters.dead_destination or 0) - (dx.d0 or 0), seconds = radiant.get_realtime() - (dx.r0 or 0) }
end

function CELL.dead_cleanup()
   if dx.inst then pcall(function() dx.inst:stop_thinking(dx.ai, dx.worker, {}) end) end
   if dx.worker and dx.worker:is_valid() then radiant.entities.destroy_entity(dx.worker) end
   if dx.item and dx.item:is_valid() then radiant.entities.destroy_entity(dx.item) end
   dx = {}
   return { done_n = 1 }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v784_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3f83d23f
