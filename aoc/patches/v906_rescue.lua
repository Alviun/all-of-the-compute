--[[
   V-906 a builder stranded on a building gets a ladder down (gate v906_fix, default on after its fix/control cells; kill
   switch mods.aoc.v906_fix=false; SP only via lib.mp_gate; no teleport).

   Defect (2026-10-30 build world, batch ace_asc_t1_a, CR-158). Mid-build, builders reach a wall top or a window gap two or
   three blocks up through scaffolding or a ladder; when that support moves, shrinks or goes, they have no way down and
   stand idle for 0.5 to 13 game hours (stock and AOC alike). Stock's physical unstick (physics_service.lua:129-212) only
   helps one stuck inside a solid block.

   Fix. Every 30 game minutes the citizens of each player town are checked for a path to the town's landing point. One
   that has none in TICKS checks in a row (awake, not incapacitated, and not in a tick where most of the town has none,
   which is the topology being rebuilt) gets a ladder through stock's own ladder request
   (stonehearth.build:request_ladder_to, the call Build2's reachability node and scaffolding make): its top is the free cell
   next to the citizen at the citizen's height, its base the terrain below that cell, which must be connected to the
   landing point. Once the citizen has a path again, or after MAX_TICKS, the request is released and the ladder goes to
   stock's teardown mode. Requests carry the category 'aoc_v906'; after a load (this module keeps no saved state) every
   handle of that category is released at once.

   Workers (V-912). Stock builds and tears down a ladder only through a stonehearth:build_ladder / teardown_ladder task
   whose args.category equals the builder's (build_ladder_action.lua:14-37, teardown_ladder_action.lua:12-35). The
   town's requested ladder tasks carry no args, i.e. category 'building' (town.lua:1283-1321), and the common tasks
   group only 'common', so a ladder of this category was never built. While any builder of this category exists for a
   player, this module keeps one build_ladder and one teardown_ladder task with { category = 'aoc_v906' } in that
   town's build task group (the group and declared priorities of Build2's own ladders); they go once none is left.
   A rescue counts only when the ladder had rungs when the citizen got its path back; a path found before that counts
   as recovered. A built ladder makes its top reachable, so others may climb it; it is released only once no citizen
   of the town stands at or above its top within one cell (at most until MAX_TICKS), else its teardown, which works
   from the bottom, strands them there (pillar cell 2026-10-31: four strandings in a row without this hold).
   CR-838 (rule 9, under v906_fix; control bit mods.aoc.v906_move=false): a ladder only goes down from the citizen's own
   height, so one walled in on its own floor (a doorless room, a pocket closed by a window) is stranded for good
   (Stonehearth Expanded's report; cell walledin, cells_fix_20261210_204816: 32 checks, no ladder spot). The last resort,
   as stock's own unstick does for one inside a block (physics_service.lua:284-335): after MOVE_TICKS checks in a row
   without a ladder spot, or once a ladder did not help in MAX_TICKS, the citizen is moved to the nearest standable
   point that has a path to the landing point (same level first), searched in rings up to MOVE_R blocks out.
   Searching (2026-12-28, rule 9, under v906_fix): a search that found nothing took 140-260 ms in one turn, every half
   game hour while the citizen stood there (New Sumter: four stops after every load). A ladder cell is now tried once per
   search instead of up to four times, and the check itself only looks right beside the citizen; every further ring
   takes a game loop of its own. A citizen that has moved in between is searched for anew at the next check. Most of the
   time went to the game's require, asked anew for every cell; it is asked once now.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local V906 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v906'))
local _installed = false
local _active = false
local _c = { ticks = 0, glitch_ticks = 0, stranded = 0, requested = 0, no_spot = 0, rescued = 0, recovered = 0, held = 0,
             expired = 0, released = 0, load_released = 0, tasks_started = 0, tasks_stopped = 0, builders = 0, far = 0,
             err = 0, mp = 0, delivered = 0, moved = 0, no_way_out = 0, moved_delivered = 0, rings = 0, dropped = 0 }
V906.counters = _c
V906._cell_active = false
V906.TICK = '30m'
V906.TICKS = 2
V906.MAX_TICKS = 48
V906.CATEGORY = 'aoc_v906'
V906.FAR = 6
V906.MOVE_TICKS = 4   -- two game hours of checks without a ladder spot
V906.MOVE_R = 16
V906._move = true
V906.DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }

