-- Native-data submatrix only. Full plan/instabuild/save/pixel coverage remains separate.
local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v404cell'))
local fx = { ready = false, generation = 0, rows = {}, leg = nil }
local BP, Blocks, Point3, Cube3, Region3, kinds

local function count(t)
   local n = 0
   for _ in pairs(t) do n = n + 1 end
   return n
end

local function point_equal(a, b)
   return a and b and a.x == b.x and a.y == b.y and a.z == b.z
end

-- Geometry equality alone ignores material tags. Expand this bounded fixture
-- into occupied tagged voxels so different cube decompositions compare equally.
local function voxels(region)
   local result, n = {}, 0
   for cube in region:each_cube() do
      for x = cube.min.x, cube.max.x - 1 do
         for y = cube.min.y, cube.max.y - 1 do
            for z = cube.min.z, cube.max.z - 1 do
               n = n + 1
               assert(n <= 4096, 'fixture region exceeded voxel budget')
               local key = string.format('%d,%d,%d', x, y, z)
               assert(result[key] == nil, 'overlapping fixture cubes')
               result[key] = tostring(region:get_tag(Point3(x, y, z)))
            end
         end
      end
   end
   local keys, parts = {}, {}
   for key in pairs(result) do keys[#keys + 1] = key end
   table.sort(keys)
   for _, key in ipairs(keys) do parts[#parts + 1] = key .. '=' .. result[key] end
   return table.concat(parts, ';')
end

-- V-772 probe arms and the reason the fixed diff must give for running stock
local PROBE_REFUSAL = { probe_helper = 'helper', probe_instance = 'object', probe_class = 'object' }

function CELL._accept(o)
   return (o.leg == 'fix' or o.leg == 'control')
      and type(o.calls) == 'number' and (o.expected_calls == 1 or o.expected_calls == 2)
      and o.calls == o.expected_calls and o.input_same == true
      and o.output_same == true and o.id_same == true
      and o.completed_empty == true and o.options_same == true
      and o.untouched_outputs == true and o.hook_restored == true
      and o.refusal_ok == true and o.err == ''
end

function CELL.setup(arg)
   assert(not fx.ready, 'fixture already active')
   local leg = type(arg) == 'table' and arg.leg
   assert(leg == 'fix' or leg == 'control', 'invalid leg')
   BP = radiant.mods.require('stonehearth.components.building2.blueprints.blueprint')
   Blocks = radiant.mods.require('stonehearth.lib.building.blocks_data')
   Point3, Cube3, Region3 = _radiant.csg.Point3, _radiant.csg.Cube3, _radiant.csg.Region3
   kinds = stonehearth.constants.building.block_kinds
   local fixed = rawget(BP, '_sperf_v404') == true
   local source = debug.getinfo(BP.diff, 'S')
   assert(fixed == (leg == 'fix'), 'installed class differs from requested leg')
   if fixed then
      assert(source.source:find('v404_blueprintdiff', 1, true), 'foreign fixed diff')
   else
      assert(source.source:find('blueprints/blueprint', 1, true)
         and source.linedefined == 116 and source.lastlinedefined == 217, 'foreign stock diff')
   end
   fx.ready, fx.leg, fx.rows = true, leg, {}
   fx.generation = fx.generation + 1
   log:always('V404CELL SETUP PASS leg=%s generation=%d fixed=%s scope=native_blocks',
      leg, fx.generation, tostring(fixed))
   return { pass = true, leg = leg, generation = fx.generation, fixed = fixed }
end

function CELL.arm(arg)
   assert(fx.ready, 'setup required')
   local name = type(arg) == 'table' and arg.kind
   local variant = type(arg) == 'table' and arg.variant
   assert(type(name) == 'string' and kinds[name] ~= nil, 'unknown block kind')
   assert(variant == 'solid' or variant == 'masked' or variant == 'empty'
      or variant == 'foreign_getter' or PROBE_REFUSAL[variant], 'unknown variant')
   local arm = name .. '_' .. variant
   assert(fx.rows[arm] == nil, 'duplicate arm')
   local origin = Point3(17, 3, -11)
   local local_region = Region3()
   if variant ~= 'empty' then
      -- luabind exposes add_cube(Region3&, Cube3 const&) only; the tag is the cube's third ctor argument.
      local_region:add_cube(Cube3(Point3(0, 0, 0), Point3(2, 2, 2), 3))
      local_region:add_cube(Cube3(Point3(2, 0, 0), Point3(3, 2, 2), 7))
   end
   -- No blueprint registration, world entity, or global BID allocation occurs.
   local data = Blocks(-1, 40401, local_region, kinds[name], origin, nil, {}, {})
   data.total_mask = Region3()
   if variant == 'masked' then
      data.total_mask:add_cube(Cube3(Point3(1, 0, 0), Point3(2, 1, 2)))
   end
   local expected = (local_region - data.total_mask):translated(origin)
   local expected_voxels = voxels(expected)
   local input_before = voxels(local_region)
   local mask_before = voxels(data.total_mask)
   local old_real = rawget(data, 'get_real_region')
   local real = data.get_real_region
   local old_world = rawget(data, 'get_world_real_region')
   local world = data.get_world_real_region
   local calls = 0
   local observer = function(self, ...)
      calls = calls + 1
      return real(self, ...)
   end
   data.get_real_region = observer
   if variant == 'foreign_getter' then
      data.get_world_real_region = function(self, ...) return world(self, ...) end
   end
   -- V-772 probes: a Lua function compiled under a third-party mod's chunk name (C functions count as the engine's since
   -- c94) in a helper module the region bodies use, on the data object or on its class; the fixed diff must then run
   -- stock. Removed again right after the diff.
   local probe = nil
   if variant == 'probe_helper' then
      probe = radiant.mods.require('stonehearth.services.server.build.voxel_brush_util')
   elseif variant == 'probe_instance' then
      probe = data
   elseif variant == 'probe_class' then
      probe = Blocks
   end
   if probe then
      assert(rawget(probe, '_aoc_v772_probe') == nil, 'probe slot in use')
      rawset(probe, '_aoc_v772_probe', loadstring('return function() end', '@foreign_mod/v772_probe.lua')())
   end
   local V404 = fx.leg == 'fix' and require('patches.v404_blueprintdiff') or nil
   if V404 then V404.last_refusal = nil end
   local added, removed, mutated, fixtures = {}, {}, {}, {}
   local removed_voxels = Region3()
   -- Real Blueprint methods consume real native BuildingData; the controller
   -- shell intentionally has no world registration or persistent lifecycle.
   -- Its metatable is the Blueprint class itself, as on a live component (V-772 certifies the lookup shape).
   local bp = setmetatable({ _sv = { data = data } }, BP)
   -- Cell provenance: the product counts these diffs apart and never receipts them.
   BP._aoc_v404_in_cell = true
   local ok, err = pcall(function()
      bp:diff(added, removed, mutated, removed_voxels, fixtures)
   end)
   BP._aoc_v404_in_cell = nil
   if probe then rawset(probe, '_aoc_v772_probe', nil) end
   local refusal = V404 and V404.last_refusal or nil
   local owned_hook = data.get_real_region == observer
   if owned_hook then data.get_real_region = old_real end
   data.get_world_real_region = old_world
   local area = expected:get_area()
   local structure = added[40401]
   local out = {
      arm = arm, leg = fx.leg, generation = fx.generation, calls = calls,
      expected_calls = area == 0 and 1 or
         ((fx.leg == 'fix' and variant ~= 'foreign_getter' and not PROBE_REFUSAL[variant]) and 1 or 2),
      -- fix leg: a probe arm records the certificate's reason; every other arm took the fast path (or the locked-getter
      -- refusal for foreign_getter); control: nothing installed, no reason
      refusal = refusal,
      refusal_ok = refusal == (fx.leg == 'fix' and (PROBE_REFUSAL[variant] or variant == 'foreign_getter' and 'getter') or nil),
      input_same = voxels(local_region) == input_before and voxels(data.total_mask) == mask_before,
      output_same = false, id_same = false, completed_empty = false, options_same = false,
      untouched_outputs = count(removed) == 0 and count(mutated) == 0
         and count(fixtures) == 0 and removed_voxels:empty(),
      hook_restored = owned_hook and rawget(data, 'get_real_region') == old_real
         and rawget(data, 'get_world_real_region') == old_world,
      err = ok and '' or tostring(err), area = area,
   }
   if area == 0 then
      out.output_same = count(added) == 0
      out.id_same, out.completed_empty, out.options_same = true, true, true
   elseif structure then
      out.output_same = count(added) == 1
         and voxels(structure:get_desired_color_region_ws()) == expected_voxels
      out.id_same = structure:get_id() == 40401
      out.completed_empty = structure:get_completed_color_region_ws():empty()
      local vis, opt = structure:get_vis_options(), structure:get_structure_options()
      local vis_ok = vis == nil
      if name == 'ROOF' then
         vis_ok = vis and count(vis) == 1 and vis.vanish_on_level == true
      elseif kinds[name] >= kinds.WALL_N then
         local normal = { WALL_N = Point3(0, 0, 1), WALL_E = Point3(1, 0, 0),
            WALL_S = Point3(0, 0, -1), WALL_W = Point3(-1, 0, 0) }
         vis_ok = vis and count(vis) == 4 and point_equal(vis.normal, normal[name] or Point3(0, 0, 1))
            and point_equal(vis.origin, origin) and point_equal(vis.start, local_region:get_bounds().min + origin)
            and point_equal(vis.fin, Point3.zero)
      end
      local opt_ok = name == 'TERRAIN' and opt and count(opt) == 1 and opt.is_terrain == true
         or name ~= 'TERRAIN' and opt == nil
      out.options_same = vis_ok == true and opt_ok == true
   end
   out.pass = CELL._accept(out)
   fx.rows[arm] = out
   log:always('V404CELL %s %s leg=%s generation=%d calls=%d expected=%d area=%d input=%s output=%s options=%s restored=%s refusal=%s err=%s',
      arm, out.pass and 'PASS' or 'FAIL', out.leg, out.generation, calls, out.expected_calls,
      area, tostring(out.input_same), tostring(out.output_same), tostring(out.options_same),
      tostring(out.hook_restored), tostring(refusal), out.err)
   return out
