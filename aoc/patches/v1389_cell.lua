--[[
   V-389 natural delivery fixture (route aoc:drive_v1389, pseudo-id 1389, via call_handlers/cell_dispatch_handler.lua;
   gated by mods.aoc.drive_rpc; harness only, disposable village world). Default composition: V389._in_cell is never
   raised, nothing in the product path is wrapped, and the cell never calls a waterfall method.

     deliver_setup    Stonehearth's own first-party waterfall shape (water_autotests.lua simple_waterfall :269-283 with
                      create_elevated_lake :36-40): a 7 x 7 platform raised by 5 (tag 200, then a tag 301 top layer), a
                      5 x 5 lake dug 5 deep into it at water height 4.5, and on the next gameloop end one block of the
                      platform wall breached at the autotest's height (lake bottom + 3, 1.5 below the surface). Added
                      here: a 3 x 3 basin, BASIN_DEPTH deep, dug against the breached wall so the fall lands in a body
                      that rises in place (the autotest lets it spread on flat ground). Footprint flat and entity-free;
                      the platform volume must be air and the basin is snapshot before the dig.
                      From here hydrology acts alone: the water leaves through the breach, the channel manager creates
                      the waterfall entity and its target body in the basin, and each rise of that body sends
                      stonehearth_ace:water:level_changed to the waterfall (ace_waterfall_component.lua:89, :93-107).
                      Inside one integer Y the bottom of its cube is unchanged (:117), so the product's comparison finds
                      the committed signature and books its bounded `V389 DELIVERED #1` on the normal branch.
     deliver_state    read-only: product counter deltas, fixture bodies, waterfalls in the fixture volume, breach flag
     deliver_cleanup  destroys every water body the fixture created (hydrology's own destroy_water_body: unlinks the
                      waterfalls and destroys their channels), removes the platform (air again, as before) and refills
                      the basin from its snapshot when nothing else stands in it; exact accounting

   A receipt printed by a natural waterfall earlier in the session makes setup skip the fixture.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v389_deliver'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

-- water_autotests.lua :269-283 / :36-40
local W, L, DEPTH, WATER, WALL_H = 5, 5, 5, 4.5, 5
local TAG_BODY, TAG_TOP = 200, 301
local BREACH_DY, BREACH_DZ = 3, 3          -- autotest (9, 13, 13) for a lake at (10, 10) on ground air y 10
local BASIN, BASIN_DEPTH = 3, 5           -- holds the 25 x 1.5 that drains above the breach
local RING = 2
local WF_URI_COMPONENT = 'stonehearth:waterfall'
local OFFSETS = { { 26, 0 }, { -30, 0 }, { 0, 26 }, { 0, -30 }, { 26, 26 }, { -30, -30 }, { 26, -30 }, { -30, 26 },
                  { 38, 0 }, { -42, 0 }, { 0, 38 }, { 0, -42 } }
local KEYS = { 'calls', 'rebuilds', 'avoided', 'cell_avoided', 'delivered', 'signals_kept', 'stock_first', 'passthrough',
               'faults' }

local F = nil   -- the live fixture

local function V()
   local m = require 'patches.v389_wfcache'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function b(v) return v and 1 or 0 end

local function snapc()
   local t, c = {}, V().counters
   for _, k in ipairs(KEYS) do t[k] = tonumber(c[k]) or 0 end
   return t
end

local function top_y(x, z, y)
   local ok, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(x, y, z)) end)
   return (ok and p) and p.y or nil
end

-- the world itself (root/terrain) is not an occupant; water bodies and waterfalls are
local function is_world(e)
   if not e or not e:is_valid() then return true end
   local root = radiant._root_entity
   if root and e:get_id() == root:get_id() then return true end
   return e:get_component('terrain') ~= nil
end