local _state = {}   -- citizen id -> { off = ticks without a path, handle = ladder handle, since = tick }
local _tick_n = 0
local _queue = {}   -- searches with rings left, one ring per game loop: { c, id, st, pos, anchor, player_id, r, tried | why }
local _loop = nil   -- the game loop listener while _queue holds one
local _tasks = {}   -- player id -> { build task, teardown task } for this module's ladder category

-- this module's ladder builders per player id
local function _our_builders()
   local lm = stonehearth.build and stonehearth.build._sv and stonehearth.build._sv.ladder_manager
   local builders = lm and lm._sv and lm._sv.ladder_builders or {}
   local per, n = {}, 0
   for _, b in pairs(builders) do
      local ladder = b and b._sv and b._sv.category == V906.CATEGORY and b._sv.ladder
      local pid = ladder and ladder:is_valid() and radiant.entities.get_player_id(ladder)
      if pid then
         per[pid] = true
         n = n + 1
      end
   end
   return per, n
end

local function _ensure_tasks(player_id)
   if _tasks[player_id] then return end
   local town = stonehearth.town:get_town(player_id)
   if not town then return end
   local group = 'stonehearth:task_groups:build'
   local build = town:create_task_for_group(group, 'stonehearth:build_ladder', { category = V906.CATEGORY }):start()
   local teardown = town:create_task_for_group(group, 'stonehearth:teardown_ladder', { category = V906.CATEGORY }):start()
   _tasks[player_id] = { build, teardown }
   _c.tasks_started = _c.tasks_started + 1
end

local function _drop_tasks(player_id)
   local ts = _tasks[player_id]
   _tasks[player_id] = nil
   for _, t in ipairs(ts or {}) do
      if not pcall(function() t:destroy() end) then _c.err = _c.err + 1 end
   end
   _c.tasks_stopped = _c.tasks_stopped + 1
end

-- tasks exactly for the players that have a builder of this category (built, being built or being torn down)
local function _sync_tasks()
   local per, n = _our_builders()
   _c.builders = n
   for pid in pairs(per) do
      if not pcall(_ensure_tasks, pid) then _c.err = _c.err + 1 end
   end
   for pid in pairs(_tasks) do
      if not per[pid] then _drop_tasks(pid) end
   end
end

-- a citizen of the town (rows of this tick) at or above the ladder's top, within one cell of it
local function _someone_up(h, rows)
   local ok, top = pcall(function() return h:get_climb_to() end)
   if not (ok and top) then return false end
   for _, r in ipairs(rows) do
      local p = r.pos
      if p.y >= top.y and math.abs(p.x - top.x) <= 1 and math.abs(p.z - top.z) <= 1 then return true end
   end
   return false
end

-- the requested ladder has rungs
local function _has_rungs(h)
   local ok, b = pcall(function() return h:get_builder() end)
   if not (ok and b and b.vpr_is_empty and b:get_ladder() and b:get_ladder():is_valid()) then return false end
   local ok2, empty = pcall(function() return b:vpr_is_empty() end)
   return ok2 and empty == false
end

local function _anchor(town)
   local p = town and town.get_landing_location and town:get_landing_location()
   if not p then return nil end
   return Region3(Cube3(Point3(p.x - 3, p.y, p.z - 3), Point3(p.x + 4, p.y + 1, p.z + 4)))
end

local function _connected(pos, anchor)
   return _radiant.sim.topology.are_connected(pos, anchor, 0)
end

local function _structure_at(p)
   for _, e in pairs(radiant.terrain.get_entities_at_point(p) or {}) do
      if e:get_component('stonehearth:build2:structure') then return true end
   end
   return false
end

-- the top cell and facing of a ladder next to pos whose base is connected ground, or nil; tried holds this search's
-- answer per top cell (the base, or false), since every cell of a floor is beside up to four others.
-- The game's require looks for aoc.stonehearth.lib.build_util first, on every call (radiant/lib/env.lua:45-71): about
-- 0.5 ms each time, most of what this search took. So it is asked for once.
local build_util = nil
local function _near(pos, anchor, tried)
   build_util = build_util or require 'stonehearth.lib.build_util'
   for _, d in ipairs(V906.DIRS) do
      local top = Point3(pos.x + d[1], pos.y, pos.z + d[2])
      local row = tried[top.x]
      if not row then row = {}; tried[top.x] = row end
      local base = row[top.z]
      if base == nil then
         base = false
         if not _structure_at(top) and not _physics:is_blocked(top, 0) then
            local b = build_util.get_ladder_base(top, {})
            if b and top.y - b.y >= 1 and _connected(b, anchor) then base = b end
         end
         row[top.z] = base
      end
      if base then return top, Point3(d[1], 0, d[2]), base end
   end
   return nil
