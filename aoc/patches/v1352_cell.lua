--[[
   Build egress cell (route aoc:drive_v1352 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, build test world; tools/cells/buildegress.ps1 judges the facts). One boot, four builder findings, each
   on a situation built here and observed server-side (realtime ticks, no RPC latency in any timing):
     V-1352  two identical two-column wooden walls (3 high) with one lab ladder each from the ground to the wall top,
             registered through Building:add_reachability_ladder (the seam reachability_node.lua:48 uses), so the
             completion job removes it like any support. At plan complete one awake citizen is set on the wall top next
             to the ladder and held there by the stock snared debuff (speed 0). Staged inputs, read only by
             Building:_on_plan_complete (building.lua:925-929) for the celebration test of BuildingCompletionJob:start
             (building_completion_job.lua:48-49, nodes > 10 and build time > 6 game hours): wall 'cel' reports at least
             11 plan nodes and its Plan._sv._start_time goes back 22000 game seconds (Plan:get_total_build_time is
             _finish_time - _start_time, plan.lua:116-118); wall 'nc' reports at most 10 nodes. The job, AOC's
             V-755/V-904/V-934 and Building:_unveil_done then run unchanged. Snapshots (ladder, citizen height, its
             connection to the town, V-904's count) at the unveil start, +6.5 s and +7.5 s; the debuff goes at +8 s and
             the descent and the support removal are timed.
     V-1353  a 5x5 terrain mesa 4 high as the flat roof (for V906.spot terrain and a structure stop the downward scan
             alike, build_util.lua:1411-1431); one awake citizen held at its centre; V-906's own ticks seen through its
             module-table selector (v906_rescue.lua:223); the real selector on all 25 tiles; then the same citizen at the
             east edge: request, rungs, down on town-connected ground, the ladder torn down.
     V-1354  every two-column wall chunk of the lab walls: the live adjacency (points on its own unbuilt columns), each
             reservation, each fabricate hit with the permit holder's feet/head against the voxels the hit made solid;
             a builder whose own cell turned solid is followed for 3 s.
     V-318   every chunk of the lab walls: transitions of (remaining work, empty adjacency) with the reason, and the permit
             checks (offers) that met a chunk while its adjacency was empty.
   Instance shadows (chunk components, plans) only record and call the class method; nothing saved holds a function.
   cleanup removes them, the lab ladders, the walls, V-906 handles of the lab citizens, the debuffs and the mesa, and
   puts a lab citizen that is still up or cut off back where it was taken from.
     lab{op=setup|state|cleanup}
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1352_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local PLAYER = 'player_1'
local SESSION = { player_id = PLAYER }
local WALL = 'stonehearth:build:brushes:wall:wooden_wall'
local SNARE = 'stonehearth:buffs:snared'
local CHUNK_URI = 'stonehearth:build2:entities:chunk'
local TICK_MS = 100
local CEL_NODES, CEL_SHIFT = 11, 22000
local SNAP_BEFORE, SNAP_AFTER, RELEASE_AT = 6.5, 7.5, 8.0
local NC_WAIT = 70          -- V-904's 60 s cap and a margin
local ROOF_STRAND_S, ROOF_CENTRE_S, ROOF_EDGE_S, ROOF_CLIMB_S = 30, 40, 25, 120
local FOLLOW_S = 3
local MAX_ROWS = 24

---@type table|nil
local fx = nil
local CMD = {}

-- ---------------------------------------------------------------------------------------------------- helpers

local function _now() return radiant.get_realtime() end
local function _r2(x) return math.floor(x * 100 + 0.5) / 100 end
local function _dt(a, b) if a == nil or b == nil then return -1 end return _r2(b - a) end
local function _b(v) return v and 1 or 0 end
local function _valid(e) return e ~= nil and e:is_valid() end
local function _pos(e) if not _valid(e) then return nil end return radiant.entities.get_world_grid_location(e) end
local function _p(p) if not p then return '-' end return string.format('%d,%d,%d', p.x, p.y, p.z) end

local function _ground_y(x, z)
   local p = radiant.terrain.get_point_on_terrain(Point3(x, 0, z))
   return p and p.y or nil
end

local function _dy(p)
   local g = _ground_y(p.x, p.z)
   return g and (p.y - g) or 0
end

local function _err(where, e)
   if not fx then return end
   fx.err_n = fx.err_n + 1
   if #fx.errs < 6 then fx.errs[#fx.errs + 1] = where .. ': ' .. tostring(e) end
end

local function _try(where, f, ...)
   local ok, e = pcall(f, ...)
   if not ok then _err(where, e) end
   return ok
end

local function _row(list, s)
   if #list < MAX_ROWS then list[#list + 1] = s end
end

local function _town() return stonehearth.town:get_town(PLAYER) end

local function _connected(p)
   if not p then return false end
   return _radiant.sim.topology.are_connected(p, fx.anchor, 0) == true
end

local function _awake(c)
   local ic = c:get_component('stonehearth:incapacitation')
   if ic and ic:is_incapacitated() then return false end
   return not radiant.entities.has_buff(c, 'stonehearth:buffs:sleeping')
end

local function _v906()
   local V = require 'patches.v906_rescue'
   return V
end

-- the lowest-id awake citizen on town-connected ground that no sub-case has taken yet
local function _pick_citizen()
   local best
   for _, c in _town():get_citizens():each() do
      if _valid(c) and not fx.used[c:get_id()] then
         local p = _pos(c)
         if p and _awake(c) and _dy(p) < 2 and _connected(p) and (not best or c:get_id() < best:get_id()) then best = c end
      end
   end
   return best
end

-- the stock snared debuff (speed 0) first, then the move: a held citizen stays where it is set
local function _hold(c, at)
   if not fx.used[c:get_id()] then fx.used[c:get_id()] = { c = c, origin = _pos(c) } end
   radiant.entities.add_buff(c, SNARE)
   radiant.entities.move_to(c, at)
end

local function _unhold(c)
   if _valid(c) and radiant.entities.has_buff(c, SNARE) then
      radiant.entities.remove_buff(c, SNARE)
      return true
   end
   return false
end

local function _later(sec, fn)
   local t = radiant.set_realtime_timer('v1352 cell later', math.floor(sec * 1000), function()
      if fx then _try('later', fn) end
   end)
   fx.timers[#fx.timers + 1] = t
end

local function _ladder_alive(h)
   local ok, alive = pcall(function()
      local b = h:get_builder()
      local l = b and b:get_ladder()
      return l ~= nil and l:is_valid()
   end)
   return ok and alive == true
end

local function _rungs(h)
   local ok, r = pcall(function()
      local b = h:get_builder()
      local l = b and b:get_ladder()
      return l ~= nil and l:is_valid() and b:vpr_is_empty() == false
   end)
   return ok and r == true
end

local function _cmd(name, ...)
   local r = {}
   function r:resolve(o) self.result = o end
   function r:reject(o) self.rejected = o end
   stonehearth.building:do_command(SESSION, r, name, ...)
   assert(not r.rejected, name .. ' rejected: ' .. tostring(r.rejected))
   return r.result
end

-- flat ground at one height under the footprint plus a one-block ring, and nothing but walkers in the volume above
local function _site_ok(x0, z0, sx, sz, y)
   for x = x0 - 1, x0 + sx do
      for z = z0 - 1, z0 + sz do
         if _ground_y(x, z) ~= y then return false end
      end
   end
   local box = Cube3(Point3(x0 - 1, y, z0 - 1), Point3(x0 + sx + 1, y + 8, z0 + sz + 1))
   local hit = radiant.terrain.get_entities_in_cube(box, function(e)
      return e:get_id() ~= radiant._root_entity_id and e:get_component('stonehearth:ai') == nil
   end)
   return next(hit) == nil
end

local function _find_site(dx, dz, sx, sz)
   local lp = fx.lp
   local step = dx >= 0 and 7 or -7
   for k = 0, 5 do
      local x0, z0 = lp.x + dx + k * step, lp.z + dz
      local y = _ground_y(x0, z0)
      if y and _site_ok(x0, z0, sx, sz, y) then return x0, y, z0 end
   end
   return nil
end

-- wall-local stance of a world point relative to a tracked wall chunk: inline (on its own columns), side, end, other
function CELL._stance(r, p)
   local a = (r.axis == 'x') and p.x or p.z
   local b = (r.axis == 'x') and p.z or p.x
   local inspan = a >= r.amin and a <= r.amax
   if b == r.b0 then
      if inspan then return 'inline' end
      if a == r.amin - 1 or a == r.amax + 1 then return 'end' end
      return 'other'
   end
   if inspan and math.abs(b - r.b0) == 1 then return 'side' end
   return 'other'
end
local _stance = CELL._stance

local function _each_point(region, fn)
   for cube in region:each_cube() do
      for x = cube.min.x, cube.max.x - 1 do
         for y = cube.min.y, cube.max.y - 1 do
            for z = cube.min.z, cube.max.z - 1 do fn(Point3(x, y, z)) end
         end
      end
   end
end

-- ---------------------------------------------------------------------------------------------------- V-1352

-- ladder, citizen height / connection / V-904 count, at one moment of a wall's completion
local function _snap(w)
   local s = { t = _dt(w.t_unveil, _now()), ladder = 0, rungs = 0, scaffold = -1, up = -1, y = -1, dy = -1, conn = -1,
               awake = -1, v904 = -1 }
   if w.ladder then
      s.ladder = _b(_ladder_alive(w.ladder))
      s.rungs = _b(_rungs(w.ladder))
   end
   pcall(function()
      local n = 0
      for _, e in pairs(w.bc:get_all_support_scaffolding() or {}) do
         if _valid(e) then n = n + 1 end
      end
      s.scaffold = n
   end)
   local p = _pos(w.citizen)
   if p then
      s.y, s.dy = p.y, _dy(p)
      s.conn = _b(_connected(p))
      s.awake = _b(_awake(w.citizen))
      -- V-904's own test (v904_egress.lua:37-52): bounds + 2 and two or more blocks above the terrain below
      s.up = _b(s.dy >= 2 and w.box ~= nil and w.box:contains(p))
   end
   pcall(function()
      if w.job then
         local V904 = require 'patches.v904_egress'
         s.v904 = #V904.citizens_up(w.job)
      end
   end)
   return s
end

local function _snap_text(s)
   if not s then return '-' end
   return string.format('t=%.2f ladder=%d rungs=%d scaf=%d up=%d y=%d dy=%d conn=%d awake=%d v904=%d', s.t, s.ladder,
      s.rungs, s.scaffold, s.up, s.y, s.dy, s.conn, s.awake, s.v904)
end

local function _place_up(w, when)
   if w.fatal or w.citizen or not w.standing then return end
   local c = _pick_citizen()
   if not c then
      w.fatal = 'no free awake citizen on the ground at completion'
      return
   end
   w.citizen = c
   _hold(c, w.standing)
   w.placed, w.t_placed = when, _now()
end

-- the lab ladder: from the ground to the free cell beyond the wall's +x end at the height of the wall top
local function _arm_ladder(w)
   local b = w.bc:get_bounds()
   w.box = b:inflated(Point3(2, 2, 2))
   w.standing = Point3(b.max.x - 1, b.max.y, b.min.z)
   w.top = Point3(b.max.x, b.max.y, b.min.z)
   local build_util = require 'stonehearth.lib.build_util'
   local base = build_util.get_ladder_base(w.top, { ignore_scaffolding = true })
   assert(base and w.top.y - base.y >= 1, 'no ladder column beside the wall end at ' .. _p(w.top))
   w.base = base
   local h = stonehearth.build:request_ladder_to(PLAYER, w.top, Point3(1, 0, 0), { ignore_scaffolding = true })
   assert(h and h.get_climb_to and h:get_climb_to(), 'ladder request refused')
   w.ladder = h
   fx.handles[#fx.handles + 1] = h
   w.bc:add_reachability_ladder(h)
end

local function _on_plan_start(w)
   local plan = w.bc._sv._plan
   assert(plan, 'no plan at plan:start')
   w.plan, w.t_plan = plan, _now()
   if w.role ~= 'cel' and w.role ~= 'nc' then return end
   local orig = plan.get_num_nodes
   plan.get_num_nodes = function(self)
      local real = orig(self)
      w.nodes_real = real
      if w.role == 'cel' then return math.max(real, CEL_NODES) end
      return math.min(real, 10)
   end
   if w.role == 'cel' then
      plan._sv._start_time = plan._sv._start_time - CEL_SHIFT
      w.shift = CEL_SHIFT
   end
   local ok, e = pcall(_arm_ladder, w)
   if not ok then
      w.fatal = 'ladder: ' .. tostring(e)
      return
   end
   -- the plan's own completion event; the building's listener (building.lua:887) creates and starts the job in the same
   -- dispatch, so the citizen stands up there before any realtime timer of the job fires
   fx.listeners[#fx.listeners + 1] = radiant.events.listen_once(plan, 'stonehearth:build2:plan:complete', function()
      if not fx then return end
      w.t_complete = w.t_complete or _now()
      _try('place ' .. w.key, _place_up, w, 'complete')
   end)
end

local function _arm_job(w, job)
   w.job = job
   w.job_nodes, w.job_time = job._num_plan_nodes or -1, job._build_time or -1
   w.celebrate = _b(w.job_nodes > 10 and w.job_time > 6 * 3600)
   fx.listeners[#fx.listeners + 1] = radiant.events.listen(job, 'stonehearth:build2:building_unveil', function()
      if fx and not w.t_event then
         w.t_event = _now()
         w.snaps.event = _snap(w)
      end
   end)
end

local function _unveiled(job)
   local V755 = require 'patches.v755_unveil'
   local ph = V755._phase and V755._phase[job]
   return ph == 'unveiling' or ph == 'retired' or rawget(job, '_poof_supports_timer') ~= nil
      or rawget(job, '_celebrate_timeout') ~= nil
end

local function _tick1352(w)
   if w.fatal then return end
   if not w.job and w.t_complete and w.bc._sv._building_complete_job then
      _arm_job(w, w.bc._sv._building_complete_job)
   end
   if w.job and not w.t_unveil and _unveiled(w.job) then
      w.t_unveil = _now()
      w.snaps.unveil = _snap(w)
      _later(SNAP_BEFORE, function() w.snaps.before = _snap(w) end)
      _later(SNAP_AFTER, function() w.snaps.after = _snap(w) end)
      _later(RELEASE_AT, function()
         _unhold(w.citizen)
         w.released = _now()
      end)
   end
   if w.t_unveil and w.ladder and not w.t_gone and not _ladder_alive(w.ladder) then w.t_gone = _now() end
   if w.released and not w.t_down then
      local p = _pos(w.citizen)
      if p and _dy(p) < 2 and _connected(p) then w.t_down = _now() end
   end
end

local function _facts1352(out, w, k)
   out[k .. 'set'] = _b(w ~= nil)
   if not w then return end
   out[k .. 'built'] = _b(w.t_complete ~= nil)
   out[k .. 'placed'] = _b(w.citizen ~= nil)
   out[k .. 'placed_at'] = tostring(w.placed or '-')
   out[k .. 'citizen'] = w.citizen and w.citizen:get_id() or -1
   out[k .. 'nodes_real'] = w.nodes_real or -1
   out[k .. 'shift'] = w.shift or 0
   out[k .. 'job_nodes'] = w.job_nodes or -1
   out[k .. 'job_time'] = w.job_time and math.floor(w.job_time) or -1
   out[k .. 'celebrate'] = w.celebrate or -1
   out[k .. 'unveil_s'] = _dt(w.t_complete, w.t_unveil)
   out[k .. 'event_s'] = _dt(w.t_unveil, w.t_event)
   out[k .. 'complete_s'] = _dt(w.t_unveil, w.t_bcomplete)
   out[k .. 'gone_s'] = _dt(w.t_unveil, w.t_gone)
   out[k .. 'down_s'] = _dt(w.t_unveil, w.t_down)
   out[k .. 'released_s'] = _dt(w.t_unveil, w.released)
   for tag, key in pairs({ u = 'unveil', b = 'before', a = 'after', c = 'complete' }) do
      local s = w.snaps[key]
      for _, f in ipairs({ 't', 'ladder', 'rungs', 'scaffold', 'up', 'dy', 'conn', 'awake', 'v904' }) do
         out[k .. tag .. '_' .. f] = s and s[f] or -1
      end
      out[k .. tag .. '_text'] = _snap_text(s)
   end
   out[k .. 'standing'] = _p(w.standing)
   out[k .. 'ladder_top'] = _p(w.top)
   out[k .. 'err'] = tostring(w.fatal or w.err or '')
end

local function _done_wall1352(w, now)
   if not w or w.fatal then return true end
   if not w.t_unveil then return false end
   if w.role == 'cel' then return w.snaps.after ~= nil and (w.t_bcomplete ~= nil or now - w.t_unveil > 12) end
   return (w.t_down ~= nil and w.t_gone ~= nil and w.t_bcomplete ~= nil) or now - w.t_unveil > NC_WAIT
end

-- ---------------------------------------------------------------------------------------------------- walls

local function _make_wall(key, role, dx, dz, axis, height)
   local w = { key = key, role = role, axis = axis, height = height, snaps = {} }
   local sx, sz = (axis == 'x') and 4 or 1, (axis == 'z') and 4 or 1
   local x0, y, z0 = _find_site(dx, dz, sx, sz)
   assert(x0, 'no clear flat site for wall ' .. key)
   -- WallData's end point is inclusive (wall_data.lua:30-31, max + 1): one block apart is a two-column wall
   local p1 = { x = x0, y = y, z = z0 }
   local p2 = (axis == 'x') and { x = x0 + 1, y = y, z = z0 } or { x = x0, y = y, z = z0 + 1 }
   local bid = stonehearth.building:_create_new_building(PLAYER)
   w.bid = bid
   fx.walls[key] = w
   local res = _cmd('add_wall_command', bid, p1, p2, height, WALL, nil)
   if res and res.building_id and res.building_id ~= bid then
      w.extra_bid = bid
      w.bid = res.building_id
   end
   w.entity = stonehearth.building:get_building(w.bid)
   assert(_valid(w.entity), 'no building entity for wall ' .. key)
   w.bc = w.entity:get_component('stonehearth:build2:building')
   w.p1 = Point3(p1.x, p1.y, p1.z)
   local E = w.entity
   fx.listeners[#fx.listeners + 1] = radiant.events.listen(E, 'stonehearth:build2:plan:start', function()
      if fx then _try('plan:start ' .. key, _on_plan_start, w) end
   end)
   fx.listeners[#fx.listeners + 1] = radiant.events.listen(E, 'stonehearth:build2:plan:stop', function()
      if not fx then return end
      w.t_complete = w.t_complete or _now()
      if role == 'cel' or role == 'nc' then _try('place(stop) ' .. key, _place_up, w, 'stop') end
   end)
   fx.listeners[#fx.listeners + 1] = radiant.events.listen(E, 'stonehearth:build2:building_complete', function()
      if fx and not w.t_bcomplete then
         w.t_bcomplete = _now()
         if role == 'cel' or role == 'nc' then w.snaps.complete = _snap(w) end
      end
   end)
   -- plan_job_status WORKING (1) or COMPLETE (0); anything else (INVALID_BLUEPRINTS, a planning error) never builds
   w.status = stonehearth.building:build(w.bid)
   if w.status ~= 0 and w.status ~= 1 then w.fatal = 'build refused, plan job status ' .. tostring(w.status) end
   return w
end

-- ---------------------------------------------------------------------------------------------------- V-1354 / V-318

local function _holders(c)
   local out = {}
   for id in pairs(c._permits and c._permits._workers or {}) do
      local e = radiant.entities.get_entity(id)
      local p = _pos(e)
      if p then out[#out + 1] = { id = id, feet = p } end
   end
   return out
end

local function _follow(h)
   local F = fx.F
   F.follow_pending = F.follow_pending + 1
   _later(FOLLOW_S, function()
      F.follow_pending = F.follow_pending - 1
      local e = radiant.entities.get_entity(h.id)
      local p = _pos(e)
      if not p then return end
      local inside = _physics:is_blocked(p, 0) == true
      if (p ~= h.feet) and not inside then F.follow_left = F.follow_left + 1 else F.follow_stuck = F.follow_stuck + 1 end
      _row(F.rows, string.format('follow id=%d from=%s now=%s inside=%d conn=%d', h.id, _p(h.feet), _p(p), _b(inside),
         _b(_connected(p))))
   end)
end

local function _after_fab(r, c, pre, block_l)
   local F = fx.F
   if pre.mode ~= 1 then
      F.teardown_hits = F.teardown_hits + 1
      return
   end
   local added = pre.rem - c._sv._remaining_l
   if added:empty() then return end
   local added_w = added:translated(r.origin)
   F.hits = F.hits + 1
   local held = {}
   if #pre.holders == 0 then F.hits_anon = F.hits_anon + 1 end
   for _, h in ipairs(pre.holders) do
      held[h.id] = true
      local own = added_w:contains(h.feet) or added_w:contains(h.feet + Point3(0, 1, 0))
      local st = _stance(r, h.feet)
      F.hits_id = F.hits_id + 1
      F['st_' .. st] = F['st_' .. st] + 1
      if own then
         F.self_solid = F.self_solid + 1
         _follow(h)
      elseif st == 'side' or st == 'end' then
         F.side_free = F.side_free + 1
      end
      _row(F.rows, string.format('hit wall=%s chunk=%d id=%d feet=%s stance=%s target=%s blocks=%d own_solid=%d', r.w.key,
         r.id, h.id, _p(h.feet), st, _p(block_l and (block_l + r.origin)), added:get_area(), _b(own)))
   end
   for _, cit in _town():get_citizens():each() do
      local p = _valid(cit) and not held[cit:get_id()] and _pos(cit)
      if p and (added_w:contains(p) or added_w:contains(p + Point3(0, 1, 0))) then F.occ_solid = F.occ_solid + 1 end
   end
end

local function _on_fab(r, orig, c, material, block_l, count)
   local pre
   pcall(function()
      pre = { rem = c._sv._remaining_l:duplicate(), mode = c._sv._mode, holders = _holders(c) }
   end)
   local a, b = orig(c, material, block_l, count)
   if pre and fx then _try('fab', _after_fab, r, c, pre, block_l) end
   return a, b
end

local function _on_reserve(r, pos_w)
   local F = fx.F
   local st = _stance(r, pos_w)
   F['res_' .. st] = F['res_' .. st] + 1
   if st == 'inline' and r.c._sv._remaining_l:contains(pos_w - r.origin) then F.res_inline_unbuilt = F.res_inline_unbuilt + 1 end
end

local function _reason318(c)
   if c._sv._paused then return 'paused' end
   if c._sv._waiting_for_update then return 'waiting' end
   if c._dst:get_region():get():empty() then return 'dst_empty' end
   return 'other'
end

local function _observe318(r, why)
   local C = fx.C
   local t = _now()
   if not _valid(r.e) then
      if r.open_t then
         local d = (t - r.open_t) * 1000
         C.ms_total, C.ms_max = C.ms_total + d, math.max(C.ms_max, d)
         r.open_t = nil
         _row(C.rows, string.format('-%d gone @%.1f', r.id, t - fx.t0))
      end
      r.dead = true
      return
   end
   local c = r.c
   local work = not c._sv._remaining_l:empty()
   local empty = c._dst:get_adjacent():get():empty()
   if work then r.ever_work = true end
   if work and empty and not r.open_t then
      local why_empty = _reason318(c)
      r.open_t = t
      C.intervals = C.intervals + 1
      C.reasons[why_empty] = (C.reasons[why_empty] or 0) + 1
      _row(C.rows, string.format('+%d %s %s @%.1f', r.id, why_empty, why, t - fx.t0))
   elseif r.open_t and not (work and empty) then
      local d = (t - r.open_t) * 1000
      C.ms_total, C.ms_max = C.ms_total + d, math.max(C.ms_max, d)
      r.open_t = nil
      _row(C.rows, string.format('-%d %dms @%.1f', r.id, math.floor(d), t - fx.t0))
   end
end

local function _on_offer(r)
   local C = fx.C
   C.offers = C.offers + 1
   _observe318(r, 'offer')
   if r.open_t then
      C.offers_empty = C.offers_empty + 1
      _row(C.rows, string.format('offer %d while empty @%.1f', r.id, _now() - fx.t0))
   end
end

local function _shadow(r, name, make)
   local c = r.c
   local orig = c[name]
   if type(orig) ~= 'function' or rawget(c, name) ~= nil then return end
   rawset(c, name, make(orig))
   r.shadows[#r.shadows + 1] = name
end

local function _track_chunk(w, e, c)
   local r = { e = e, c = c, w = w, id = e:get_id(), shadows = {} }
   r.origin = radiant.entities.get_world_grid_location(e)
   local bb = c._sv._material_region_l:get_bounds()
   local size = bb:get_size()
   r.scaffold = e:get_component('stonehearth:build2:scaffolding_region') ~= nil
   -- chunk.lua:745-757: one block deep on x or z is a wall; size.x == 1 runs along z
   r.wall = not r.scaffold and (size.x == 1 or size.z == 1)
   if r.wall then
      r.axis = (size.x == 1) and 'z' or 'x'
      local o = r.origin
      if r.axis == 'x' then
         r.amin, r.amax, r.b0 = o.x + bb.min.x, o.x + bb.max.x - 1, o.z + bb.min.z
      else
         r.amin, r.amax, r.b0 = o.z + bb.min.z, o.z + bb.max.z - 1, o.x + bb.min.x
      end
      r.cols = r.amax - r.amin + 1
   end
   fx.chunks[r.id] = r
   fx.C.chunks = fx.C.chunks + 1
   if r.wall and r.cols >= 2 then
      fx.F.walls = fx.F.walls + 1
      fx.F.cols_max = math.max(fx.F.cols_max, r.cols)
      _shadow(r, 'fabricate_blocks', function(orig)
         return function(self, material, block_l, count) return _on_fab(r, orig, self, material, block_l, count) end
      end)
      _shadow(r, 'reserve_chunk_adjacency', function(orig)
         return function(self, pos_w)
            if fx then _try('reserve', _on_reserve, r, pos_w) end
            return orig(self, pos_w)
         end
      end)
   end
   _shadow(r, 'can_acquire_work_permit', function(orig)
      return function(self, worker, cost)
         if fx then _try('offer', _on_offer, r) end
         return orig(self, worker, cost)
      end
   end)
   _shadow(r, '_update_adjacent_region', function(orig)
      return function(self, ...)
         local a, b = orig(self, ...)
         if fx then _try('adj', _observe318, r, 'adj') end
         return a, b
      end
   end)
   _shadow(r, 'set_paused', function(orig)
      return function(self, paused)
         local a = orig(self, paused)
         if fx then _try('pause', _observe318, r, 'pause') end
         return a
      end
   end)
   _observe318(r, 'found')
end

local function _discover()
   for _, w in pairs(fx.walls) do
      if w.plan and _valid(w.entity) then
         local b = w.bc:get_bounds():inflated(Point3(4, 4, 4))
         local found = radiant.terrain.get_entities_in_cube(b, function(e) return e:get_uri() == CHUNK_URI end)
         for _, e in pairs(found) do
            if not fx.chunks[e:get_id()] then
               local c = e:get_component('stonehearth:build2:chunk')
               local owner = c and c.get_owning_building and c:get_owning_building()
               if c and owner and owner:get_id() == w.entity:get_id() then _track_chunk(w, e, c) end
            end
         end
      end
   end
end

-- the live adjacency of every wall chunk: points on its own unbuilt columns vs. side points
local function _offered()
   local F = fx.F
   for _, r in pairs(fx.chunks) do
      if r.wall and r.cols >= 2 and not r.dead and _valid(r.e) then
         local adj = r.c._dst:get_adjacent():get()
         local rem = r.c._sv._remaining_l
         local inline, side = 0, 0
         _each_point(adj, function(pl)
            local st = _stance(r, pl + r.origin)
            if st == 'inline' and rem:contains(pl) then inline = inline + 1 elseif st == 'side' then side = side + 1 end
         end)
         F.offered_reads = F.offered_reads + 1
         F.offered_inline = math.max(F.offered_inline, inline)
         F.offered_side = math.max(F.offered_side, side)
      end
   end
end

-- ---------------------------------------------------------------------------------------------------- V-1353

local function _spot_seen(pos, top)
   local R = fx.roof
   if fx.probing or not R or not R.citizen or pos.y ~= R.top_y then return end
   local dx, dz = pos.x - R.x0, pos.z - R.z0
   if dx < 0 or dx > 4 or dz < 0 or dz > 4 then return end
   local interior = dx >= 1 and dx <= 3 and dz >= 1 and dz <= 3
   if interior then
      R.centre_calls = R.centre_calls + 1
      if top then R.centre_found = R.centre_found + 1 end
   else
      R.edge_calls = R.edge_calls + 1
      if top then R.edge_found = R.edge_found + 1 end
   end
   _row(R.rows, string.format('tick pos=%s %s found=%d @%.1f', _p(pos), interior and 'interior' or 'edge', _b(top ~= nil), _now() - fx.t0))
end

local function _probe(R)
   local V = _v906()
   fx.probing = true
   local ok, e = pcall(function()
      for dx = 0, 4 do
         for dz = 0, 4 do
            local top = V.spot(Point3(R.x0 + dx, R.top_y, R.z0 + dz), fx.anchor)
            if dx >= 1 and dx <= 3 and dz >= 1 and dz <= 3 then
               R.pi_n = R.pi_n + 1
               if top then R.pi_found = R.pi_found + 1 end
            else
               R.pe_n = R.pe_n + 1
               if top then R.pe_found = R.pe_found + 1 end
            end
         end
      end
   end)
   fx.probing = false
   R.probed = 1
   if not ok then _err('probe', e) end
end

local function _roof_setup()
   local R = { state = 'strand', rows = {}, centre_calls = 0, centre_found = 0, edge_calls = 0, edge_found = 0, pi_n = 0,
               pi_found = 0, pe_n = 0, pe_found = 0, built = 0, probed = 0 }
   fx.roof = R
   local x0, y, z0 = _find_site(0, 30, 7, 7)
   assert(x0, 'no clear flat site for the roof')
   x0, z0 = x0 + 1, z0 + 1
   R.x0, R.z0, R.fy, R.top_y = x0, z0, y, y + 4
   R.body = Cube3(Point3(x0, y, z0), Point3(x0 + 5, y + 3, z0 + 5), 200)
   R.cap = Cube3(Point3(x0, y + 3, z0), Point3(x0 + 5, y + 4, z0 + 5), 301)
   radiant.terrain.add_cube(R.body)
   radiant.terrain.add_cube(R.cap)
   R.built = 1
   R.centre = Point3(x0 + 2, R.top_y, z0 + 2)
   R.edge = Point3(x0 + 4, R.top_y, z0 + 2)
   local V = _v906()
   if not fx.spot_orig then
      local orig = V.spot
      fx.spot_orig = orig
      fx.v906_cell = V._cell_active
      V._cell_active = true
      V.spot = function(pos, anchor)
         local top, normal, base = orig(pos, anchor)
         if fx then _try('spot', _spot_seen, pos, top) end
         return top, normal, base
      end
   end
   local c = _pick_citizen()
   assert(c, 'no free awake citizen for the roof')
   R.citizen = c
   R.c0 = { no_spot = V.counters.no_spot, requested = V.counters.requested, rescued = V.counters.rescued }
   _hold(c, R.centre)
   R.t_placed = _now()
end

local function _tick1353()
   local R = fx.roof
   if not R or R.state == 'done' or not R.citizen then return end
   local V = _v906()
   local c = R.citizen
   local p = _pos(c)
   local t = _now()
   if R.state == 'strand' then
      if p and p.y == R.top_y and not _connected(p) then
         R.t_strand, R.strand_awake, R.state = t, _b(_awake(c)), 'centre'
      elseif t - R.t_placed > ROOF_STRAND_S then
         R.err, R.state = 'not cut off at the centre within ' .. ROOF_STRAND_S .. ' s', 'probe'
      end
   elseif R.state == 'centre' then
      if R.centre_calls >= 2 or t - R.t_strand > ROOF_CENTRE_S then R.state = 'probe' end
   end
   if R.state == 'probe' then
      -- a request for this citizen while at the centre; the no_spot counter is town-wide and only informational
      local st = V._state[c:get_id()]
      R.req_centre = _b(st ~= nil and st.handle ~= nil)
      R.nospot_centre = V.counters.no_spot - R.c0.no_spot
      R.centre_pos = _p(p)
      _probe(R)
      radiant.entities.move_to(c, R.edge)
      R.t_edge, R.state = t, 'edge'
   elseif R.state == 'edge' then
      local st = V._state[c:get_id()]
      if st and st.handle then
         R.handle, R.via = st.handle, 'tick'
      elseif t - R.t_edge > ROOF_EDGE_S then
         local ok, h = pcall(V._cell_request, c)
         if ok and h then R.handle, R.via = h, 'cell_request' else R.err, R.state = 'no request from the edge: ' .. tostring(h), 'done' end
      end
      if R.handle then
         R.t_request = t
         _unhold(c)
         R.state = 'climb'
      end
   elseif R.state == 'climb' then
      if not R.t_rungs and _rungs(R.handle) then
         R.t_rungs = t
         pcall(function()
            R.builder = R.handle:get_builder()
            R.ladder_entity = R.builder:get_ladder()
         end)
      end
      if p and not R.t_down and p.y < R.top_y and _dy(p) < 2 and _connected(p) then R.t_down, R.down_pos = t, _p(p) end
      -- torn down: V-906 released its handle and the ladder is gone or has no rungs left (teardown works from the top)
      if R.t_down and R.ladder_entity and not R.t_torn and V._state[c:get_id()] == nil then
         local empty = false
         pcall(function() empty = R.builder:vpr_is_empty() == true end)
         if not _valid(R.ladder_entity) or empty then R.t_torn = t end
      end
      if R.t_torn or t - R.t_edge > ROOF_CLIMB_S then R.state = 'done' end
   end
end

local function _facts1353(out)
   local R = fx.roof
   out.r_set = _b(R ~= nil)
   if not R then return end
   out.r_built = R.built
   out.r_state = R.state
   out.r_citizen = R.citizen and R.citizen:get_id() or -1
   out.r_top_y = R.top_y or -1
   out.r_strand = _b(R.t_strand ~= nil)
   out.r_awake = R.strand_awake or -1
   out.r_centre_pos = tostring(R.centre_pos or '-')
   out.r_centre_calls, out.r_centre_found = R.centre_calls, R.centre_found
   out.r_edge_calls, out.r_edge_found = R.edge_calls, R.edge_found
   out.r_req_centre, out.r_nospot_centre = R.req_centre or -1, R.nospot_centre or -1
   out.r_probed = R.probed
   out.r_pi_n, out.r_pi_found, out.r_pe_n, out.r_pe_found = R.pi_n, R.pi_found, R.pe_n, R.pe_found
   out.r_requested, out.r_via = _b(R.t_request ~= nil), tostring(R.via or '-')
   out.r_rungs, out.r_down, out.r_torn = _b(R.t_rungs ~= nil), _b(R.t_down ~= nil), _b(R.t_torn ~= nil)
   out.r_down_pos = tostring(R.down_pos or '-')
   out.r_request_s, out.r_down_s, out.r_torn_s = _dt(R.t_edge, R.t_request), _dt(R.t_edge, R.t_down), _dt(R.t_edge, R.t_torn)
   out.r_rows = table.concat(R.rows, ' | ')
   out.r_err = tostring(R.err or '')
end

-- ---------------------------------------------------------------------------------------------------- tick, commands

local function _tick()
   if not fx then return end
   fx.ticks = fx.ticks + 1
   local k = fx.ticks
   for _, w in pairs(fx.walls) do
      if (w.role == 'cel' or w.role == 'nc') and w.bc then _try('tick1352 ' .. w.key, _tick1352, w) end
   end
   if k % 2 == 0 then
      fx.C.samples = fx.C.samples + 1
      for _, r in pairs(fx.chunks) do
         if not r.dead then _try('sample', _observe318, r, 'sample') end
      end
   end
   if k % 5 == 0 then _try('roof', _tick1353) end
   if k % 10 == 0 then
      _try('discover', _discover)
      _try('offered', _offered)
   end
end

function CMD.setup()
   assert(fx == nil, 'already set up; cleanup first')
   local town = _town()
   assert(town, 'no player_1 town')
   local lp = town:get_landing_location()
   assert(lp, 'no landing location')
   fx = { t0 = _now(), lp = lp, used = {}, walls = {}, chunks = {}, handles = {}, timers = {}, listeners = {}, errs = {},
          err_n = 0, ticks = 0, probing = false,
          F = { walls = 0, cols_max = 0, offered_reads = 0, offered_inline = 0, offered_side = 0, res_inline = 0, res_side = 0,
                res_end = 0, res_other = 0, res_inline_unbuilt = 0, hits = 0, hits_id = 0, hits_anon = 0, st_inline = 0,
                st_side = 0, st_end = 0, st_other = 0, self_solid = 0, occ_solid = 0, side_free = 0, follow_pending = 0,
                follow_left = 0, follow_stuck = 0, teardown_hits = 0, rows = {} },
          C = { chunks = 0, samples = 0, intervals = 0, ms_total = 0, ms_max = 0, reasons = {}, offers = 0, offers_empty = 0,
                rows = {} } }
   fx.anchor = Region3(Cube3(Point3(lp.x - 3, lp.y, lp.z - 3), Point3(lp.x + 4, lp.y + 1, lp.z + 4)))
   -- each sub-case is set up on its own: a failure is that sub-case's NO_PROOF, never the others'. The two V-1352 walls
   -- are 3 high (no scaffolding at build height 3, constants.json building.build_height.TIER_1); wz is 6 high, so one
   -- lab building also carries scaffolding chunks for V-318.
   for _, a in ipairs({ { 'cel', 'cel', 24, 18, 'x', 3 }, { 'nc', 'nc', 24, -18, 'x', 3 }, { 'wx', 'w', -26, 18, 'x', 3 },
                        { 'wz', 'w', -26, -18, 'z', 6 } }) do
      local ok, e = pcall(_make_wall, unpack(a))
      if not ok then
         _err('wall ' .. a[1], e)
         if fx.walls[a[1]] then fx.walls[a[1]].fatal = 'setup: ' .. tostring(e) end
      end
   end
   _try('roof', _roof_setup)
   fx.iv = radiant.set_realtime_interval('v1352 cell tick', TICK_MS, function()
      if fx then _try('tick', _tick) end
   end)
   local out = { walls = 0, statuses = '' }
   local st = {}
   for key, w in pairs(fx.walls) do
      if w.entity then out.walls = out.walls + 1 end
      st[#st + 1] = key .. '=' .. tostring(w.status or '-')
   end
   table.sort(st)
   out.statuses = table.concat(st, ',')
   out.roof = fx.roof and fx.roof.built or 0
   out.lp = _p(lp)
   out.err = table.concat(fx.errs, ' | ')
   log:always('V1352CELL setup walls=%d roof=%d err=%s', out.walls, out.roof, out.err)
   return out
end

function CMD.state()
   assert(fx, 'not set up')
   local now = _now()
   local out = { t = _dt(fx.t0, now), ticks = fx.ticks, err_n = fx.err_n, err = table.concat(fx.errs, ' | ') }
   _facts1352(out, fx.walls.cel, 'cel_')
   _facts1352(out, fx.walls.nc, 'nc_')
   out.done_1352 = _b(_done_wall1352(fx.walls.cel, now) and _done_wall1352(fx.walls.nc, now))
   _facts1353(out)
   out.done_1353 = _b(not fx.roof or fx.roof.state == 'done' or not fx.roof.citizen)
   local F = fx.F
   for _, k in ipairs({ 'walls', 'cols_max', 'offered_reads', 'offered_inline', 'offered_side', 'res_inline', 'res_side',
                        'res_end', 'res_other', 'res_inline_unbuilt', 'hits', 'hits_id', 'hits_anon', 'st_inline', 'st_side',
                        'st_end', 'st_other', 'self_solid', 'occ_solid', 'side_free', 'follow_pending', 'follow_left',
                        'follow_stuck', 'teardown_hits' }) do
      out['w_' .. k] = F[k]
   end
   out.w_rows = table.concat(F.rows, ' | ')
   local built_all, n_walls, wall_state = true, 0, {}
   for key, w in pairs(fx.walls) do
      n_walls = n_walls + 1
      if not (w.t_complete or w.fatal or not w.entity) then built_all = false end
      wall_state[#wall_state + 1] = string.format('%s:%s%s', key, w.t_complete and 'built' or (w.plan and 'building' or 'planning'),
         w.fatal and (' ' .. tostring(w.fatal)) or '')
   end
   table.sort(wall_state)
   out.walls_state = table.concat(wall_state, '; ')
   out.w_built_all = _b(built_all and n_walls > 0)
   out.done_1354 = _b(((built_all and n_walls > 0) or n_walls == 0) and F.follow_pending == 0)
   local C = fx.C
   local work, open, dead = 0, 0, 0
   for _, r in pairs(fx.chunks) do
      if r.ever_work then work = work + 1 end
      if r.open_t then open = open + 1 end
      if r.dead then dead = dead + 1 end
   end
   local reasons = {}
   for k, v in pairs(C.reasons) do reasons[#reasons + 1] = k .. ':' .. v end
   table.sort(reasons)
   out.c_chunks, out.c_work, out.c_dead, out.c_open_now = C.chunks, work, dead, open
   out.c_samples, out.c_intervals, out.c_ms_total, out.c_ms_max = C.samples, C.intervals, math.floor(C.ms_total), math.floor(C.ms_max)
   out.c_reasons = table.concat(reasons, ',')
   out.c_offers, out.c_offers_empty = C.offers, C.offers_empty
   out.c_rows = table.concat(C.rows, ' | ')
   out.done_318 = _b(built_all or n_walls == 0)
   pcall(function()
      local c4 = require('patches.v904_egress').counters
      local c3 = require('patches.v934_unveilnow').counters
      out.v904_holds, out.v904_clear, out.v904_cap, out.v904_tasked = c4.holds, c4.released_clear, c4.released_cap, c4.tasked
      out.v934_held, out.v934_early, out.v934_stock_first = c3.held, c3.early, c3.stock_first
      out.v906_no_spot, out.v906_requested, out.v906_rescued = _v906().counters.no_spot, _v906().counters.requested, _v906().counters.rescued
   end)
   return out
end

function CMD.cleanup()
   if not fx then return { restored = 1, was_clean = 1 } end
   local out = { restored = 0, buildings = 0, citizens_back = 0, unheld = 0, shadows = 0, terrain = 0, handles = 0, v906_released = 0 }
   local bad = {}
   local function step(name, f)
      local ok, e = pcall(f)
      if not ok then bad[#bad + 1] = name .. ': ' .. tostring(e) end
   end
   step('timers', function()
      if fx.iv then fx.iv:destroy(); fx.iv = nil end
      for _, t in ipairs(fx.timers) do pcall(function() t:destroy() end) end
      fx.timers = {}
      for _, l in ipairs(fx.listeners) do pcall(function() l:destroy() end) end
      fx.listeners = {}
   end)
   step('shadows', function()
      for _, r in pairs(fx.chunks) do
         for _, name in ipairs(r.shadows) do
            if pcall(rawset, r.c, name, nil) then out.shadows = out.shadows + 1 end
         end
         r.shadows = {}
      end
      for _, w in pairs(fx.walls) do
         if w.plan then pcall(rawset, w.plan, 'get_num_nodes', nil) end
      end
   end)
   step('v906', function()
      local V = _v906()
      if fx.spot_orig then
         V.spot = fx.spot_orig
         fx.spot_orig = nil
         V._cell_active = fx.v906_cell or false
      end
   end)
   step('citizens', function()
      local V = _v906()
      local R = fx.roof
      for id, u in pairs(fx.used) do
         if _unhold(u.c) then out.unheld = out.unheld + 1 end
         local st = V._state[id]
         if st and st.handle then
            pcall(function() st.handle:destroy() end)
            V._state[id] = nil
            out.v906_released = out.v906_released + 1
         end
         local p = _pos(u.c)
         local on_roof = R and R.built == 1 and p and p.x >= R.x0 and p.x <= R.x0 + 4 and p.z >= R.z0 and p.z <= R.z0 + 4
         if p and u.origin and (_dy(p) >= 2 or on_roof or not _connected(p)) then
            radiant.entities.move_to(u.c, u.origin)
            out.citizens_back = out.citizens_back + 1
         end
      end
   end)
   step('ladders', function()
      for _, h in ipairs(fx.handles) do
         pcall(function()
            if h:is_valid() then h:destroy(); out.handles = out.handles + 1 end
         end)
      end
      fx.handles = {}
   end)
   step('buildings', function()
      for _, w in pairs(fx.walls) do
         for _, bid in ipairs({ w.bid, w.extra_bid }) do
            if bid and stonehearth.building:get_building(bid) then
               stonehearth.building:destroy_building(bid)
               out.buildings = out.buildings + 1
            end
         end
      end
   end)
   step('terrain', function()
      local R = fx.roof
      if R and R.built == 1 then
         radiant.terrain.subtract_cube(R.cap)
         radiant.terrain.subtract_cube(R.body)
         R.built = 0
         out.terrain = 1
      end
   end)
   out.err = table.concat(bad, ' | ')
   if #bad == 0 then
      out.restored = 1
      fx = nil
   end
   log:always('V1352CELL cleanup restored=%d buildings=%d citizens_back=%d err=%s', out.restored, out.buildings,
      out.citizens_back, out.err)
   return out
end

-- offline checks drive the chunk shadows on the real chunk.lua with modelled regions; the cell never uses this
CELL._offline = { set_fx = function(v) fx = v end, track_chunk = function(w, e, c) return _track_chunk(w, e, c) end,
                  state = function() return CMD.state() end }

function CELL.drive(cmd, arg)
   assert(tostring(cmd) == 'lab', 'v1352_cell: unknown command ' .. tostring(cmd))
   local op = type(arg) == 'table' and tostring(arg.op) or ''
   local f = CMD[op]
   assert(type(f) == 'function', 'v1352_cell: unknown op ' .. op)
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1e9d6636