local function occupants(cube)
   local n, names = 0, {}
   for _, e in pairs(radiant.terrain.get_entities_in_cube(cube) or {}) do
      if not is_world(e) then
         n = n + 1
         if #names < 3 then names[#names + 1] = tostring(e) end
      end
   end
   return n, table.concat(names, ' ')
end

-- x, z: the lake's min corner; the platform starts one block outside it, the basin BASIN blocks further out on -x
local function shape(x, z, y0)
   local s = {}
   s.platform_body = Cube3(Point3(x - 1, y0, z - 1), Point3(x + W + 1, y0 + WALL_H - 1, z + L + 1), TAG_BODY)
   s.platform_top = Cube3(Point3(x - 1, y0 + WALL_H - 1, z - 1), Point3(x + W + 1, y0 + WALL_H, z + L + 1), TAG_TOP)
   s.platform = Cube3(Point3(x - 1, y0, z - 1), Point3(x + W + 1, y0 + WALL_H, z + L + 1))
   s.lake = Cube3(Point3(x, y0 + WALL_H - DEPTH, z), Point3(x + W, y0 + WALL_H, z + L))
   s.water = Cube3(Point3(x, y0 + WALL_H - DEPTH, z), Point3(x + W, y0 + WALL_H - DEPTH + math.floor(WATER) + 1, z + L))
   s.breach = Point3(x - 1, y0 + WALL_H - DEPTH + BREACH_DY, z + BREACH_DZ)
   s.basin = Cube3(Point3(x - 1 - BASIN, y0 - BASIN_DEPTH, z + BREACH_DZ - 1), Point3(x - 1, y0, z + BREACH_DZ - 1 + BASIN))
   s.area = Cube3(Point3(x - 1 - BASIN - RING, y0 - BASIN_DEPTH - 1, z - 1 - RING),
                  Point3(x + W + 1 + RING, y0 + WALL_H + 4, z + L + 1 + RING))
   return s
end

