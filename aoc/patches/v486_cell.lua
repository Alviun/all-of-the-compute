--[[
   V-486 natural carrier on demand (route aoc:drive_v486 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). The player finding: a worker short of stone for a build mines ONE block, hauls
   that stone into the build and returns for the next block. The cell builds that situation with real systems only:
   every stone resource the player owns (loose, stockpiled or in a container; carried stone is counted, not touched)
   and every loose one near the village is destroyed, the village's own mining zones are disabled (the player's
   toggle; re-enabled at cleanup) so the build can only be fed by the cell's zone, a cobblestone wall is designed and
   ordered through Build2's real path (BuildingService:_create_new_building, add_wall_command, build -- the V-679
   fixture form), and a real mining zone is placed where the rock layer lies shallow and dug through it
   (stonehearth.mining:dig_region). The village workers then do what they do; minethrash_diag (gate minethrash_diag,
   diagnostics only) books every dig run, external stop and the first successful task start of the same worker after
   it. Nothing here drives an AI decision.
     setup{dx,dz,len,height,into_rock,max_rock_depth,radius}
                 clear stone, disable village zones, wall + build, rock zone; the wall's stone cost
     mark        counter baseline (after the zone toggles have settled)
     state       minethrash counter deltas since mark, building status, remaining stone cost, stone the player owns
     cleanup     re-enable the village zones, destroy the cell's zone and the building
   G-985 pilot (the fixture above is parked after two carrier failures):
     pilot_setup{mode='starved'|'stocked',stone,radius,min_rock}
                 one lone worker (every other citizen's mine/build/haul off), village zones off, no stone anywhere, a
                 verified contiguous rock face with a zone, a `stone`-cost wall beside it; stocked lays `stone` hunks first
     pilot_mark / pilot_state / pilot_cleanup   as mark/state/cleanup, plus the work orders restored
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local WALL = 'stonehearth:build:brushes:wall:cobblestone_wall'
local SESSION = { player_id = 'player_1' }
local fx = {}

local function _origin()
   local t = stonehearth.town:get_town('player_1')
   local o = t and t:get_landing_location()
   assert(o, 'no player_1 landing location')
   return o
end

local function _ground(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

local function _resp()
   local r = {}
   function r:resolve(o) self.result = o end
   function r:reject(o) self.rejected = o end
   return r
end

local function _cmd(name, ...)
   local r = _resp()
   stonehearth.building:do_command(SESSION, r, name, ...)
   assert(not r.rejected, name .. ' rejected: ' .. tostring(r.rejected))
   return r.result
end

local function _is_stone(e)
   local ok, yes = pcall(function() return radiant.entities.is_material(e, 'stone resource') end)
   if ok and yes then return true end
   local ok2, uri = pcall(function() return e:get_uri() end)
   return ok2 and type(uri) == 'string' and uri:find('resources:stone', 1, true) ~= nil
end

local function _carried(e)
   local ok, yes = pcall(function()
      local p = radiant.entities.get_parent(e)
      return p ~= nil and p:get_component('stonehearth:carry_block') ~= nil
   end)
   return ok and yes
end

-- stone resources the player's inventory tracks (stockpiles, containers, loose): { free, carried }
local function _owned_stone(destroy)
   local free, carried, destroyed = 0, 0, 0
   local inv = stonehearth.inventory:get_inventory('player_1')
   local items = {}
   for _, e in pairs(inv and inv._sv._items or {}) do items[#items + 1] = e end
   for _, e in ipairs(items) do
      if e and e:is_valid() and _is_stone(e) then
         if _carried(e) then carried = carried + 1
         elseif destroy then radiant.entities.destroy_entity(e); destroyed = destroyed + 1
         else free = free + 1 end
      end
   end
   return free, carried, destroyed
end

local function _diag()
   local ok, M = pcall(function()
      local m = require('patches.minethrash_diag')
      return m
   end)
   return ok and type(M) == 'table' and M.counters ~= nil and M or nil
end

local function _stone_cost()
   local total, parts = 0, {}
   pcall(function()
      local c = stonehearth.building:get_building(fx.building):get_component('stonehearth:build2:building')
      for m, n in pairs(c._sv.resource_cost or {}) do
         if type(n) == 'number' and n > 0 then
            parts[#parts + 1] = tostring(m) .. '=' .. tostring(n)
            if tostring(m):find('stone', 1, true) then total = total + n end
         end
      end
   end)
   table.sort(parts)
   return total, table.concat(parts, ';')
end

local function _kind_at(x, y, z)
   local ok, tag = pcall(radiant.terrain.get_block_tag_at, Point3(x, y, z))
   if not ok or not tag then return nil end
   return radiant.terrain.get_block_kind_from_tag(tag)
end

-- depth below the surface block where the first rock block of this column lies (1 = the surface block is rock)
local function _rock_depth(x, z, max_depth)
   local okg, top = pcall(_ground, x, z)
   if not okg then return nil, nil end
   for d = 1, max_depth do
      if _kind_at(x, top.y - d, z) == 'rock' then return top, d end
   end
   return top, nil
end

function CELL.setup(arg)
   assert(fx.building == nil, 'carrier already armed; cleanup first')
   local o = _origin()
   local M = _diag()
   -- the pre-setup village run exhausted the row cap in the first attempt; counters were exact regardless
   if M then fx.old_cap = M.LOG_CAP; M.LOG_CAP = 400 end
   -- 1. no stone except what the cell's zone produces: owned stone destroyed (inventory removes it from its
   --    storage), loose stone near the village destroyed, carried stone counted
   local _, carried, destroyed = _owned_stone(true)
   local removed = 0
   local area = Cube3(Point3(o.x - 90, o.y - 40, o.z - 90), Point3(o.x + 91, o.y + 60, o.z + 91))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(area)) do
      if e:is_valid() and _is_stone(e) then
         radiant.entities.destroy_entity(e)
         removed = removed + 1
      end
   end
   -- 2. the village's own mining zones off (the player's toggle), remembered for cleanup
   fx.disabled = {}
   local big = Cube3(Point3(o.x - 150, o.y - 80, o.z - 150), Point3(o.x + 151, o.y + 80, o.z + 151))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(big)) do
      local mz = e:is_valid() and e:get_component('stonehearth:mining_zone')
      if mz and radiant.entities.get_player_id(e) == 'player_1' and mz:get_enabled() then
         mz:set_enabled(false)
         fx.disabled[#fx.disabled + 1] = e
      end
   end
   -- 3. the wall, ordered
   local base = _ground(o.x + (tonumber(arg and arg.dx) or 20), o.z + (tonumber(arg and arg.dz) or 20))
   local len = tonumber(arg and arg.len) or 7
   local height = tonumber(arg and arg.height) or 2
   fx.building = stonehearth.building:_create_new_building('player_1')
   fx.wall = _cmd('add_wall_command', fx.building, { x = base.x, y = base.y, z = base.z }, { x = base.x + len, y = base.y, z = base.z }, height, WALL, nil)
   local status = stonehearth.building:build(fx.building)
   local stone, cost = _stone_cost()
   -- 4. a 4x4 mining zone where rock lies shallow near the wall (first attempt: 8 blocks straight down beside the
   --    wall were all soil), dug `into_rock` layers into it
   local max_depth = tonumber(arg and arg.max_rock_depth) or 8
   local into = tonumber(arg and arg.into_rock) or 3
   local radius = tonumber(arg and arg.radius) or 48
   local best
   for r = 4, radius, 2 do
      for dx = -r, r, 2 do
         for _, dz in ipairs({ -r, r }) do
            for _, p in ipairs({ { base.x + dx, base.z + dz }, { base.x + dz, base.z + dx } }) do
               local top, d = _rock_depth(p[1], p[2], max_depth)
               if d and (not best or d < best.d) then best = { x = p[1], z = p[2], top = top, d = d } end
            end
         end
      end
      if best and best.d <= 3 then break end
   end
   assert(best, 'no rock within ' .. max_depth .. ' blocks of the surface inside radius ' .. radius)
   local bottom = best.top.y - best.d - into + 1
   local region = Region3(Cube3(Point3(best.x, bottom, best.z), Point3(best.x + 4, best.top.y, best.z + 4)))
   fx.zone = stonehearth.mining:dig_region('player_1', region)
   assert(fx.zone and fx.zone:is_valid(), 'dig_region returned no zone')
   local rock_blocks, other_blocks = 0, 0
   for x = best.x, best.x + 3 do
      for z = best.z, best.z + 3 do
         for y = bottom, best.top.y - 1 do
            local kind = _kind_at(x, y, z)
            if kind == 'rock' then rock_blocks = rock_blocks + 1 elseif kind then other_blocks = other_blocks + 1 end
         end
      end
   end
   local free_after = _owned_stone(false)
   return { destroyed_owned_stone = destroyed, carried_stone = carried, removed_loose_stone = removed,
      free_stone_after = free_after, zones_disabled = #fx.disabled, building = tostring(fx.building), wall = tostring(fx.wall),
      plan_status = tostring(status), stone_cost = stone, cost = cost, zone = tostring(fx.zone),
      zone_at = string.format('%d,%d', best.x - base.x, best.z - base.z), zone_top = best.top.y, rock_depth = best.d,
      zone_rock_blocks = rock_blocks, zone_other_blocks = other_blocks, log_cap = M and M.LOG_CAP or -1 }
end

function CELL.mark(arg)
   local M = _diag()
   fx.base = {}
   if M then for k, v in pairs(M.counters) do fx.base[k] = v end end
   return { marked = M ~= nil }
end

function CELL.state(arg)
   local out = {}
   local M = _diag()
   out.diag = M ~= nil
   if M then for k, v in pairs(M.counters) do out['mt_' .. k] = v - ((fx.base or {})[k] or 0) end end
   out.stone_cost, out.cost = _stone_cost()
   pcall(function()
      local c = stonehearth.building:get_building(fx.building):get_component('stonehearth:build2:building')
      out.building_status = tostring(c:get_building_status())
   end)
   out.zone_valid = fx.zone ~= nil and fx.zone:is_valid()
   out.free_stone, out.carried_stone = _owned_stone(false)
   return out
end

function CELL.cleanup(arg)
   local zone, building, enabled = false, false, 0
   if fx.zone and fx.zone:is_valid() then zone = pcall(radiant.entities.destroy_entity, fx.zone) end
   if fx.building then building = pcall(function() stonehearth.building:blow_up_building(fx.building, 'player_1') end) end
   for _, e in ipairs(fx.disabled or {}) do
      if e:is_valid() and pcall(function() e:get_component('stonehearth:mining_zone'):set_enabled(true) end) then enabled = enabled + 1 end
   end
   local M = _diag()
   if M and fx.old_cap then M.LOG_CAP = fx.old_cap end
   local want = #(fx.disabled or {})
   fx.zone, fx.building, fx.disabled, fx.base, fx.old_cap = nil, nil, nil, nil, nil
   return { zone_destroyed = zone, building_blown_up = building, zones_reenabled = enabled, zones_to_reenable = want }
end

-- ---- G-985 pilot: one lone worker, a verified contiguous rock face, starved vs stocked ------------------------------
local STONE_URI = 'stonehearth:resources:stone:hunk_of_stone'
local LONE_ORDERS = { 'mine', 'build', 'haul' }
local px = {}

-- A FLAT 4x4 box (surface tops within 1) where every column holds only soil above its first rock block (no air gap,
-- no ore), that first rock lies <= max_soil below the surface and continues >= min_rock blocks down, with a standable
-- west edge; the shallowest such box wins (ties: most rock). The first pilot boots (cells_fix_20260927_173734,
-- cells_control_20260927_174622) required rock from the surface block down and found none in 3828 boxes.
local function _rock_face(cx, cz, radius, min_rock, max_soil)
   local best, scanned, clean = nil, 0, 0
   for r = 8, radius, 4 do
      for d = -r, r, 4 do
         for _, dz in ipairs({ -r, r }) do
            for _, p in ipairs({ { cx + d, cz + dz }, { cx + dz, cz + d } }) do
               scanned = scanned + 1
               local ok_all, rock, lo, hi, deepest = true, 0, math.huge, -math.huge, 0
               for x = p[1], p[1] + 3 do
                  for z = p[2], p[2] + 3 do
                     local okg, top = pcall(_ground, x, z)
                     if not okg then ok_all = false; break end
                     lo = math.min(lo, top.y); hi = math.max(hi, top.y)
                     local first
                     for k = 1, max_soil + 1 do
                        local kind = _kind_at(x, top.y - k, z)
                        if kind == 'rock' then first = k; break end
                        if kind ~= 'dirt' and kind ~= 'grass' then break end   -- air, ore or unknown: not a clean column
                     end
                     if not first then ok_all = false; break end
                     for k = first, first + min_rock - 1 do
                        if _kind_at(x, top.y - k, z) ~= 'rock' then ok_all = false; break end
                        rock = rock + 1
                     end
                     if not ok_all then break end
                     deepest = math.max(deepest, first)
                  end
                  if not ok_all then break end
               end
               if ok_all and hi - lo <= 1 then
                  clean = clean + 1
                  local okS, stand = pcall(function() return radiant.terrain.is_standable(Point3(p[1] - 1, lo, p[2] + 1)) end)
                  if okS and stand and (not best or deepest < best.deepest or (deepest == best.deepest and rock > best.rock)) then
                     best = { x = p[1], z = p[2], top = lo, hi = hi, rock = rock, deepest = deepest }
                  end
               end
            end
         end
      end
      if best and r >= 16 then break end
   end
   return best, scanned, clean
end

-- G-987/G-988 disposable fixture (Alviun 2026-10-02: Claude selects it): the harness village has no shallow rock face, so
-- `plateau` lays a 4x4x2 block of rock_layer terrain on a flat, standable, entity-free 6x6 site near the town. The
-- world is the harness village of this boot only (never saved, never a benchmark original); cleanup removes what is
-- left of the block. Every check runs before the first mutation.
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

local function _plateau_site(cx, cz, radius, size)
   size = size or 4
   local scanned = 0
   for r = 12, radius, 4 do
      for d = -r, r, 4 do
         for _, dz in ipairs({ -r, r }) do
            for _, p in ipairs({ { cx + d, cz + dz }, { cx + dz, cz + d } }) do
               scanned = scanned + 1
               local ok, y = true, nil
               for x = p[1] - 1, p[1] + size do
                  for z = p[2] - 1, p[2] + size do
                     local okg, g = pcall(_ground, x, z)
                     if not okg or (y and g.y ~= y) or not radiant.terrain.is_standable(g) then ok = false; break end
                     y = g.y
                  end
                  if not ok then break end
               end
               if ok then
                  local box = Cube3(Point3(p[1] - 1, y, p[2] - 1), Point3(p[1] + size + 1, y + 4, p[2] + size + 1))
                  local busy = false
                  for _, e in pairs(radiant.terrain.get_entities_in_cube(box)) do
                     if e and e:is_valid() and e:get_id() ~= radiant._root_entity:get_id() then busy = true; break end
                  end
                  if not busy then return { x = p[1], z = p[2], y = y }, scanned end
               end
            end
         end
      end
   end
   return nil, scanned
end

local function _owned_stone_destroy_all()
   local _, carried, destroyed = _owned_stone(true)
   return carried, destroyed
end

-- pilot_setup{ mode = 'starved' | 'stocked', stone = 4, radius = 120, min_rock = 3, max_soil = 10 }
-- Everything is verified BEFORE the first mutation (the first pilot boots changed orders and stone and then failed on
-- the face): the lone worker, the rock face and the wall site. Only then orders, zones, stone, zone and wall.
function CELL.pilot_setup(arg)
   assert(px.building == nil, 'pilot already armed; pilot_cleanup first')
   local mode = arg and arg.mode or 'starved'
   local stone = tonumber(arg and arg.stone) or 4
   local min_rock = tonumber(arg and arg.min_rock) or 3
   -- V-486 multi-worker form (Alviun 2026-11-02: every worker prefers building, so one mined stone for a stone build
   -- pulls the miner off the face): a size x size x 2 plateau, every worker keeps its orders
   local size = tonumber(arg and arg.size) or 4
   local keep = arg and arg.keep_workers == true
   local o = _origin()
   -- checks, no mutation
   local lone
   local citizens = {}
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      if c and c:is_valid() then
         citizens[#citizens + 1] = c
         local job = c:get_component('stonehearth:job')
         if not lone and job and job:get_job_uri() == 'stonehearth:jobs:worker' then lone = c end
      end
   end
   assert(lone, 'no worker-job citizen')
   local face, scanned, clean, site, rock_tag, rock_name
   if arg and arg.plateau then
      rock_tag, rock_name = _rock_tag()
      assert(rock_tag, 'no rock block type')
      site, scanned = _plateau_site(o.x, o.z, tonumber(arg and arg.radius) or 60, size)
      assert(site, 'no flat free 6x6 plateau site (scanned ' .. tostring(scanned) .. ')')
      clean = 1
      -- the zone covers exactly the laid block: two layers above the ground at site.y
      face = { x = site.x, z = site.z, top = site.y, hi = site.y + 1, deepest = 0, rock = size * size * 2 }
   else
      face, scanned, clean = _rock_face(o.x, o.z, tonumber(arg and arg.radius) or 120, min_rock, tonumber(arg and arg.max_soil) or 10)
      assert(face, 'no flat soil-over-rock face (scanned ' .. tostring(scanned) .. ' boxes, clean ' .. tostring(clean) .. ')')
   end
   local wall_at
   local offs = { { -6, 1 }, { 6, 1 }, { 1, -6 }, { 1, 6 }, { -8, 1 }, { 8, 1 } }
   if size > 4 then offs = { { 1, size + 3 }, { 1, -4 }, { 1, size + 5 }, { 1, -6 } } end   -- a long wall along x, clear of the plateau
   for _, off in ipairs(offs) do
      local okg, g = pcall(_ground, face.x + off[1], face.z + off[2])
      if okg and pcall(function() assert(radiant.terrain.is_standable(g)) end) then wall_at = g; break end
   end
   assert(wall_at, 'no standable wall site beside the face')
   -- mutations
   local M = _diag()
   if M then px.old_cap = M.LOG_CAP; M.LOG_CAP = 400 end
   -- 1. the lone worker keeps mine/build/haul; everyone else stops them
   px.orders = {}
   px.lone = lone
   for _, c in ipairs(citizens) do
      if c ~= lone and not keep then
         local wo = c:add_component('stonehearth:work_order')
         for _, name in ipairs(LONE_ORDERS) do
            if wo:is_work_order_enabled(name) then
               wo:disable_work_order(name)
               px.orders[#px.orders + 1] = { c = c, name = name }
            end
         end
      end
   end
   local lwo = lone:add_component('stonehearth:work_order')
   for _, name in ipairs(LONE_ORDERS) do lwo:enable_work_order(name) end
   -- 2. the village's own mining zones off
   px.disabled = {}
   local big = Cube3(Point3(o.x - 150, o.y - 80, o.z - 150), Point3(o.x + 151, o.y + 80, o.z + 151))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(big)) do
      local mz = e:is_valid() and e:get_component('stonehearth:mining_zone')
      if mz and radiant.entities.get_player_id(e) == 'player_1' and mz:get_enabled() then
         mz:set_enabled(false)
         px.disabled[#px.disabled + 1] = e
      end
   end
   -- 3. no stone anywhere (both modes start from zero; stocked then places exactly `stone` hunks)
   local carried, destroyed = _owned_stone_destroy_all()
   -- 4. the zone: through the soil into >= min_rock layers of rock under every column
   local bottom = face.top - face.deepest - min_rock + 1
   if site then
      px.plateau = Cube3(Point3(site.x, site.y, site.z), Point3(site.x + size, site.y + 2, site.z + size), rock_tag)
      radiant.terrain.add_cube(px.plateau)
      bottom = site.y
   end
   local zs = site and size or 4
   px.zone = stonehearth.mining:dig_region('player_1', Region3(Cube3(Point3(face.x, bottom, face.z), Point3(face.x + zs, face.hi + 1, face.z + zs))))
   assert(px.zone and px.zone:is_valid(), 'dig_region returned no zone')
   -- 5. the wall beside the face: (len + 1) * height stone -> len 1, height 2 = 4
   local len = tonumber(arg and arg.wall_len) or math.max(1, math.floor(stone / 2) - 1)
   local height = tonumber(arg and arg.wall_height) or 2
   if mode == 'stocked' then
      px.placed = {}
      for i = 1, stone do
         local e = radiant.entities.create_entity(STONE_URI, { owner = 'player_1' })
         radiant.terrain.place_entity(e, Point3(wall_at.x - 2, wall_at.y, wall_at.z + i - 1))
         px.placed[#px.placed + 1] = e
      end
   end
   px.building = stonehearth.building:_create_new_building('player_1')
   fx.building = px.building   -- _stone_cost reads fx.building
   px.wall = _cmd('add_wall_command', px.building, { x = wall_at.x, y = wall_at.y, z = wall_at.z }, { x = wall_at.x + len, y = wall_at.y, z = wall_at.z }, height, WALL, nil)
   local status = stonehearth.building:build(px.building)
   -- the long wall can cross a tree or an item of the village: the game then refuses the plan (INVALID_BLUEPRINTS, 3)
   -- and the building stays NONE (cells_fix_20261214_221952). As the game's own terrain restoration does, a non-empty
   -- ignore list skips that intersection test; the plan still reports structures that cannot be built.
   local forced = false
   if tonumber(status) == stonehearth.constants.building.plan_job_status.INVALID_BLUEPRINTS and arg and arg.force_build then
      status = stonehearth.building:build(px.building, { true })
      forced = true
   end
   local cost = _stone_cost()
   local free = _owned_stone(false)
   local bstatus
   pcall(function() bstatus = tostring(stonehearth.building:get_building(px.building):get_component('stonehearth:build2:building'):get_building_status()) end)
   return { mode = mode, lone = tostring(lone), orders_disabled = #px.orders, zones_disabled = #px.disabled, destroyed_stone = destroyed,
      carried_stone = carried, face = string.format('%d,%d top=%d..%d soil=%d', face.x - o.x, face.z - o.z, face.top, face.hi, face.deepest - 1),
      face_rock = face.rock, scanned = scanned, clean = clean, zone_depth = face.hi + 1 - bottom, plateau = rock_name or '',
      wall_at = string.format('%d,%d,%d', wall_at.x - o.x, wall_at.y, wall_at.z - o.z), wall_len = len,
      stone_cost = cost, free_stone = free, placed = px.placed and #px.placed or 0, plan_status = tostring(status), building_status = bstatus, forced = forced and 1 or 0 }
end

local function _lone_runs()
   local M = _diag()
   local id = px.lone and px.lone:is_valid() and px.lone:get_id()
   return (M and M.worker_runs and id and M.worker_runs[id]) or 0
end

function CELL.pilot_mark(arg)
   -- purge: the stone a worker carried at setup is in the build by now; every free stone goes again so only mining feeds it
   if arg and arg.purge then local _, _, d = _owned_stone(true); px.purged = d end
   px.lone_runs0 = _lone_runs()
   return CELL.mark(arg)
end

-- lone_runs: the dig runs of THE lone worker since the mark (G-987: the arm binds to that worker, not the global count)
function CELL.pilot_state(arg)
   local out = CELL.state(arg)
   out.lone_valid = px.lone ~= nil and px.lone:is_valid()
   out.pilot_zone_valid = px.zone ~= nil and px.zone:is_valid()
   out.lone_runs = _lone_runs() - (px.lone_runs0 or 0)
   out.purged = px.purged or 0
   out.armed = px.building ~= nil
   -- V-486's own counters when it is installed (aoc/patches/v486_minesweep.lua; miners_finish_sweep on in the fix leg)
   pcall(function()
      local V = require('patches.v486_minesweep')
      local c = V and V.counters
      if c then
         out.v486_deferred, out.v486_sweeps, out.v486_capped, out.v486_mined = c.deferred, c.sweeps, c.capped, c.mined
         out.v486_released, out.v486_finished_sweep, out.v486_at_deadline = c.released or 0, c.finished_sweep or 0, c.at_deadline or 0
      end
      out.v486_on = (V and V.on and V.on()) and 1 or 0
   end)
   -- record only: rock blocks still standing in the laid plateau (a mined block leaves; the direct mining evidence,
   -- independent of which action mined it -- minethrash hooks only DigAdjacent)
   if px.plateau then
      local left, total = 0, 0
      local mn, mx = px.plateau.min, px.plateau.max
      for x = mn.x, mx.x - 1 do for y = mn.y, mx.y - 1 do for z = mn.z, mx.z - 1 do
         total = total + 1
         if _kind_at(x, y, z) == 'rock' then left = left + 1 end
      end end end
      out.plateau_rock = left
      out.plateau_total = total
   end
   -- record only: who holds the pilot zone's worker permits (mining_zone_component.lua:15 MAX_WORKERS, worker_permit_manager.lua)
   pcall(function()
      local wp = px.zone and px.zone:is_valid() and px.zone:get_component('stonehearth:mining_zone')._worker_permits
      if not wp then return end
      local ids, now = {}, stonehearth.calendar:get_elapsed_time()
      for id, permit in pairs(wp._work_permits or {}) do
         ids[#ids + 1] = tostring(id) .. (permit.expire_time and string.format('@%+.0f', permit.expire_time - now) or '@live')
      end
      table.sort(ids)
      out.permits = table.concat(ids, ',')
      out.permit_count = #ids
      out.permit_max = tonumber(wp._max_workers) or -1
      out.lone_permit = px.lone ~= nil and px.lone:is_valid() and (wp._work_permits or {})[px.lone:get_id()] ~= nil
   end)
   return out
end

function CELL.pilot_cleanup(arg)
   local zone, building, zones, orders = false, false, 0, 0
   if px.zone and px.zone:is_valid() then zone = pcall(radiant.entities.destroy_entity, px.zone) end
   local plateau_removed = px.plateau ~= nil and pcall(radiant.terrain.subtract_cube, px.plateau) or false
   if px.building then building = pcall(function() stonehearth.building:blow_up_building(px.building, 'player_1') end) end
   for _, e in ipairs(px.placed or {}) do if e:is_valid() then pcall(radiant.entities.destroy_entity, e) end end
   for _, e in ipairs(px.disabled or {}) do
      if e:is_valid() and pcall(function() e:get_component('stonehearth:mining_zone'):set_enabled(true) end) then zones = zones + 1 end
   end
   for _, r in ipairs(px.orders or {}) do
      if r.c:is_valid() and pcall(function() r.c:add_component('stonehearth:work_order'):enable_work_order(r.name) end) then orders = orders + 1 end
   end
   local M = _diag()
   if M and px.old_cap then M.LOG_CAP = px.old_cap end
   local want_z, want_o = #(px.disabled or {}), #(px.orders or {})
   px = {}
   fx.building, fx.base = nil, nil
   return { zone_destroyed = zone, building_blown_up = building, plateau_removed = plateau_removed, zones_reenabled = zones, zones_to_reenable = want_z,
      orders_restored = orders, orders_to_restore = want_o }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v486_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b02b37de