end

-- V-1353 (rule 9, under v906_fix; control bit v906_far=false): in the middle of a flat roof none of the four cells takes
-- a ladder (stock's downward scan stops on the roof under each, build_util.lua:1411-1431). Then the nearest cell on the
-- citizen's own level it can walk to (strictly connected, at most FAR blocks out) that has one gives the ladder; the
-- fourth value is that cell, and the ladder is then held until the citizen is down (see _town_tick).
-- Ring 0 is the citizen's own cell.
local function _spot_ring(pos, anchor, r, tried)
   if r == 0 then return _near(pos, anchor, tried) end
   for dz = -r, r do
      for dx = -r, r do
         if math.max(math.abs(dx), math.abs(dz)) == r then
            local c = Point3(pos.x + dx, pos.y, pos.z + dz)
            if _physics:is_standable(c, 0) and _radiant.sim.topology.are_strictly_connected(pos, c, 0) then
               local top, normal, base = _near(c, anchor, tried)
               if top then return top, normal, base, c end
            end
         end
      end
   end
   return nil
end

-- the whole search at once (cells)
function V906.spot(pos, anchor)
   local tried = {}
   for r = 0, V906.FAR do
      local top, normal, base, stand = _spot_ring(pos, anchor, r, tried)
      if top then return top, normal, base, stand end
   end
   return nil
end

-- the citizen stands two or more blocks above the terrain under it
local function _up(pos)
   local ground = radiant.terrain.get_point_on_terrain(Point3(pos.x, 0, pos.z))
   return ground ~= nil and pos.y - ground.y >= 2
end

-- the nearest standable point with a path to the landing point in ring r; the one nearest on the citizen's own level wins
local function _way_ring(c, pos, anchor, r)
   local best, best_d = nil, nil
   for dz = -r, r do
      for dx = -r, r do
         if math.max(math.abs(dx), math.abs(dz)) == r then
            local p = _physics:get_standable_point(c, Point3(pos.x + dx, pos.y, pos.z + dz))
            if p and _connected(p, anchor) then
               local dy = p.y - pos.y
               local d = dx * dx + dz * dz + 4 * dy * dy
               if not best_d or d < best_d then best, best_d = p, d end
            end
         end
      end
   end
   return best
end

-- the whole search at once (cells)
function V906.way_out(c, pos, anchor)
   for r = 1, V906.MOVE_R do
      local p = _way_ring(c, pos, anchor, r)
      if p then return p end
   end
   return nil
end

local function _release(st)
   if st and st.handle then
      local h = st.handle
      st.handle = nil
      local ok = pcall(function() h:destroy() end)
      if ok then _c.released = _c.released + 1 else _c.err = _c.err + 1 end
   end
end

local function _receipt(name, ticks)
   if V906._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V906 DELIVERED #1 %s, stranded on a building, got its path back with the rescue ladder built after %d half hours', tostring(name), ticks)
   end)
end

local _move_out, _ladder_answer

-- one ring of one search; true when the search is over
local function _step(j)
   local st, c = j.st, j.c
   local r = j.r
   j.r = r + 1
   _c.rings = _c.rings + 1
   if j.why then
      local p = _way_ring(c, j.pos, j.anchor, r)
      if not p and r < V906.MOVE_R then return false end
      local mob = p and c:get_component('mob')
      if not mob then
         _c.no_way_out = _c.no_way_out + 1
         return true
      end
      mob:move_to(p)
      _c.moved = _c.moved + 1
      st.nospot = 0
      if not V906._cell_active and _c.moved_delivered == 0 then
         _c.moved_delivered = 1
         pcall(function()
            log:always('V906 DELIVERED #1 %s, walled in with no way down by ladder (%s), was moved out to a place with a path', tostring(radiant.entities.get_custom_name(c)), j.why)
         end)
      end
      return true
   end
   local top, normal, _, stand = _spot_ring(j.pos, j.anchor, r, j.tried)
   if not top and r < V906.FAR then return false end
   _ladder_answer(j, top, normal, stand)
   return true
end

