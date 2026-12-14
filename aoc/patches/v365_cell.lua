--[[
   V-365 repro cell (gate v365_cell, default OFF). Build2's normal
   rotation path reuses UNROTATED color_region/hole_region:
   PerimeterWallData:rotate (perimeter_wall_data.lua:314-325) calls
   _new({p1,p2}) and _new (:112-125) defaults the regions from self.
   The same class rotates them explicitly in dangerous_rotate
   (:327-340) and translates them in move (:223-239) -- those two are
   the intended contract. This cell constructs a disposable wall (no
   fixtures -> no building-service dependency) and proves all three
   behaviors mechanically. NO fix is built; the fix is a
   gameplay/preview product decision (pre-GO category).
]]

local V365 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v365'))
local _installed = false

local function _digest(region)
   local parts = {}
   for cube in region:each_cube() do
      parts[#parts + 1] = string.format('%d,%d,%d>%d,%d,%d',
         cube.min.x, cube.min.y, cube.min.z, cube.max.x, cube.max.y, cube.max.z)
   end
   table.sort(parts)
   return table.concat(parts, '|')
end

local function _run_cell()
   local Point2 = _radiant.csg.Point2
   local Point3 = _radiant.csg.Point3
   local Cube3 = _radiant.csg.Cube3
   local Region3 = _radiant.csg.Region3

   local PWD = radiant.mods.require('stonehearth.lib.building.perimeter_wall_data')
   assert(type(PWD) == 'table', 'PerimeterWallData saknas')
   local RU = radiant.mods.require('stonehearth.lib.building.region_utils')
   assert(type(RU) == 'table' and type(RU.rotate) == 'function', 'region_utils saknas')

   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end

   -- Arm 0: version locks on the stock bodies (rotate is read through the
   -- fix's saved original when the fix is installed).
   local function lock(name, lo, hi)
      local fn = PWD[name]
      if name == 'rotate' and rawget(PWD, '_sperf_v365') == true then
         fn = PWD._sperf_v365_old_rotate
      end
      assert(type(fn) == 'function', name .. ' saknas')
      local d = debug.getinfo(fn, 'S')
      assert(d.short_src:find('perimeter_wall_data', 1, true)
         and d.linedefined == lo and d.lastlinedefined == hi,
         name .. ' driftad: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   end
   lock('_new', 112, 125)
   lock('move', 223, 239)
   lock('rotate', 314, 325)
   lock('dangerous_rotate', 327, 340)

   -- Disposable wall along +x with ASYMMETRIC paint/hole regions so a
   -- real rotation must change the digest.
   local color = Region3(Cube3(Point3(1, 0, 0), Point3(2, 3, 1)))
   local hole = Region3(Cube3(Point3(2, 1, 0), Point3(3, 2, 1)))
   -- Boot-3 lesson: BuildingData ids live in a native NumberMap
   -- (bool contains(NumberMap&,int)) -- ids MUST be integers.
   local wall = PWD(999001, 999002, 999003,
      Point2(0, 0), Point2(4, 0), 0, 3, 'wood', nil, {}, Region3(), color, hole)
   -- PWD:get_world_origin (:91-93) resolves the ROOM through the
   -- building service; the disposable wall has no registered room, so
   -- pin the origin at zero on the instance (dangerous_rotate reads
   -- but never uses it -- the rotation math is pivot-based).
   wall.get_world_origin = function() return Point3(0, 0, 0) end
   local d_color0, d_hole0 = _digest(wall.color_region), _digest(wall.hole_region)
   local pivot = Point2(0, 0)

   -- Arm 1: with the V-365 fix installed (patches/v365_rotatefix.lua)
   -- the normal rotate turns both regions exactly like dangerous_rotate;
   -- in stock mode (fix off) it leaves them byte-identical -- the defect.
   local fix_on = rawget(PWD, '_sperf_v365') == true
   local exp_color = RU.rotate(color, 90, -Point3(pivot.x, 0, pivot.y))
   local exp_hole = RU.rotate(hole, 90, -Point3(pivot.x, 0, pivot.y))
   -- Provenance (G-804): the cell's rotate must not read as a player delivery.
   local _, fixmod = pcall(function() local m = require('patches.v365_rotatefix'); return m end)   -- the game's require (package.loaded stays empty in the game)
   if fixmod then fixmod._in_cell = true end
   local r = wall:rotate(90, pivot)
   if fixmod then fixmod._in_cell = false end
   check(not (r.p1.x == wall.p1.x and r.p1.y == wall.p1.y
              and r.p2.x == wall.p2.x and r.p2.y == wall.p2.y),
      'arm1: endpoints roterade')
   if fix_on then
      check(_digest(r.color_region) == _digest(exp_color)
         and _digest(r.hole_region) == _digest(exp_hole),
         'arm1: fixad rotate roterar regionerna exakt som dangerous_rotate')
   else
      check(_digest(r.color_region) == d_color0 and _digest(r.hole_region) == d_hole0,
         'arm1: stock rotate lamnar regionerna OROTERADE (defektbeviset)')
   end

   -- Arm 2 (intended contract): dangerous_rotate rotates both regions
   -- exactly as region_utils.rotate does.
   local dr = wall:dangerous_rotate(90, pivot)
   check(_digest(dr.color_region) == _digest(exp_color)
      and _digest(dr.hole_region) == _digest(exp_hole),
      'arm2: dangerous_rotate roterar exakt som region_utils')
   check(_digest(dr.color_region) ~= d_color0,
      'arm2: rotationen andrade digesten (icke-vakuost)')
   -- Arm 2b: fix and dangerous_rotate agree on the endpoints too (the
   -- 90-degree ninety/rotate_point pair is one rotation, not two).
   check(r.p1.x == dr.p1.x and r.p1.y == dr.p1.y and r.p2.x == dr.p2.x and r.p2.y == dr.p2.y,
      'arm2b: rotate och dangerous_rotate ger samma andpunkter vid 90 grader')

   -- Arm 3 (translation parity): move translates both regions.
   local m = wall:move(Point2(2, 3))
   check(_digest(m.color_region) == _digest(color:translated(Point3(2, 0, 3)))
      and _digest(m.hole_region) == _digest(hole:translated(Point3(2, 0, 3))),
      'arm3: move oversatter regionerna (avsett kontrakt)')

   -- Arm 4 (control): rotate preserved everything else it should.
   check(r.height == wall.height and r.brush == wall.brush
      and r.room_id == wall.room_id,
      'arm4: rotate bevarar height/brush/room')

   log:always('V365CELL %s arms=6 mode=%s (lock + rotate + dangerous-paritet + andpunktsparitet + move-paritet + kontroll)%s',
      #fails == 0 and 'PASS' or 'FAIL', fix_on and 'fix' or 'stock',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V365.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v365_cell', false) ~= true then
      return
   end
   radiant.set_realtime_timer('sperf v365 cell', 30000, function()
      local ok, err = pcall(_run_cell)
      if not ok then
         log:always('V365CELL FAIL err=%s', tostring(err))
      end
   end)
end

-- aoc:drive_v365 (cell_dispatch_handler) reaches the real-verdict carrier; plain require in a closure
function V365.drive(cmd, arg)
   local REAL = require 'patches.v365real_cell'
   return REAL.drive(cmd, arg)
end

return V365
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3aeedcca
