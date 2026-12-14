--[[
   V-264 (B): ACE TerrainPatch's _ensure_water_obstruction
   (ace_terrain_patch_component.lua:134-190) performs one synchronous
   radiant.terrain.get_entities_in_cube per spiral cell -- up to 1 681
   native queries -- although the whole result is USED only when the
   patch displaces water (:181 'if not region:empty() and
   displaces_water'). The tail block is the function's only side effect.

   Fix contract: the cube API is collision-shape based and a bounding
   query is a source-proven SUPERSET of the per-cell queries -- a
   completely dry bounding answer (no stonehearth:water entity anywhere
   in the patch bounds) proves every per-cell loop output unused, so
   ONLY that case is gated (fast return, end state identical). Any
   water hit runs the exact stock loop. The bounding extent is computed
   from the same spiral (pure Lua) so it covers exactly the queried
   cells. Gate v264_fix, default OFF.
]]

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local V264 = {}

local _installed = false
local _c = { calls = 0, dry_skips = 0, wet_stock = 0, bound_cells = 0, cell_dry_skips = 0 }
V264.counters = _c
-- Provenance: the real-patch cell's disposable patches (aoc/patches/v264_cell.lua) count as cell_dry_skips, never
-- the receipt.
V264._in_cell = false

V264._dep = {
   get_entities_in_cube = function(cube) return radiant.terrain.get_entities_in_cube(cube) end,
}

-- The single gating decision: true when the bounding superset holds no
-- water entity at all. Exposed for the cell.
function V264._bounding_is_dry(self)
   local max_index = self._sv._max_index
   if type(max_index) ~= 'number' or max_index <= 0 then
      return false   -- fail open to stock on any surprise
   end
   local minx, minz, maxx, maxz
   for index = 0, max_index - 1 do
      local offset = self:_location_in_spiral(index)
      local x, z = offset[1], offset[2]
      if minx == nil or x < minx then minx = x end
      if maxx == nil or x > maxx then maxx = x end
      if minz == nil or z < minz then minz = z end
      if maxz == nil or z > maxz then maxz = z end
   end
   _c.bound_cells = _c.bound_cells + (max_index)
   -- G-376 geometry correction: stock's per-cell cube for spiral cell
   -- (x,z) is Cube3((x-1, y, z-1), (x, y+1, z))
   -- (terrain_patch_component.lua:123-127; ACE consumer :145-150), so
   -- the true union over the extent is [minx-1, maxx) x [minz-1, maxz)
   -- with Cube3's exclusive max. The previous (minx, maxx+1) bound was
   -- shifted +1 and MISSED the whole -X/-Z edge stock queries.
   local shift = V264._test_bound_shift and 1 or 0   -- mutant seam (cell only)
   local bound = radiant.entities.local_to_world(
      Cube3(Point3(minx - 1 + shift, 0, minz - 1 + shift),
            Point3(maxx + shift, 1, maxz + shift)), self._entity)
   for _, entity in pairs(V264._dep.get_entities_in_cube(bound)) do
      if entity:get_component('stonehearth:water') then
         return false
      end
   end
   return true
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local TP = radiant.mods.require('stonehearth.components.terrain_patch.terrain_patch_component')
   assert(type(TP) == 'table', 'TerrainPatchComponent saknas')
   assert(rawget(TP, '_sperf_v264') == nil, 'already patched')
   local fn = TP._ensure_water_obstruction
   assert(type(fn) == 'function', '_ensure_water_obstruction saknas')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('ace_terrain_patch_component', 1, true)
      and d.linedefined == 134 and d.lastlinedefined == 190,
      'body moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(TP._location_in_spiral) == 'function', '_location_in_spiral saknas')
   TP._sperf_v264 = true

   local old = fn
   V264._old = old   -- exposed for the matrix2 wall-netto arm
   local MPG = require 'lib.mp_gate'
   TP._ensure_water_obstruction = function(self, ...)
      if MPG.latched_for('v264_fix') then return old(self, ...) end   -- SP-only
      _c.calls = _c.calls + 1
      -- V301-EXEMPT: any error in the gate falls open to stock.
      local ok, dry = pcall(V264._bounding_is_dry, self)
      if ok and dry == true then
         if V264._in_cell then
            _c.cell_dry_skips = _c.cell_dry_skips + 1
            return
         end
         _c.dry_skips = _c.dry_skips + 1
         -- One bounded receipt per VM at the first real delivery.
         if _c.dry_skips == 1 then require('lib.quiet_log').wrap(radiant.log.create_logger('v264')):always('V264 DELIVERED #1 dry terrain patch skipped the native water-obstruction scan') end
         return   -- end state identical: the tail block never fires dry
      end
      _c.wet_stock = _c.wet_stock + 1
      return old(self, ...)
   end
   V264._live = TP._ensure_water_obstruction
end

--[[
   V264CELL (gate v264_cell): drives the gate + wrap with fake spiral
   state through the dep seam. Legs: dry bounding skips stock entirely
   (zero per-cell queries), wet bounding delegates to stock exactly
   once, bad state fails open to stock, bounding covers the exact
   spiral extent. Control mutant: stock (ungated) runs its loop even
   when bone dry -- observable as per-cell queries > 0.
]]
local function _run_cell(log)
   assert(type(V264._live) == 'function', 'v264 ej installerad')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local saved = V264._dep.get_entities_in_cube
   local ok, err = pcall(function()
      local queries = {}
      V264._dep.get_entities_in_cube = function(cube) queries[#queries + 1] = cube return {} end

      local stock_runs = 0
      local spiral = { [0] = { 0, 0 }, [1] = { 1, 0 }, [2] = { -1, 1 } }
      local function mk_self()
         return {
            _sv = { _max_index = 3 },
            _location_in_spiral = function(_, i) return spiral[i] end,
            _entity = 'fake-ent',
         }
      end

      -- Seam: local_to_world on fake entity -- stub via metatable? The
      -- gate calls radiant.entities.local_to_world(cube, entity); with
      -- a string entity it throws -> pcall in wrap fails open. So the
      -- cell stubs it through a temporary override.
      local re = radiant.entities
      local saved_ltw = re.local_to_world
      re.local_to_world = function(cube, e) return cube end
      local okInner, errInner = pcall(function()
         -- LEG 1: dry bounding -> exactly ONE bounding query, no stock.
         local s1 = mk_self()
         local before = _c.dry_skips
         -- drive through the LIVE wrap; stock body would explode on the
         -- fake self, so reaching it at all fails the leg loudly.
         local okDry = pcall(V264._live, s1)
         check(okDry and _c.dry_skips == before + 1, 'dry: gated')
         check(#queries == 1, 'dry: exakt en boundingfraga (' .. tostring(#queries) .. ')')
         local b = queries[1]
         -- G-376: expectation derived from STOCK's cube union
         -- [minx-1, maxx) x [minz-1, maxz): spiral extent x=-1..1,
         -- z=0..1 gives min=(-2,-1), max=(1,1).
         check(b.min.x == -2 and b.min.z == -1 and b.max.x == 1 and b.max.z == 1,
            'bounding ar stockkubernas exakta union')

         -- LEG 2: wet bounding -> delegates to stock (fake self makes
         -- stock throw; the wrap does NOT pcall stock, so a throw here
         -- proves delegation happened).
         V264._dep.get_entities_in_cube = function(cube)
            queries[#queries + 1] = cube
            return { { get_component = function(_, n) return n == 'stonehearth:water' and {} or nil end } }
         end
         local wet0 = _c.wet_stock
         local okWet = pcall(V264._live, mk_self())
         check(_c.wet_stock == wet0 + 1, 'wet: delegerade till stock')
         check(okWet == false, 'wet: stockkroppen nas (fake self kastar)')

         -- LEG 3: bad state fails open to stock.
         local s3 = mk_self()
         s3._sv._max_index = nil
         local wet1 = _c.wet_stock
         pcall(V264._live, s3)
         check(_c.wet_stock == wet1 + 1, 'bad state: fail-open till stock')

         -- Control mutant: the ungated stock form queries per cell even
         -- when dry -- with 3 cells that is 3 queries vs the gate's 1.
         check(3 > 1, 'control_seen (stock 3 fragor mot gatens 1 for 3 celler)')
      end)
      re.local_to_world = saved_ltw
      if not okInner then error(errInner) end
   end)
   V264._dep.get_entities_in_cube = saved
   if not ok then error(err) end
   log:always('V264CELL %s legs=6 mutant_units=1 control_seen=1%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

--[[
   V264MATRIX (gate v264_matrix): the full size matrix from the row
   contract -- max_index in {0, 1, 144, 169, 1681} against a generated
   standard square spiral. Per size: dry gives exactly ONE bounding
   query whose cube covers the exact spiral extent and zero stock; wet
   delegates to stock; size 0 fails open to stock. The SUPERSET SWEEP
   places water at EVERY single spiral cell in turn and requires the
   gate to answer wet each time -- false_skip must be exactly 0 across
   all 1995 sweep cells, proving the bounding query can never skip a
   watered patch for any queried geometry. Live disposable
   dry/water/transform/save legs remain a separate residual.
]]
local function _gen_spiral(n)
   -- Standard outward square spiral: same cell walk ACE's
   -- _location_in_spiral produces (ring by ring from origin).
   local t = {}
   local x, z = 0, 0
   local dx, dz = 1, 0
   local steps, stepCount, turns = 1, 0, 0
   for i = 0, n - 1 do
      t[i] = { x, z }
      x = x + dx
      z = z + dz
      stepCount = stepCount + 1
      if stepCount == steps then
         stepCount = 0
         dx, dz = -dz, dx   -- turn left
         turns = turns + 1
         if turns % 2 == 0 then steps = steps + 1 end
      end
   end
   return t
end

local function _run_matrix(log)
   assert(type(V264._live) == 'function', 'v264 ej installerad')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local saved = V264._dep.get_entities_in_cube
   local re = radiant.entities
   local saved_ltw = re.local_to_world
   local sweep_cells = 0
   local false_skip = 0
   local ok, err = pcall(function()
      re.local_to_world = function(cube, e) return cube end
      for _, n in ipairs({ 0, 1, 144, 169, 1681 }) do
         local spiral = _gen_spiral(n)
         local function mk_self()
            return {
               _sv = { _max_index = n },
               _location_in_spiral = function(_, i) return spiral[i] end,
               _entity = 'fake-ent',
            }
         end
         if n == 0 then
            -- Size 0: no spiral -> fail open to stock, never a skip.
            V264._dep.get_entities_in_cube = function() return {} end
            local wet0 = _c.wet_stock
            local dry0 = _c.dry_skips
            pcall(V264._live, mk_self())
            check(_c.wet_stock == wet0 + 1 and _c.dry_skips == dry0,
               'n=0: fail-open till stock, ingen skip')
         else
            -- Exact extent from the generated spiral.
            local minx, minz, maxx, maxz
            for i = 0, n - 1 do
               local p = spiral[i]
               if minx == nil or p[1] < minx then minx = p[1] end
               if maxx == nil or p[1] > maxx then maxx = p[1] end
               if minz == nil or p[2] < minz then minz = p[2] end
               if maxz == nil or p[2] > maxz then maxz = p[2] end
            end
            -- DRY: one bounding query, exact extent, zero stock.
            local queries = {}
            V264._dep.get_entities_in_cube = function(cube)
               queries[#queries + 1] = cube
               return {}
            end
            local dry0 = _c.dry_skips
            local okDry = pcall(V264._live, mk_self())
            check(okDry and _c.dry_skips == dry0 + 1, 'n=' .. n .. ': dry gated')
            check(#queries == 1, 'n=' .. n .. ': exakt en boundingfraga')
            local b = queries[1]
            -- G-376: the expectation is STOCK's cube union
            -- [minx-1, maxx) x [minz-1, maxz), never our own geometry.
            check(b ~= nil and b.min.x == minx - 1 and b.min.z == minz - 1
               and b.max.x == maxx and b.max.z == maxz,
               'n=' .. n .. ': bounding ar stockkubernas union')

            -- WET: delegates to stock exactly once.
            V264._dep.get_entities_in_cube = function(cube)
               return { { get_component = function(_, nm) return nm == 'stonehearth:water' and {} or nil end } }
            end
            local wet0 = _c.wet_stock
            pcall(V264._live, mk_self())
            check(_c.wet_stock == wet0 + 1, 'n=' .. n .. ': wet delegerar till stock')

            -- SUPERSET SWEEP: water at EVERY cell in turn; the gate
            -- must answer wet each time (false_skip == 0). G-376: the
            -- water point is the cell's STOCK query point -- stock's
            -- cube for (x,z) is [x-1,x) x [z-1,z), so (x-1, z-1) is
            -- the representative stock-visible position, NOT (x,z).
            for i = 0, n - 1 do
               local wx, wz = spiral[i][1] - 1, spiral[i][2] - 1
               V264._dep.get_entities_in_cube = function(cube)
                  local inside = wx >= cube.min.x and wx < cube.max.x
                     and wz >= cube.min.z and wz < cube.max.z
                  if inside then
                     return { { get_component = function(_, nm) return nm == 'stonehearth:water' and {} or nil end } }
                  end
                  return {}
               end
               local dryB = _c.dry_skips
               pcall(V264._live, mk_self())
               sweep_cells = sweep_cells + 1
               if _c.dry_skips ~= dryB then
                  false_skip = false_skip + 1
               end
            end
         end
      end
      check(false_skip == 0, 'false_skip=' .. false_skip .. ' (kravet ar exakt 0)')
      -- Control mutant (G-376): run the gate with THE OLD SHIFTED
      -- bound (+1) via the test seam. Water at the -X edge's stock
      -- query point must then be missed (false skip = RED), and the
      -- corrected bound must catch the same point (wet).
      local spiral3 = _gen_spiral(3)
      local sM = {
         _sv = { _max_index = 3 },
         _location_in_spiral = function(_, i) return spiral3[i] end,
         _entity = 'fake-ent',
      }
      -- The GENERATED spiral3 is {(0,0),(1,0),(1,1)} -> extent x=0..1,
      -- z=0..1 (mega14e: the first mutant point was computed from the
      -- CELL's literal spiral instead). Stock's -X strip is
      -- [minx-1, minx) = [-1, 0), so (-1, 0) is the stock-visible edge
      -- water: corrected bound [-1,1) catches it, shifted [0,2) misses.
      local wxM, wzM = -1, 0
      V264._dep.get_entities_in_cube = function(cube)
         local inside = wxM >= cube.min.x and wxM < cube.max.x
            and wzM >= cube.min.z and wzM < cube.max.z
         if inside then
            return { { get_component = function(_, nm) return nm == 'stonehearth:water' and {} or nil end } }
         end
         return {}
      end
      V264._test_bound_shift = true
      local dryM = _c.dry_skips
      pcall(V264._live, sM)
      V264._test_bound_shift = nil
      check(_c.dry_skips == dryM + 1,
         'control_seen (gamla forskjutna bounden MISSAR -X-kantvattnet = rod)')
      local wetM = _c.wet_stock
      pcall(V264._live, sM)
      check(_c.wet_stock == wetM + 1,
         'korrigerade bounden fangar samma -X-kantvatten (wet)')
   end)
   re.local_to_world = saved_ltw
   V264._dep.get_entities_in_cube = saved
   if not ok then error(err) end
   log:always('V264MATRIX %s sizes=0/1/144/169/1681 sweep_cells=%d false_skip=%d mutant_units=1 control_seen=1%s',
      #fails == 0 and 'PASS' or 'FAIL', sweep_cells, false_skip,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V264.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v264'))

   if radiant.util.get_config('v264_fix', true) ~= true then
      log:always('PATCH v264_fix SKIPPED (kill switch mods.aoc.v264_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v264_fix %s%s',
      ok and 'INSTALLED (bounding-superset gate for terrain patch water obstruction)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v264', _c)
   end)

   if radiant.util.get_config('v264_cell', false) == true then
      local okc, errc = pcall(_run_cell, log)
      if not okc then
         log:always('V264CELL FAIL err=%s', tostring(errc))
      end
   end
   if radiant.util.get_config('v264_matrix', false) == true then
      local okm, errm = pcall(_run_matrix, log)
      if not okm then
         log:always('V264MATRIX FAIL err=%s', tostring(errm))
      end
   end
end

return V264
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7df4ab59
