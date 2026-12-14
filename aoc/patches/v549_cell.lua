--[[
   V-549 real carrier on demand (route aoc:drive_v549 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). A real ChooseLocationOutsideTown searcher (the live class: the shipped ACE body
   in the control leg, the module's replica in the fix leg) runs with real topology, RNG and background scheduling.
   The unreachable surface is produced, not modelled: the cell builds a sealed 1x2x1 air cell floating 20 blocks above
   the ground near the village (floor, two wall rings and roof: 34 terrain blocks), and a disposable fake player id is
   answered with the village's own territory and a town whose landing location is that cell. find_placement_point
   (the searcher's anchor) scans a random +-10 box at the landing's own elevation for a standable point; at that height
   the cell is the only one, so the anchor is always inside it. Only calls carrying the fake id are redirected; every other caller
   sees the services unchanged. With ensure_reachable every candidate gets a real topology test and fails.

   Measurement per resume, bound to the searcher's own coroutine: while a search runs the cell wraps
   radiant.create_background_task (only the searcher's own task, to capture its coroutine), coroutine.yield and
   _radiant.sim.topology.are_strictly_connected (both pass-through; they count and time only inside that coroutine).
   All wrappers are removed by end_search/cleanup, and only while they are still the cell's own.
     seal{dx,dz}     build the floating shell near the landing location (+dx,+dz); ground-to-village connectivity
     seal_state      the anchor find_placement_point derives for the cell, and its connectivity to the village
     search{mode}    unreach | reach | destroy: start one searcher (fake id / player_1); destroy{destroy_after=N} runs the
                     searcher's job loop itself and destroys the searcher from that loop after N resumes, while suspended
     destroy_now     destroy the running searcher from an RPC
     state           progress, per-resume counts and body wall, terminals, V549 counters
     end_search      remove the search-scoped wrappers, destroy a live searcher
     cleanup         end_search plus remove the shell
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local FAKE = 'v549_cell'
local TASK = 'choose location outside town'
local fx = { added = {}, B = nil, run = nil, searcher = nil, wrap = nil }

local function _p(pt) return pt and string.format('%d,%d,%d', pt.x, pt.y, pt.z) or 'nil' end

local function _module()
   -- a real Lua frame around the relative require (no pcall(require, ...), no tail call): env.lua resolves the owning
   -- mod from the calling frame
   local ok, V = pcall(function()
      local m = require('patches.v549_yield')
      return m
   end)
   return ok and type(V) == 'table' and V or nil
end

local function _origin()
   local t = stonehearth.town:get_town('player_1')
   local o = t and t:get_landing_location()
   assert(o, 'no player_1 landing location')
   return o
end

local function _top(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   return on
end

local function _anchor()
   return radiant.terrain.find_placement_point(_origin(), 0, 10)
end

local function _connected(a, b)
   local ok, v = pcall(_radiant.sim.topology.are_strictly_connected, a, b, 0)
   if not ok then return nil end
   return v == true
end

-- the ground top at (x,z) and a floating cell 20 above it whose 3x4x3 shell cube holds no entity and whose 3x3
-- columns all top below the shell
local LIFT = 20
local function _free_spot(x, z)
   local p = _top(x, z)
   if not p then return nil end
   local fy = p.y + LIFT
   for dx = -1, 1 do
      for dz = -1, 1 do
         local q = _top(x + dx, z + dz)
         if not q or q.y >= fy - 2 then return nil end
      end
   end
   local cube = Cube3(Point3(x - 1, fy - 1, z - 1), Point3(x + 2, fy + 3, z + 2))
   for _, ent in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if ent:get_id() ~= radiant._root_entity_id then return nil end
   end
   return p, Point3(x, fy, z)
end

function CELL.seal(arg)
   assert(fx.B == nil, 'already sealed at ' .. _p(fx.B))
   local o = _origin()
   local dx, dz = tonumber(arg and arg.dx) or 24, tonumber(arg and arg.dz) or 0
   local ground, B
   for k = 0, 40 do
      local x, z = o.x + dx + k, o.z + dz
      ground, B = _free_spot(x, z)
      if B then break end
   end
   assert(B, 'no empty air column near ' .. _p(o))
   local anchor = _anchor()
   -- positive control: the topology API answers true for the ground below the cell and the village anchor
   local before = _connected(ground, anchor)
   local tag = radiant.terrain.get_block_tag_at(Point3(ground.x, ground.y - 1, ground.z))
   assert(tag, 'no ground tag under ' .. _p(ground))
   local pts = {}
   for dx2 = -1, 1 do
      for dz2 = -1, 1 do
         pts[#pts + 1] = Point3(B.x + dx2, B.y - 1, B.z + dz2)          -- floor
         if dx2 ~= 0 or dz2 ~= 0 then
            pts[#pts + 1] = Point3(B.x + dx2, B.y, B.z + dz2)           -- walls
            pts[#pts + 1] = Point3(B.x + dx2, B.y + 1, B.z + dz2)
         end
         pts[#pts + 1] = Point3(B.x + dx2, B.y + 2, B.z + dz2)          -- roof
      end
   end
   for _, q in ipairs(pts) do
      radiant.terrain.add_point(q, tag)
      fx.added[#fx.added + 1] = q
   end
   fx.B = B
   return { sealed = _p(B), ground = _p(ground), added = #fx.added, anchor = _p(anchor), connected_before = before }
end

function CELL.seal_state(arg)
   assert(fx.B, 'not sealed')
   local anchor = _anchor()
   -- the anchor the searcher derives for the fake town (find_placement_point around the sealed cell)
   local fa = radiant.terrain.find_placement_point(Point3(fx.B.x, fx.B.y, fx.B.z), 0, 10)
   return { sealed = _p(fx.B), anchor = _p(anchor), connected_after = _connected(fx.B, anchor),
      fake_anchor = _p(fa), fake_anchor_inside = fa ~= nil and fa.x == fx.B.x and fa.y == fx.B.y and fa.z == fx.B.z,
      fake_anchor_connected = fa ~= nil and _connected(fa, anchor) or false }
end

-- ---- search-scoped wrappers -------------------------------------------------------------------------------------------
local function _open(run)
   run.cur = 0
   run.timer = radiant.create_perf_timer()
   run.timer:start()
end

local function _close(run)
   if run.cur == nil then return end
   local ms = 0
   if run.timer and run.timer:is_running() then ms = run.timer:stop() end
   run.resumes[#run.resumes + 1] = run.cur
   run.walls[#run.walls + 1] = ms
   run.cur = nil
end

local function _install_wrappers(run, fake)
   assert(fx.wrap == nil, 'wrappers already installed')
   local w = { cbt = radiant.create_background_task, yield = coroutine.yield,
      topo = _radiant.sim.topology.are_strictly_connected }
   local real_cbt, real_yield, real_topo = w.cbt, w.yield, w.topo
   w.my_cbt = function(name, fn, ...)
      if name == TASK and not run.bound then
         run.bound = true
         local body = function(...)
            run.co = coroutine.running()
            _open(run)
            fn(...)
            _close(run)
            run.returned = true
         end
         if not run.destroy_after then
            return real_cbt(name, body, ...)
         end
         -- destroy mode: radiant.create_background_task's own job loop (radiant/modules/events.lua:3-27, without its
         -- object-tracker bookkeeping) so the destroy is issued from the job's main thread while the search coroutine
         -- is suspended, after destroy_after completed resumes -- the external stop an encounter performs
         local co = coroutine.create(body)
         return _radiant.sim.create_job(name, function()
            local success, err = coroutine.resume(co)
            if not success then
               run.co_error = tostring(err)
               return false
            end
            if coroutine.status(co) == 'suspended' then
               if not run.destroyed_at and #run.resumes >= run.destroy_after and fx.searcher then
                  run.destroyed_at = run.calls
                  run.resumes_at_destroy = #run.resumes
                  fx.searcher:destroy()
               end
               return true
            end
            return false
         end)
      end
      return real_cbt(name, fn, ...)
   end
   local function after_yield(...)
      _open(run)
      return ...
   end
   w.my_yield = function(...)
      if run.co ~= nil and coroutine.running() == run.co then
         _close(run)
         return after_yield(real_yield(...))
      end
      return real_yield(...)
   end
   w.my_topo = function(a, b, c)
      if run.co ~= nil and coroutine.running() == run.co then
         run.calls = run.calls + 1
         if run.cur then run.cur = run.cur + 1 end
         if run.destroyed_at then run.calls_after_destroy = run.calls_after_destroy + 1 end
      end
      return real_topo(a, b, c)
   end
   radiant.create_background_task = w.my_cbt
   coroutine.yield = w.my_yield
   _radiant.sim.topology.are_strictly_connected = w.my_topo
   if fake then
      local town_svc, terrain_svc = stonehearth.town, stonehearth.terrain
      w.town_had = rawget(town_svc, 'get_town')
      w.terrain_had = rawget(terrain_svc, 'get_territory')
      local real_get_town, real_get_territory = town_svc.get_town, terrain_svc.get_territory
      local fake_town = { get_landing_location = function() return Point3(fx.B.x, fx.B.y, fx.B.z) end }
      w.my_town = function(svc, pid, ...)
         if pid == FAKE then return fake_town end
         return real_get_town(svc, pid, ...)
      end
      w.my_territory = function(svc, pid, ...)
         if pid == FAKE then return real_get_territory(svc, 'player_1') end
         return real_get_territory(svc, pid, ...)
      end
      town_svc.get_town = w.my_town
      terrain_svc.get_territory = w.my_territory
      w.fake = true
   end
   fx.wrap = w
end

local function _remove_wrappers()
   local w = fx.wrap
   if not w then return 0 end
   local kept = 0
   if radiant.create_background_task == w.my_cbt then radiant.create_background_task = w.cbt else kept = kept + 1 end
   if coroutine.yield == w.my_yield then coroutine.yield = w.yield else kept = kept + 1 end
   if _radiant.sim.topology.are_strictly_connected == w.my_topo then _radiant.sim.topology.are_strictly_connected = w.topo else kept = kept + 1 end
   if w.fake then
      if rawget(stonehearth.town, 'get_town') == w.my_town then stonehearth.town.get_town = w.town_had else kept = kept + 1 end
      if rawget(stonehearth.terrain, 'get_territory') == w.my_territory then stonehearth.terrain.get_territory = w.terrain_had else kept = kept + 1 end
   end
   fx.wrap = nil
   return kept
end

function CELL.search(arg)
   assert(fx.run == nil, 'a search is already recorded; end_search first')
   local mode = tostring(arg and arg.mode or 'unreach')
   assert(mode == 'unreach' or mode == 'reach' or mode == 'destroy', 'unknown mode ' .. mode)
   local fake = mode ~= 'reach'
   if fake then assert(fx.B, 'seal first') end
   local run = { mode = mode, calls = 0, calls_after_destroy = 0, resumes = {}, walls = {}, abort = 0, success = 0,
      checks = 0, bound = false, returned = false, destroy_after = mode == 'destroy' and (tonumber(arg and arg.destroy_after) or 5) or nil }
   fx.run = run
   local V = _module()
   if V then V._cell_active = true end
   _install_wrappers(run, fake)
   local cb = function(op)
      if op == 'check_location' then
         run.checks = run.checks + 1
         return mode == 'reach'
      elseif op == 'set_location' then
         run.success = run.success + 1
      elseif op == 'abort' then
         run.abort = run.abort + 1
      end
   end
   local ok, err = pcall(function()
      fx.searcher = radiant.create_controller('stonehearth:game_master:util:choose_location_outside_town',
         20, 40, cb, Region3(Cube3(Point3(0, 0, 0), Point3(1, 1, 1))), fake and FAKE or 'player_1', fake)
   end)
   if not ok then
      _remove_wrappers()
      if V then V._cell_active = false end
      fx.run = nil
      error(err)
   end
   return { mode = mode, started = fx.searcher ~= nil, bound = run.bound }
end

function CELL.destroy_now(arg)
   local run = assert(fx.run, 'no search')
   assert(fx.searcher, 'no searcher')
   run.destroyed_at = run.calls
   run.resumes_at_destroy = #run.resumes
   fx.searcher:destroy()
   return { destroyed_at = run.destroyed_at, resumes_at_destroy = run.resumes_at_destroy, returned = run.returned }
end

function CELL.state(arg)
   local run = assert(fx.run, 'no search')
   local out = { mode = run.mode, bound = run.bound, returned = run.returned, calls = run.calls,
      calls_after_destroy = run.calls_after_destroy, resumes = #run.resumes, abort = run.abort, success = run.success,
      checks = run.checks, destroyed_at = run.destroyed_at or -1, resumes_at_destroy = run.resumes_at_destroy or -1,
      co_error = run.co_error or '' }
   local mx, mn, wall, wmax = 0, nil, 0, 0
   for i, cnt in ipairs(run.resumes) do
      if cnt > mx then mx = cnt end
      if mn == nil or cnt < mn then mn = cnt end
      local ms = run.walls[i] or 0
      wall = wall + ms
      if ms > wmax then wmax = ms end
   end
   out.max_per_resume = mx
   out.min_per_resume = mn or 0
   out.wall_ms = wall
   out.max_resume_wall_ms = wmax
   local first = {}
   for i = 1, math.min(6, #run.resumes) do first[#first + 1] = tostring(run.resumes[i]) end
   out.first_resumes = table.concat(first, ';')
   out.searcher_destroyed = false
   pcall(function() out.searcher_destroyed = fx.searcher ~= nil and fx.searcher._sv.destroyed == true end)
   local V = _module()
   out.v549_module = V ~= nil
   if V and V.counters then for k, v in pairs(V.counters) do out['v549_' .. k] = v end end
   return out
end

function CELL.end_search(arg)
   local run = fx.run
   local destroyed = 0
   if fx.searcher then
      local s = fx.searcher
      fx.searcher = nil
      if not (s._sv and s._sv.destroyed) then
         if pcall(function() s:destroy() end) then destroyed = 1 end
      end
   end
   local kept = _remove_wrappers()
   local V = _module()
   if V then V._cell_active = false end
   fx.run = nil
   return { had_run = run ~= nil, searcher_destroyed = destroyed, wrappers_not_ours = kept }
end

function CELL.cleanup(arg)
   local e = CELL.end_search()
   local n = 0
   for i = #fx.added, 1, -1 do
      if pcall(radiant.terrain.subtract_point, fx.added[i]) then
         n = n + 1
         table.remove(fx.added, i)
      end
   end
   fx.B = nil
   return { removed = n, left = #fx.added, wrappers_not_ours = e.wrappers_not_ours }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v549_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aa738222