-- the first unfinished search takes its next ring; one whose citizen is gone, moved or has a path again is dropped
local function _search_loop()
   local j = _queue[1]
   if j then
      local pos = _active and not MPGate.latched() and _state[j.id] == j.st and j.c:is_valid() and radiant.entities.get_world_grid_location(j.c)
      local over = true
      if pos and pos.x == j.pos.x and pos.y == j.pos.y and pos.z == j.pos.z then
         local ok, done = pcall(_step, j)
         if ok then over = done else _c.err = _c.err + 1 end
      else
         _c.dropped = _c.dropped + 1
      end
      if over then
         -- the last ring of a ladder search may have put the same citizen's way out at the end of the queue
         table.remove(_queue, 1)
         if j.st.search == j then j.st.search = nil end
      end
   end
   if not _queue[1] and _loop then
      _loop:destroy()
      _loop = nil
   end
end

-- the first ring now, the rest one per game loop
local function _search(j)
   if _step(j) then return end
   j.st.search = j
   _queue[#_queue + 1] = j
   _loop = _loop or radiant.events.listen(radiant, 'radiant:gameloop', _search_loop)
end

function _move_out(j, why)
   if not V906._move then return end
   _search({ c = j.c, id = j.id, st = j.st, pos = j.pos, anchor = j.anchor, player_id = j.player_id, r = 1, why = why })
end

function _ladder_answer(j, top, normal, stand)
   local st = j.st
   local why = 'no place for a ladder'
   if top then
      local h = stonehearth.build:request_ladder_to(j.player_id, top, normal, { category = V906.CATEGORY })
      if h and h.get_climb_to and h:get_climb_to() then
         st.handle, st.since, st.far = h, _tick_n, stand ~= nil
         if stand then _c.far = _c.far + 1 end
         _c.requested = _c.requested + 1
         if not pcall(_ensure_tasks, j.player_id) then _c.err = _c.err + 1 end
         return
      end
      if h then pcall(function() h:destroy() end) end
      why = 'no ladder could be requested'
   end
   _c.no_spot = _c.no_spot + 1
   st.nospot = (st.nospot or 0) + 1
   if st.nospot >= V906.MOVE_TICKS then _move_out(j, why) end
end

local function _town_tick(player_id, town)
   local anchor = _anchor(town)
   if not anchor then return end
   local rows, n, off = {}, 0, 0
   for _, c in town:get_citizens():each() do
      local pos = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
      if pos then
         local r = { c = c, pos = pos, connected = _connected(pos, anchor) }
         rows[#rows + 1] = r
         n = n + 1
         if not r.connected then off = off + 1 end
      end
   end
   -- most of the town without a path at once is the topology being rebuilt, not a town of stranded builders
   local glitch = n > 0 and off * 2 > n
   if glitch then _c.glitch_ticks = _c.glitch_ticks + 1 end
   for _, r in ipairs(rows) do
      local id = r.c:get_id()
      local st = _state[id]
      if r.connected then
         if st then
            if st.handle and not st.down then
               st.down = true
               if _has_rungs(st.handle) then
                  _c.rescued = _c.rescued + 1
                  _receipt(radiant.entities.get_custom_name(r.c), _tick_n - st.since)
               else
                  _c.recovered = _c.recovered + 1
               end
            end
            -- a ladder someone else climbed stays while anyone stands at or above its top (V-912: otherwise its
            -- teardown strands them there), at most until MAX_TICKS
            if st.handle and _tick_n - st.since < V906.MAX_TICKS and (_someone_up(st.handle, rows) or (st.far and _up(r.pos))) then
               _c.held = _c.held + 1
            else
               _release(st)
               _state[id] = nil
            end
         end
      elseif not glitch then
         st = st or { off = 0 }
         _state[id] = st
         st.off = st.off + 1
         local ic = r.c:get_component('stonehearth:incapacitation')
         local busy = (ic and ic:is_incapacitated()) or radiant.entities.has_buff(r.c, 'stonehearth:buffs:sleeping')
         if st.handle and _tick_n - st.since >= V906.MAX_TICKS then
            -- a ladder that did not help in MAX_TICKS goes, and this citizen gets no other until it has a path again
            _c.expired = _c.expired + 1
            _release(st)
            st.gave_up = true
         elseif st.gave_up and not st.handle and not busy then
            if not st.search then _move_out({ c = r.c, id = id, st = st, pos = r.pos, anchor = anchor, player_id = player_id }, 'a ladder that did not help') end
         elseif not st.handle and not busy and st.off >= V906.TICKS and not st.gave_up then
            if not st.search then
               _c.stranded = _c.stranded + 1
               _search({ c = r.c, id = id, st = st, pos = r.pos, anchor = anchor, player_id = player_id, r = 0, tried = {} })
            end
         end
      end
   end
end

local function _tick()
   if not _active then return end
   _tick_n = _tick_n + 1
   _c.ticks = _c.ticks + 1
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      for id, st in pairs(_state) do _release(st); _state[id] = nil end
      -- ladders this module already requested are still torn down
      _sync_tasks()
      return
   end
   for player_id, town in pairs(stonehearth.town._sv.towns or {}) do
      if town and town.get_citizens and not stonehearth.player:is_player_npc(player_id) then
         _town_tick(player_id, town)
      end
   end
   -- citizens that are gone keep no request
   for id, st in pairs(_state) do
      local e = radiant.entities.get_entity(id)
      if not (e and e:is_valid()) then _release(st); _state[id] = nil end
   end
   _sync_tasks()
end

-- every ladder handle of this module's category (only its own ladder builders carry it)
function V906.release_category()
   local lm = stonehearth.build and stonehearth.build._sv and stonehearth.build._sv.ladder_manager
   local builders = lm and lm._sv and lm._sv.ladder_builders or {}
   local n = 0
   for _, b in pairs(builders) do
      if b and b._sv and b._sv.category == V906.CATEGORY then
         local hs = {}
         for _, h in ipairs(b._sv.ladder_handles or {}) do hs[#hs + 1] = h end
         for _, h in ipairs(hs) do
            if pcall(function() h:destroy() end) then n = n + 1 end
         end
      end
   end
   return n
end

function V906.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v906_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v906_fix', true) == false then
      log:always('PATCH v906_fix SKIPPED (kill switch mods.aoc.v906_fix=false)')
      return
   end
   _active = true
   if radiant.util.get_config('v906_far', true) == false then V906.FAR = 0 end   -- V-1353 control bit (cells only)
   V906._move = radiant.util.get_config('v906_move', true) ~= false              -- CR-838 control bit (cells only)
   -- a loaded game keeps the ladders but not this module's handles: release them, the watch finds who is still stranded
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
      local ok, n = pcall(V906.release_category)
      if ok then _c.load_released = n else _c.err = _c.err + 1 end
   end)
   -- the game-time watch starts on the first game loop (new game or load alike), when the calendar runs
   radiant.events.listen_once(radiant, 'radiant:gameloop:end', function()
      local ok = pcall(function()
         stonehearth.calendar:set_interval('aoc v906 rescue watch', V906.TICK, function()
            local okt = pcall(_tick)
            if not okt then _c.err = _c.err + 1 end
         end)
      end)
      if not ok then _c.err = _c.err + 1 end
   end)
   pcall(function() require('lib.perf_counters').register('v906', _c) end)
   log:always('PATCH v906_fix INSTALLED (a citizen without a path to its town for %d checks of %s gets a rescue ladder next to it through stock\'s ladder request; released when down; MP keeps stock)',
      V906.TICKS, V906.TICK)
end

-- cell hook (save/load cell): the request a stranded citizen gets after TICKS checks, made now (the cell has just set
-- it on a pillar; the topology may not show that yet, so its path is not checked)
function V906._cell_request(citizen)
   assert(_active, 'v906 not active')
   local player_id = radiant.entities.get_player_id(citizen)
   local anchor = _anchor(stonehearth.town:get_town(player_id))
   local pos = radiant.entities.get_world_grid_location(citizen)
   assert(anchor and pos, 'no landing point or position')
   local top, normal = V906.spot(pos, anchor)
   assert(top, 'no ladder spot')
   local h = stonehearth.build:request_ladder_to(player_id, top, normal, { category = V906.CATEGORY })
   assert(h and h.get_climb_to and h:get_climb_to(), 'ladder request refused')
   _state[citizen:get_id()] = { off = V906.TICKS, handle = h, since = _tick_n }
   _c.requested = _c.requested + 1
   _ensure_tasks(player_id)
   return h
end

-- this module's ladder builders now (independent of the counters)
function V906.count_builders()
   local _, n = _our_builders()
   return n
end

V906._tick = _tick
V906._search_loop = _search_loop   -- the offline test drives the game loop itself
V906._state = _state
V906._set_active = function(on) _active = on == true end

-- cells: this module's view of one citizen (checks without a path, its ladder's top, whether it gave up)
function V906.state_of(id)
   local st = _state[id]
   if not st then return nil end
   local top = nil
   if st.handle then pcall(function() top = st.handle:get_climb_to() end) end
   return { off = st.off or 0, ladder = st.handle ~= nil, top = top, gave_up = st.gave_up == true, far = st.far == true }
end

return V906
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ad5be2bc