end

-- One round trip for the whole native matrix (the per-arm RPC costs ~8 s of
-- CEF eval each; 28 arms took ~4 min per leg). Same arms, same order, same
-- rows as the per-arm path; a throwing arm becomes a FAIL row, never a lost one.
local KINDS_ORDER = { 'BLOCK', 'ROOF', 'WALL_N', 'WALL_E', 'WALL_S', 'WALL_W', 'TERRAIN' }
local VARIANTS = { 'solid', 'masked', 'empty', 'foreign_getter', 'probe_helper', 'probe_instance', 'probe_class' }
function CELL.arm_all()
   assert(fx.ready, 'setup required')
   local results, all_pass, count_rows = {}, true, 0
   for _, kind in ipairs(KINDS_ORDER) do
      for _, variant in ipairs(VARIANTS) do
         local ok, row = pcall(CELL.arm, { kind = kind, variant = variant })
         if not ok then
            row = { arm = kind .. '_' .. variant, leg = fx.leg, generation = fx.generation, pass = false, err = tostring(row) }
            fx.rows[row.arm] = row
         end
         count_rows = count_rows + 1
         results[count_rows] = row
         if not row.pass then all_pass = false end
      end
   end
   return { pass = all_pass, count = count_rows, results = results, generation = fx.generation, leg = fx.leg }
end

function CELL.read()
   assert(fx.ready, 'setup required')
   local passed, failed = 0, 0
   for _, row in pairs(fx.rows) do
      if row.pass then passed = passed + 1 else failed = failed + 1 end
   end
   return { pass = failed == 0 and passed > 0, passed = passed, failed = failed,
      generation = fx.generation, leg = fx.leg }
end

function CELL.teardown()
   local n = count(fx.rows)
   fx.ready, fx.rows = false, {}
   log:always('V404CELL TEARDOWN PASS leg=%s generation=%d rows=%d entities=0 handles=0',
      tostring(fx.leg), fx.generation, n)
   return { pass = true, generation = fx.generation, rows = n, entities = 0, handles = 0 }
end

function CELL.drive(cmd, arg)
   assert(cmd == 'setup' or cmd == 'arm' or cmd == 'arm_all' or cmd == 'read' or cmd == 'teardown', 'unknown command')
   return CELL[cmd](arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file abb2fd46
