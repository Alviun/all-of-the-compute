--[[
   V-190 native finder cell (route aoc:drive_v190 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Everything runs on the engine's own direct path finder and supported region.
     cert      the luabind form of the live constructor, class_info and a fresh finder's five methods; the real
               admission refuses a coroutine.wrap constructor and a Lua wrapper installed in its place (restored after)
     helper    the real terrain helper over a ring of end points around a disposable attacker (terrain, raised and
               sunken points): four-argument calls (a finder per query) against one shared finder, in order
     setup     a disposable citizen promoted to archer with a real bow beside the village
     seek      the effective R600 seek body (MoveToTargetableLocation._find_location through its wrapper) for the
               archer against disposable rabbits in 16 directions and three distances, once with
               V-190 admitted and once without, alternating which runs first; results and constructions compared
     cleanup   the attacker, its bow and the targets are destroyed; V-190's admission state is as before
]]

local Point3 = _radiant.csg.Point3

local CELL = {}
local fx = {}

local function V()
   local m = require 'patches.v600_rangedheight'   -- not a tail call: env.lua resolves the mod from this frame
   return m
end

local function form(f)
   if type(f) ~= 'function' then return type(f) end
   local d = debug.getinfo(f, 'Su')
   return tostring(d.what) .. '/' .. tostring(d.nups)
end

local function same(a, b)
   if a == nil or b == nil then return a == nil and b == nil end
   return a.x == b.x and a.y == b.y and a.z == b.z
end

local function fmt(p) return p and string.format('%d,%d,%d', p.x, p.y, p.z) or 'nil' end

local function landing()
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   assert(o, 'no landing location')
   return o
end

local function terrain_point(x, z)
   local ok, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   return (ok and p) and Point3(p.x, p.y, p.z) or nil
end

function CELL.cert()
   local v = V()
   local out = { ctor_form = form(_radiant.sim.create_direct_path_finder), class_info_form = form(rawget(_G, 'class_info')) }
   out.ctor_native = (v._luabind_native(_radiant.sim.create_direct_path_finder))
   out.class_info_native = (v._luabind_native(rawget(_G, 'class_info')))
   local o = landing()
   local probe = radiant.entities.create_entity('stonehearth:rabbit', { owner = 'animals' })
   fx.probe = probe   -- cleanup destroys it if anything below throws
   radiant.terrain.place_entity(probe, o + Point3(2, 0, 2))
   local finder = _radiant.sim.create_direct_path_finder(probe)
   out.finder_type = type(finder)
   local okc, info = pcall(rawget(_G, 'class_info'), finder)
   out.finder_class = okc and info and tostring(info.name) or ('error ' .. tostring(info))
   local forms = {}
   for _, m in ipairs({ 'set_start_location', 'set_end_location', 'set_allow_incomplete_path', 'set_reversible_path', 'get_path' }) do
      local okm, f = pcall(function() return finder[m] end)
      forms[#forms + 1] = m .. '=' .. (okm and form(f) or 'error')
   end
   out.method_forms = table.concat(forms, ' ')
   local cert_ok, cert_why = v._certify_finder(rawget(_G, 'class_info'), finder)
   out.finder_certified = cert_ok == true
   out.finder_cert_why = tostring(cert_why)
   radiant.entities.destroy_entity(probe)
   fx.probe = nil
   -- the real admission against foreign constructors installed in the live slot, then the live state restored
   local was_on = v._v190_on()
   local live = _radiant.sim.create_direct_path_finder
   local helper = radiant.terrain.get_direct_path_end_point
   local wrapped = coroutine.wrap(function(e) while true do e = coroutine.yield(live(e)) end end)
   _radiant.sim.create_direct_path_finder = wrapped
   local ok1, e1 = pcall(v._admit_v190, helper, wrapped, rawget(_G, 'class_info'))
   local lua_wrap = function(e) return live(e) end
   _radiant.sim.create_direct_path_finder = lua_wrap
   local ok2, e2 = pcall(v._admit_v190, helper, lua_wrap, rawget(_G, 'class_info'))
   _radiant.sim.create_direct_path_finder = live
   out.wrap_refused = not ok1
   out.wrap_err = tostring(e1)
   out.lua_refused = not ok2
   out.lua_err = tostring(e2)
   v._v190_off()
   if was_on then
      local ok3, e3 = pcall(v._admit_v190, helper, live, rawget(_G, 'class_info'))
      out.readmitted = ok3
      out.readmit_err = ok3 and '' or tostring(e3)
   else
      out.readmitted = false
   end
   out.v190_on = v._v190_on()
   out.restored = rawequal(_radiant.sim.create_direct_path_finder, live)
   return out
end

function CELL.setup()
   assert(fx.attacker == nil, 'already set up')
   fx.targets = fx.targets or {}
   local o = landing()
   local base = terrain_point(o.x + 6, o.z + 6)
   assert(base, 'no terrain at the attacker spot')
   -- a disposable citizen promoted to archer with a real bow (V-600's real-consumer carrier, v600real_cell.lua)
   local a = stonehearth.population:get_population('player_1'):create_new_citizen()
   fx.attacker = a
   radiant.terrain.place_entity(a, base)
   a:add_component('stonehearth:job'):promote_to('stonehearth:jobs:archer')
   local _, bow = a:add_component('stonehearth:equipment'):equip_item('stonehearth:weapons:bow')
   fx.bow, fx.base = bow, base
   fx.targets = {}
   return { ok_n = 1, attacker = a:get_id(), base = fmt(base),
            weapon = tostring(stonehearth.combat:get_main_weapon(a) and stonehearth.combat:get_main_weapon(a):get_uri()) }
end

function CELL.helper()
   assert(fx.attacker, 'no attacker')
   local a, from = fx.attacker, radiant.entities.get_world_location(fx.attacker)
   local helper = radiant.terrain.get_direct_path_end_point
   local pts = {}
   for _, r in ipairs({ 3, 7, 12, 18 }) do
      for k = 0, 7 do
         local ang = k * math.pi / 4
         local p = terrain_point(math.floor(from.x + r * math.cos(ang) + 0.5), math.floor(from.z + r * math.sin(ang) + 0.5))
         if p then
            pts[#pts + 1] = p
            if r == 7 then
               pts[#pts + 1] = Point3(p.x, p.y + 6, p.z)    -- raised: no standable point there
               pts[#pts + 1] = Point3(p.x, p.y - 4, p.z)    -- sunken: inside the ground
            end
         end
      end
   end
   local stock = {}
   for i, p in ipairs(pts) do stock[i] = helper(from, p, a, true) end
   local finder = _radiant.sim.create_direct_path_finder(a)
   local equal, differ, nils, moved = 0, {}, 0, 0
   for i, p in ipairs(pts) do
      local r = helper(from, p, a, true, finder)
      if same(r, stock[i]) then equal = equal + 1 else differ[#differ + 1] = i .. ':' .. fmt(stock[i]) .. '/' .. fmt(r) end
      if r == nil then nils = nils + 1 elseif not same(r, from) then moved = moved + 1 end
   end
   return { ok_n = 1, queries = #pts, equal = equal, differ = table.concat(differ, ' '), nils = nils, moved = moved }
end

function CELL.seek()
   assert(fx.attacker, 'no attacker')
   local v = V()
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.combat.move_to_targetable_location_action')
   local M = factory and factory._base_action
   assert(M and type(M._find_location) == 'function', 'MoveToTargetableLocation not reachable')
   local was_on = v._v190_on()
   assert(was_on, 'V-190 is not admitted in this leg (fix leg runs with v190_fix on)')
   local live = _radiant.sim.create_direct_path_finder
   local helper = radiant.terrain.get_direct_path_end_point
   local c = v.counters
   local from = fx.base
   local calls, equal, found, multi, created_fix, created_ctl, reused = 0, 0, 0, 0, 0, 0, 0
   local differ = {}
   v._cell_active = true
   local ok, err = pcall(function()
      for _, r in ipairs({ 10, 20, 34 }) do
         for k = 0, 15 do
            local ang = k * math.pi / 8
            local p = terrain_point(math.floor(from.x + r * math.cos(ang) + 0.5), math.floor(from.z + r * math.sin(ang) + 0.5))
            if p then
               local t = radiant.entities.create_entity('stonehearth:rabbit', { owner = 'animals' })
               radiant.terrain.place_entity(t, p)
               fx.targets[#fx.targets + 1] = t
               local function run_on()
                  local c0, r0 = c.v190_created, c.v190_cell_reused
                  local res = M._find_location(M, fx.attacker, t)
                  return res, c.v190_created - c0, c.v190_cell_reused - r0
               end
               local function run_off()
                  v._v190_off()
                  local c0 = c.v190_created
                  local res = M._find_location(M, fx.attacker, t)
                  local made = c.v190_created - c0
                  v._admit_v190(helper, live, rawget(_G, 'class_info'))
                  return res, made
               end
               local ron, mon, ru, roff, moff
               if (calls % 2) == 0 then
                  ron, mon, ru = run_on(); roff, moff = run_off()
               else
                  roff, moff = run_off(); ron, mon, ru = run_on()
               end
               calls = calls + 1
               created_fix, created_ctl, reused = created_fix + mon, created_ctl + moff, reused + ru
               if ru > 0 then multi = multi + 1 end
               if same(ron, roff) then equal = equal + 1 else differ[#differ + 1] = calls .. ':' .. fmt(roff) .. '/' .. fmt(ron) end
               if roff ~= nil then found = found + 1 end
            end
         end
      end
   end)
   v._cell_active = false
   if not v._v190_on() then pcall(v._admit_v190, helper, live, rawget(_G, 'class_info')) end
   assert(ok, tostring(err))
   return { ok_n = 1, calls = calls, equal = equal, differ = table.concat(differ, ' '), found = found, multi_query_calls = multi,
            created_fix = created_fix, created_control = created_ctl, reused = reused, uncertified = c.v190_uncertified,
            v190_on = v._v190_on() }
end

-- V-798: how much of one ranged seek is the supported-region build. For the archer against 48 rabbits (16 directions,
-- three distances, as seek) it times, in batches of REPS, the whole effective _find_location, the region build alone
-- with the body's own inputs (the leash or the sight radius around the archer, _get_search_cube with max height 5,
-- the supported region of the y-extruded cube) and the six slice intersections with their closest points on that
-- region. Read-only: the rabbits and the archer are the cell's own; nothing is cached or written.
function CELL.region_share(arg)
   assert(fx.attacker, 'no attacker')
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.combat.move_to_targetable_location_action')
   local M = factory and factory._base_action
   assert(M and type(M._find_location) == 'function' and type(M._get_search_cube) == 'function', 'MoveToTargetableLocation not reachable')
   local Cube3, Region3 = _radiant.csg.Cube3, _radiant.csg.Region3
   local REPS = (arg and tonumber(arg.reps)) or 10
   -- lib.host_clock (the host's microsecond wall clock, certified once with a bounded spin): the server's
   -- radiant.get_realtime is the game clock and does not move inside one synchronous call, and os is not in this env.
   local HC = require 'lib.host_clock'
   assert(HC.certify(), 'host clock unavailable: ' .. tostring(HC.reason()))
   local now = function() return HC.now_us() / 1e6 end
   local step = (HC.resolution_us() or 0) / 1e6
   local a = fx.attacker
   local from = fx.base
   local leash = stonehearth.combat:get_leash_data(a) or {}
   local center, movement_range = leash.center, leash.range
   if not center then center, movement_range = radiant.entities.get_world_location(a), stonehearth.terrain:get_sight_radius() end
   local function region()
      local cube = M:_get_search_cube(a, center, movement_range, 5)
      return _physics:get_supported_region(Region3(cube:extruded('y', 1, 0)), 0):translated(Point3.unit_y)
   end
   local whole, build, slices, calls, found = 0, 0, 0, 0, 0
   local area, cubes = 0, 0
   for _, r in ipairs({ 10, 20, 34 }) do
      for k = 0, 15 do
         local ang = k * math.pi / 8
         local p = terrain_point(math.floor(from.x + r * math.cos(ang) + 0.5), math.floor(from.z + r * math.sin(ang) + 0.5))
         if p then
            local t = radiant.entities.create_entity('stonehearth:rabbit', { owner = 'animals' })
            radiant.terrain.place_entity(t, p)
            fx.targets[#fx.targets + 1] = t
            local tl = radiant.entities.get_world_location(t)
            local t0 = now()
            local res
            for _ = 1, REPS do res = M._find_location(M, a, t) end
            local t1 = now()
            local sr
            for _ = 1, REPS do sr = region() end
            local t2 = now()
            local b = sr:get_bounds()
            local slice = Cube3(b.min, Point3(b.max.x, b.min.y + 1, b.max.z))
            for _ = 1, REPS do
               for y = 5, 0, -1 do
                  local cr = sr:intersect_region(Region3(slice:translated(Point3(0, y, 0))))
                  if not cr:empty() then cr:get_closest_point(tl) end
               end
            end
            local t3 = now()
            whole, build, slices = whole + (t1 - t0), build + (t2 - t1), slices + (t3 - t2)
            calls = calls + 1
            if res ~= nil then found = found + 1 end
            area = area + sr:get_area()
            local okr, nr = pcall(function() return sr:get_num_rects() end)
            cubes = cubes + (okr and tonumber(nr) or 0)
         end
      end
   end
   local us = function(s) return math.floor(s * 1e6 / math.max(1, calls * REPS) + 0.5) end
   return { ok_n = 1, calls = calls, reps = REPS, found = found, movement_range = movement_range, leashed = leash.center ~= nil,
            clock_step_us = math.floor(step * 1e6 * 1000 + 0.5) / 1000,
            whole_us = us(whole), region_us = us(build), slices_us = us(slices),
            region_pct = calls > 0 and math.floor(1000 * build / math.max(1e-12, whole) + 0.5) / 10 or -1,
            mean_area = calls > 0 and math.floor(area / calls) or 0, mean_rects = calls > 0 and math.floor(cubes / calls) or 0 }
end

-- V-798 research (CR-881): can the supported region be built only around the target and still give, per level, the
-- same closest point as the body's region over the whole sight-radius cube? For each target and each of the six levels
-- (from the region's lowest y up five) it compares the body's closest point with the one found in a window around the
-- target, cut to that level, that doubles (4, 8, 16 blocks) until the point lies well inside it; a window that would
-- grow past WMAX gives way to the whole region, built once per target and used for the remaining levels. A closest
-- point with another cell at the same distance is a tie (the whole region decides it in a product form). The slice
-- origin is checked against a one-column query under the archer. arg.dx/dz move the archer first (open ground).
function CELL.region_window(arg)
   assert(fx.attacker, 'no attacker')
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.combat.move_to_targetable_location_action')
   local M = factory and factory._base_action
   assert(M and type(M._get_search_cube) == 'function', 'MoveToTargetableLocation not reachable')
   local Cube3, Region3 = _radiant.csg.Cube3, _radiant.csg.Region3
   local HC = require 'lib.host_clock'
   assert(HC.certify(), 'host clock unavailable: ' .. tostring(HC.reason()))
   local now = function() return HC.now_us() / 1e6 end
   local WMAX = (arg and tonumber(arg.wmax)) or 16
   local a = fx.attacker
   local from = fx.base
   local dx, dz = (arg and tonumber(arg.dx)) or 0, (arg and tonumber(arg.dz)) or 0
   if dx ~= 0 or dz ~= 0 then
      local q = terrain_point(math.floor(from.x + dx), math.floor(from.z + dz))
      assert(q, 'no terrain at the shifted spot')
      radiant.terrain.place_entity_at_exact_location(a, q)
      from = q
   end
   local center = radiant.entities.get_world_location(a)
   local movement_range = stonehearth.terrain:get_sight_radius()
   local cube = M:_get_search_cube(a, center, movement_range, 5)
   local function supported(c) return _physics:get_supported_region(Region3(c:extruded('y', 1, 0)), 0):translated(Point3.unit_y) end
   local function key(p) return p and string.format('%d,%d,%d', p.x, p.y, p.z) or 'none' end
   local function d2(p, q) local x, y, z = p.x - q.x, p.y - q.y, p.z - q.z; return x * x + y * y + z * z end
   local targets, same, differ, origin_same, levels, empty_levels = 0, 0, {}, 0, 0, 0
   local t_full, t_win, windows, fallbacks, ties, tie_differ = 0, 0, 0, 0, 0, 0
   for _, r in ipairs({ 10, 20, 34 }) do
      for k = 0, 15 do
         local ang = k * math.pi / 8
         local p = terrain_point(math.floor(from.x + r * math.cos(ang) + 0.5), math.floor(from.z + r * math.sin(ang) + 0.5))
         if p then
            local tg = radiant.entities.create_entity('stonehearth:rabbit', { owner = 'animals' })
            radiant.terrain.place_entity(tg, p)
            fx.targets[#fx.targets + 1] = tg
            local tl = radiant.entities.get_world_location(tg)
            targets = targets + 1
            -- the body's way
            local s0 = now()
            local sr = supported(cube)
            local b = sr:get_bounds()
            local slice = Cube3(b.min, Point3(b.max.x, b.min.y + 1, b.max.z))
            local full = {}
            for y = 5, 0, -1 do
               local cr = sr:intersect_region(Region3(slice:translated(Point3(0, y, 0))))
               full[y] = (not cr:empty()) and cr:get_closest_point(tl) or nil
            end
            local s1 = now()
            -- the window way
            local cx, cy, cz = math.floor(center.x), math.floor(center.y), math.floor(center.z)
            local col = supported(Cube3(Point3(cx, cy, cz), Point3(cx + 1, cy + 1, cz + 1)))
            local origin = (not col:empty()) and cy or nil
            local win, tied = {}, {}
            local whole = nil
            if origin ~= nil then
               local tx, tz = math.floor(tl.x), math.floor(tl.z)
               for y = 5, 0, -1 do
                  local ly = origin + y
                  local found, decided = nil, false
                  if whole == nil then
                     local w = 4
                     while w <= WMAX do
                        local lo = Point3(math.max(cube.min.x, tx - w), ly, math.max(cube.min.z, tz - w))
                        local hi = Point3(math.min(cube.max.x, tx + w + 1), ly + 1, math.min(cube.max.z, tz + w + 1))
                        windows = windows + 1
                        local covers = lo.x <= cube.min.x and lo.z <= cube.min.z and hi.x >= cube.max.x and hi.z >= cube.max.z
                        if lo.x < hi.x and lo.z < hi.z then
                           local wr = supported(Cube3(lo, hi)):intersect_region(Region3(Cube3(lo, hi)))
                           if not wr:empty() then
                              local cp = wr:get_closest_point(tl)
                              local ex, ez = cp.x - tl.x, cp.z - tl.z
                              if covers or math.sqrt(ex * ex + ez * ez) <= w - 1 then
                                 local rest = Region3(wr)
                                 rest:subtract_point(cp)
                                 if not rest:empty() and math.abs(d2(rest:get_closest_point(tl), tl) - d2(cp, tl)) < 1e-9 then
                                    tied[y] = true
                                    ties = ties + 1
                                 end
                                 found, decided = cp, true
                                 break
                              end
                           elseif covers then
                              decided = true
                              break
                           end
                        end
                        w = w * 2
                     end
                  end
                  if not decided then
                     if whole == nil then
                        whole = supported(cube)
                        fallbacks = fallbacks + 1
                     end
                     local wb = whole:get_bounds()
                     local ws = Cube3(Point3(wb.min.x, ly, wb.min.z), Point3(wb.max.x, ly + 1, wb.max.z))
                     local cr = whole:intersect_region(Region3(ws))
                     found = (not cr:empty()) and cr:get_closest_point(tl) or nil
                  end
                  win[y] = found
               end
            end
            local s2 = now()
            t_full, t_win = t_full + (s1 - s0), t_win + (s2 - s1)
            if origin == b.min.y then origin_same = origin_same + 1 end
            local all = origin == b.min.y
            for y = 5, 0, -1 do
               levels = levels + 1
               if full[y] == nil then empty_levels = empty_levels + 1 end
               if key(full[y]) ~= key(win[y]) then
                  if tied[y] then tie_differ = tie_differ + 1 else all = false end
                  if #differ < 8 then differ[#differ + 1] = string.format('t%d/y%d:%s~%s%s', targets, y, key(full[y]), key(win[y]), tied[y] and '(tie)' or '') end
               end
            end
            if all then same = same + 1 end
         end
      end
   end
   local us = function(s) return math.floor(s * 1e6 / math.max(1, targets) + 0.5) end
   return { ok_n = 1, targets = targets, same = same, levels = levels, empty_levels = empty_levels, origin_same = origin_same,
            differ = table.concat(differ, ' '), full_us = us(t_full), window_us = us(t_win), windows = windows, fallbacks = fallbacks,
            ties = ties, tie_differ = tie_differ, center = string.format('%d,%d,%d', math.floor(center.x), math.floor(center.y), math.floor(center.z)),
            movement_range = movement_range, wmax = WMAX }
end

-- V-798 research, the hybrid (CR-881 follow-up): each level first tries a window around the target (4 and 8 blocks,
-- cut to the level); the levels it cannot prove are built in one band over the whole cube's area, only from the lowest
-- to the highest of them, and each is read from that band. Compared with the body's region per level and timed. Also
-- times bands of the whole area alone (the dense ground level, the five above it, all seven) to see what the native
-- build's cost follows. arg.dx/dz move the archer first.
function CELL.region_hybrid(arg)
   assert(fx.attacker, 'no attacker')
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.combat.move_to_targetable_location_action')
   local M = factory and factory._base_action
   assert(M and type(M._get_search_cube) == 'function', 'MoveToTargetableLocation not reachable')
   local Cube3, Region3 = _radiant.csg.Cube3, _radiant.csg.Region3
   local HC = require 'lib.host_clock'
   assert(HC.certify(), 'host clock unavailable: ' .. tostring(HC.reason()))
   local now = function() return HC.now_us() / 1e6 end
   local WMAX = (arg and tonumber(arg.wmax)) or 8
   local a = fx.attacker
   local from = fx.base
   local dx, dz = (arg and tonumber(arg.dx)) or 0, (arg and tonumber(arg.dz)) or 0
   if dx ~= 0 or dz ~= 0 then
      local q = terrain_point(math.floor(from.x + dx), math.floor(from.z + dz))
      assert(q, 'no terrain at the shifted spot')
      radiant.terrain.place_entity_at_exact_location(a, q)
      from = q
   end
   local center = radiant.entities.get_world_location(a)
   local movement_range = stonehearth.terrain:get_sight_radius()
   local cube = M:_get_search_cube(a, center, movement_range, 5)
   local function supported(c) return _physics:get_supported_region(Region3(c:extruded('y', 1, 0)), 0):translated(Point3.unit_y) end
   local function level_of(region, ly)
      local cr = region:intersect_region(Region3(Cube3(Point3(cube.min.x, ly, cube.min.z), Point3(cube.max.x, ly + 1, cube.max.z))))
      return cr
   end
   local function key(p) return p and string.format('%d,%d,%d', p.x, p.y, p.z) or 'none' end
   local function d2(p, q) local x, y, z = p.x - q.x, p.y - q.y, p.z - q.z; return x * x + y * y + z * z end
   local cx, cy, cz = math.floor(center.x), math.floor(center.y), math.floor(center.z)
   -- what the native build costs: bands over the whole area
   local function band(lo, hi) return Cube3(Point3(cube.min.x, cy + lo, cube.min.z), Point3(cube.max.x, cy + hi + 1, cube.max.z)) end
   local REPS = 5
   local function time_band(c)
      local s = now()
      local r
      for _ = 1, REPS do r = supported(c) end
      return math.floor((now() - s) * 1e6 / REPS + 0.5), r:get_area()
   end
   local t_all, a_all = time_band(cube)
   local t_ground, a_ground = time_band(band(0, 0))
   local t_upper, a_upper = time_band(band(1, 5))
   local t_one_up, a_one_up = time_band(band(3, 3))
   local targets, same, differ, origin_same, levels = 0, 0, {}, 0, 0
   local t_full, t_hyb, windows, banded, band_levels, ties = 0, 0, 0, 0, 0, 0
   for _, r in ipairs({ 10, 20, 34 }) do
      for k = 0, 15 do
         local ang = k * math.pi / 8
         local p = terrain_point(math.floor(from.x + r * math.cos(ang) + 0.5), math.floor(from.z + r * math.sin(ang) + 0.5))
         if p then
            local tg = radiant.entities.create_entity('stonehearth:rabbit', { owner = 'animals' })
            radiant.terrain.place_entity(tg, p)
            fx.targets[#fx.targets + 1] = tg
            local tl = radiant.entities.get_world_location(tg)
            targets = targets + 1
            local s0 = now()
            local sr = supported(cube)
            local b = sr:get_bounds()
            local slice = Cube3(b.min, Point3(b.max.x, b.min.y + 1, b.max.z))
            local full = {}
            for y = 5, 0, -1 do
               local cr = sr:intersect_region(Region3(slice:translated(Point3(0, y, 0))))
               full[y] = (not cr:empty()) and cr:get_closest_point(tl) or nil
            end
            local s1 = now()
            local col = supported(Cube3(Point3(cx, cy, cz), Point3(cx + 1, cy + 1, cz + 1)))
            local origin = (not col:empty()) and cy or nil
            local hyb, open = {}, {}
            if origin ~= nil then
               local tx, tz = math.floor(tl.x), math.floor(tl.z)
               for y = 5, 0, -1 do
                  local ly = origin + y
                  local decided = false
                  local w = 4
                  while w <= WMAX do
                     local lo = Point3(math.max(cube.min.x, tx - w), ly, math.max(cube.min.z, tz - w))
                     local hi = Point3(math.min(cube.max.x, tx + w + 1), ly + 1, math.min(cube.max.z, tz + w + 1))
                     windows = windows + 1
                     local covers = lo.x <= cube.min.x and lo.z <= cube.min.z and hi.x >= cube.max.x and hi.z >= cube.max.z
                     if lo.x < hi.x and lo.z < hi.z then
                        local wr = supported(Cube3(lo, hi)):intersect_region(Region3(Cube3(lo, hi)))
                        if not wr:empty() then
                           local cp = wr:get_closest_point(tl)
                           local ex, ez = cp.x - tl.x, cp.z - tl.z
                           if covers or math.sqrt(ex * ex + ez * ez) <= w - 1 then
                              local rest = Region3(wr)
                              rest:subtract_point(cp)
                              if not rest:empty() and math.abs(d2(rest:get_closest_point(tl), tl) - d2(cp, tl)) < 1e-9 then ties = ties + 1 end
                              hyb[y], decided = cp, true
                              break
                           end
                        elseif covers then
                           decided = true
                           break
                        end
                     end
                     w = w * 2
                  end
                  if not decided then open[#open + 1] = y end
               end
               if #open > 0 then
                  local lo_y, hi_y = open[#open], open[1]
                  local br = supported(Cube3(Point3(cube.min.x, origin + lo_y, cube.min.z), Point3(cube.max.x, origin + hi_y + 1, cube.max.z)))
                  banded = banded + 1
                  for _, y in ipairs(open) do
                     band_levels = band_levels + 1
                     local cr = level_of(br, origin + y)
                     hyb[y] = (not cr:empty()) and cr:get_closest_point(tl) or nil
                  end
               end
            end
            local s2 = now()
            t_full, t_hyb = t_full + (s1 - s0), t_hyb + (s2 - s1)
            if origin == b.min.y then origin_same = origin_same + 1 end
            local all = origin == b.min.y
            for y = 5, 0, -1 do
               levels = levels + 1
               if key(full[y]) ~= key(hyb[y]) then
                  all = false
                  if #differ < 8 then differ[#differ + 1] = string.format('t%d/y%d:%s~%s', targets, y, key(full[y]), key(hyb[y])) end
               end
            end
            if all then same = same + 1 end
         end
      end
   end
   local us = function(s) return math.floor(s * 1e6 / math.max(1, targets) + 0.5) end
   return { ok_n = 1, targets = targets, same = same, levels = levels, origin_same = origin_same, differ = table.concat(differ, ' '),
            full_us = us(t_full), hybrid_us = us(t_hyb), windows = windows, banded = banded, band_levels = band_levels, ties = ties,
            band_all_us = t_all, band_ground_us = t_ground, band_upper_us = t_upper, band_one_up_us = t_one_up,
            area_all = a_all, area_ground = a_ground, area_upper = a_upper, area_one_up = a_one_up,
            center = string.format('%d,%d,%d', cx, cy, cz), wmax = WMAX }
end

-- V-798 (tools/cells/v798.ps1): the effective _find_location (V-600's body) for the archer against 48 rabbits with
-- V-798 on and off in turn (alternating order), on the real engine: the same location every time, how often V-798
-- answered without the whole region, and the time of each. arg.dx/dz move the archer first.
function CELL.seek_v798(arg)
   assert(fx.attacker, 'no attacker')
   local v = V()
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.combat.move_to_targetable_location_action')
   local M = factory and factory._base_action
   assert(M and type(M._find_location) == 'function', 'MoveToTargetableLocation not reachable')
   assert(v.v798 == true, 'V-798 is not installed in this leg')
   local HC = require 'lib.host_clock'
   assert(HC.certify(), 'host clock unavailable: ' .. tostring(HC.reason()))
   local now = function() return HC.now_us() / 1e6 end
   local a = fx.attacker
   local from = fx.base
   local dx, dz = (arg and tonumber(arg.dx)) or 0, (arg and tonumber(arg.dz)) or 0
   if dx ~= 0 or dz ~= 0 then
      local q = terrain_point(math.floor(from.x + dx), math.floor(from.z + dz))
      assert(q, 'no terrain at the shifted spot')
      radiant.terrain.place_entity_at_exact_location(a, q)
      from = q
   end
   local c = v.counters
   local s0, b0, n0, t0, w0 = c.v798_seeks, c.v798_banded, c.v798_no_origin, c.v798_ties, c.v798_windows
   local calls, equal, found, differ = 0, 0, 0, {}
   local t_on, t_off = 0, 0
   v._cell_active = true
   local ok, err = pcall(function()
      for _, r in ipairs({ 10, 20, 34 }) do
         for k = 0, 15 do
            local ang = k * math.pi / 8
            local p = terrain_point(math.floor(from.x + r * math.cos(ang) + 0.5), math.floor(from.z + r * math.sin(ang) + 0.5))
            if p then
               local t = radiant.entities.create_entity('stonehearth:rabbit', { owner = 'animals' })
               radiant.terrain.place_entity(t, p)
               fx.targets[#fx.targets + 1] = t
               local function run(on)
                  v.v798 = on
                  local s = now()
                  local res = M._find_location(M, a, t)
                  local d = now() - s
                  v.v798 = true
                  return res, d
               end
               local ron, roff, don, doff
               if (calls % 2) == 0 then
                  ron, don = run(true); roff, doff = run(false)
               else
                  roff, doff = run(false); ron, don = run(true)
               end
               calls = calls + 1
               t_on, t_off = t_on + don, t_off + doff
               if same(ron, roff) then equal = equal + 1 else differ[#differ + 1] = calls .. ':' .. fmt(roff) .. '/' .. fmt(ron) end
               if roff ~= nil then found = found + 1 end
            end
         end
      end
   end)
   v._cell_active = false
   v.v798 = true
   assert(ok, tostring(err))
   local us = function(s) return math.floor(s * 1e6 / math.max(1, calls) + 0.5) end
   return { ok_n = 1, calls = calls, equal = equal, found = found, differ = table.concat(differ, ' '),
            seeks = c.v798_seeks - s0, banded = c.v798_banded - b0, no_origin = c.v798_no_origin - n0, ties = c.v798_ties - t0,
            windows = c.v798_windows - w0, on_us = us(t_on), off_us = us(t_off),
            center = string.format('%d,%d,%d', math.floor(from.x), math.floor(from.y), math.floor(from.z)) }
end

function CELL.cleanup()
   local n = 0
   for _, t in ipairs(fx.targets or {}) do
      if t:is_valid() then radiant.entities.destroy_entity(t); n = n + 1 end
   end
   if fx.attacker and fx.attacker:is_valid() then radiant.entities.destroy_entity(fx.attacker); n = n + 1 end
   if fx.bow and fx.bow:is_valid() then radiant.entities.destroy_entity(fx.bow); n = n + 1 end
   if fx.probe and fx.probe:is_valid() then radiant.entities.destroy_entity(fx.probe); n = n + 1 end
   fx = {}
   return { ok_n = 1, destroyed_n = n }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v190_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b5fb02bc