-- the whole footprint (platform, basin and a RING around both) at one height, nothing on or above it. The fixed
-- offsets first, then a bounded grid out to GRID_R (boot 163635: none of the fixed offsets was flat and free in the
-- grown village). diag counts what was tried.
local GRID_R, GRID_STEP = 64, 6
local function candidates()
   local list = {}
   for _, off in ipairs(OFFSETS) do list[#list + 1] = off end
   for r = GRID_STEP * 3, GRID_R, GRID_STEP do
      for dx = -r, r, GRID_STEP do
         list[#list + 1] = { dx, -r }
         list[#list + 1] = { dx, r }
      end
      for dz = -r + GRID_STEP, r - GRID_STEP, GRID_STEP do
         list[#list + 1] = { -r, dz }
         list[#list + 1] = { r, dz }
      end
   end
   return list
end
local function find_site(o, diag)
   diag = diag or {}
   diag.tried, diag.flat, diag.min_occupants = 0, 0, -1
   for _, off in ipairs(candidates()) do
      diag.tried = diag.tried + 1
      local x, z = math.floor(o.x + off[1]), math.floor(o.z + off[2])
      local y0 = top_y(x, z, o.y)
      local flat = y0 ~= nil
      local xa = x - 1 - BASIN - RING
      while flat and xa < x + W + 1 + RING do
         for za = z - 1 - RING, z + L + RING do
            if top_y(xa, za, o.y) ~= y0 then flat = false; break end
         end
         xa = xa + 1
      end
      if flat then
         diag.flat = diag.flat + 1
         local s = shape(x, z, y0)
         local n = occupants(s.area)
         if diag.min_occupants < 0 or n < diag.min_occupants then diag.min_occupants = n end
         if n == 0 then return x, z, y0, s end
      end
   end
   return nil
end

local function body_ids()
   local t = {}
   for id in pairs(stonehearth.hydrology:get_water_bodies() or {}) do t[id] = true end
   return t
end

-- bodies the fixture created (every body that did not exist before setup)
local function fixture_bodies()
   local list = {}
   if not F then return list end
   for id, e in pairs(stonehearth.hydrology:get_water_bodies() or {}) do
      if not F.bodies_before[id] and e and e:is_valid() then list[#list + 1] = e end
   end
   return list
end

local function waterfalls()
   local n = 0
   if not F then return 0 end
   for _, e in pairs(radiant.terrain.get_entities_in_cube(F.s.area) or {}) do
      if e and e:is_valid() and e:get_component(WF_URI_COMPONENT) then n = n + 1 end
   end
   return n
end

local function fix_live()
   local WC = radiant.mods.require('stonehearth.components.waterfall.waterfall_component')
   return type(WC) == 'table' and rawget(WC, '_aoc_v389_installed') == true
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0, err = '', skipped_n = 0, built_n = 0 }
   local Vm = V()
   local ok, err = pcall(function()
      assert(F == nil, 'a fixture is live: cleanup first')
      out.fix_live_n = b(fix_live())
      out.mp_n = b(require('lib.mp_gate').latched())
      out.in_cell_n = b(Vm._in_cell)
      local c0 = snapc()
      out.delivered_before = c0.delivered
      out.avoided_before = c0.avoided
      assert(out.fix_live_n == 1, 'V-389 fix is not live on the waterfall component')
      assert(out.mp_n == 0 and out.in_cell_n == 0, 'not a default single-player session')
      if c0.delivered ~= 0 then
         -- a natural waterfall already spent the receipt in this session: no fixture
         out.skipped_n = 1
         out.ok_n = 1
         return
      end
      local town = stonehearth.town:get_town('player_1')
      local o = town and town:get_landing_location()
      assert(o, 'no landing location')
      local diag = {}
      local x, z, y0, s = find_site(o, diag)
      out.site_tried, out.site_flat, out.site_min_occupants = diag.tried, diag.flat, diag.min_occupants
      assert(x, string.format('no flat entity-free footprint around the landing location (tried %d, flat %d, fewest occupants %d)',
         diag.tried, diag.flat, diag.min_occupants))
      -- the platform goes on air only: removing it later restores the volume exactly
      local above = radiant.terrain.intersect_cube(s.platform)
      assert(above ~= nil and above:get_area() == 0, 'the platform volume is not air')
      F = { c0 = c0, s = s, x = x, z = z, y0 = y0, bodies_before = body_ids(), built = false, breached = false,
            breach_err = '', basin_dug = false, platform_added = false }
      F.basin_snapshot = radiant.terrain.intersect_cube(s.basin)
      assert(F.basin_snapshot ~= nil and F.basin_snapshot:get_area() > 0, 'no terrain snapshot of the basin')
      -- create_elevated_lake :36-40 (two add_cube calls with their tags), then create_lake :29-34
      radiant.terrain.add_cube(s.platform_body)
      radiant.terrain.add_cube(s.platform_top)
      F.platform_added = true
      radiant.terrain.subtract_cube(s.basin)
      F.basin_dug = true
      radiant.terrain.subtract_cube(s.lake)
      stonehearth.hydrology:create_water_body_with_region(Region3(s.water), WATER)
      F.built = true
      -- simple_waterfall :273-279: the wall block on the next gameloop end
      radiant.events.listen_once(radiant, 'radiant:gameloop:end', function()
         local okB, eB = pcall(function()
            if F and not F.breached and not F.cleaned then
               radiant.terrain.subtract_point(s.breach)
               F.breached = true
            end
         end)
         if not okB and F then F.breach_err = tostring(eB) end
      end)
      out.lake = string.format('%d,%d,%d', x, y0, z)
      out.breach = string.format('%d,%d,%d', s.breach.x, s.breach.y, s.breach.z)
      out.bodies_new = #fixture_bodies()
      out.platform_n = b(radiant.terrain.is_terrain(Point3(x - 1, y0 + 1, z - 1)) and not radiant.terrain.is_terrain(Point3(x, y0 + 1, z)))
      out.basin_n = b(not radiant.terrain.is_terrain(Point3(x - 2, y0 - 1, z + BREACH_DZ)) and
                      radiant.terrain.is_terrain(Point3(x - 2, y0 - BASIN_DEPTH - 1, z + BREACH_DZ)))
      out.built_n = 1
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V389DELIVER setup ok=%d skipped=%d lake=%s breach=%s bodies_new=%s err=%s', out.ok_n, out.skipped_n,
      tostring(out.lake), tostring(out.breach), tostring(out.bodies_new), out.err)
   return out
end

function CELL.deliver_state(arg)
   local out = { ok_n = 0, err = '' }
   local Vm = V()
   local ok, err = pcall(function()
      local c1 = snapc()
      local base = F and F.c0 or c1
      for _, k in ipairs(KEYS) do out['d_' .. k] = c1[k] - (base[k] or 0) end
      out.delivered = c1.delivered
      out.in_cell_n = b(Vm._in_cell)
      out.fixture_n = b(F ~= nil and F.built)
      if F then
         out.breached_n = b(F.breached)
         out.breach_err = F.breach_err
         out.bodies_new = #fixture_bodies()
         out.waterfalls = waterfalls()
         local top = nil
         for _, e in ipairs(fixture_bodies()) do
            local okL, lv = pcall(function() return e:add_component('stonehearth:water'):get_water_level() end)
            if okL and lv and lv < F.y0 and (top == nil or lv > top) then top = lv end
         end
         out.basin_level = top and string.format('%.3f', top - (F.y0 - BASIN_DEPTH)) or ''
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_cleanup(arg)
   local out = { ok_n = 0, err = '', built = 0, bodies_destroyed = 0, bodies_left = 0, destroy_err = '', platform_removed_n = 0,
                 basin_restored_n = 0, basin_occupants = 0, basin_names = '', waterfalls_left = 0 }
   local ok, err = pcall(function()
      if not F then return end
      F.cleaned = true
      out.built = b(F.built)
      out.breached_n = b(F.breached)
      for _, e in ipairs(fixture_bodies()) do
         local okD, eD = pcall(function() stonehearth.hydrology:destroy_water_body(e) end)
         if okD then out.bodies_destroyed = out.bodies_destroyed + 1 elseif out.destroy_err == '' then out.destroy_err = tostring(eD) end
      end
      out.bodies_left = #fixture_bodies()
      out.waterfalls_left = waterfalls()
      if F.platform_added and out.bodies_left == 0 then
         radiant.terrain.subtract_cube(F.s.platform)
         F.platform_added = false
         local rest = radiant.terrain.intersect_cube(F.s.platform)
         out.platform_removed_n = b(rest ~= nil and rest:get_area() == 0)
      end
      if F.basin_dug then
         local n, names = occupants(F.s.basin)
         out.basin_occupants, out.basin_names = n, names
         if n == 0 and out.bodies_left == 0 then
            radiant.terrain.add_region(F.basin_snapshot)
            F.basin_dug = false
            local now = radiant.terrain.intersect_cube(F.s.basin)
            out.basin_restored_n = b(now ~= nil and now:get_area() == F.basin_snapshot:get_area())
         end
      end
   end)
   if ok and F and not F.platform_added and not F.basin_dug then F = nil end
   if not ok then out.err = tostring(err) end
   out.ok_n = ok and 1 or 0
   out.fixture_left_n = b(F ~= nil)
   log:always('V389DELIVER cleanup ok=%d bodies=%d left=%d waterfalls_left=%d platform_removed=%d basin_restored=%d occupants=%d err=%s',
      out.ok_n, out.bodies_destroyed, out.bodies_left, out.waterfalls_left, out.platform_removed_n, out.basin_restored_n,
      out.basin_occupants, out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v1389_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fe6053f8
