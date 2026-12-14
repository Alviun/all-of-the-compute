--[[
   V-425 cell (route aoc:drive_v425 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only, read-only).

   Question: does the unused native `_physics:get_entities_in_tile(point, 0)`
   (release-949 RTTI: (Point3, int grid) -> object) return the same entity set
   and the same `pairs` order as the Cube3(point) wrapper behind
   radiant.terrain.get_entities_at_point (references/radiant/modules/terrain.lua
   :278-281 -> :232-244)? The finding's own gate: the smallest set-, order-,
   filter-, error- or lifecycle-diff closes the global replacement; fewer than
   10 000 calls in stress or a corrected net under 10 ms/min is BOM.

   `run` samples real points of the running world (citizens, storages, the
   landing spot, a terrain grid around it, underground, void, far edge), calls
   both APIs per point, compares id sets and pairs sequences, and times both
   over `reps` repetitions. Nothing is mutated.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v425cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local function _now_us()
   local host = rawget(_G, '_host')
   if host and type(host.get_realtime_us) == 'function' then return host:get_realtime_us() end
   return radiant.get_realtime() * 1000000
end

local function _seq(t)
   local order, set, n = {}, {}, 0
   if type(t) ~= 'table' then return nil, nil, 0 end
   for id in pairs(t) do
      n = n + 1
      order[n] = tostring(id)
      set[id] = true
   end
   return order, set, n
end

local function _same_set(a, b)
   for id in pairs(a) do if not b[id] then return false end end
   for id in pairs(b) do if not a[id] then return false end end
   return true
end

local function _same_order(a, b)
   if #a ~= #b then return false end
   for i = 1, #a do if a[i] ~= b[i] then return false end end
   return true
end

local function _points()
   local pts = {}
   local function add(p, tag) if p then pts[#pts + 1] = { p = p, tag = tag } end end
   local origin = nil
   pcall(function()
      local town = stonehearth.town:get_town('player_1')
      origin = town and town:get_landing_location()
   end)
   if not origin then
      pcall(function()
         local pop = stonehearth.population:get_population('player_1')
         for _, c in pop:get_citizens():each() do
            origin = radiant.entities.get_world_grid_location(c)
            if origin then break end
         end
      end)
   end
   origin = origin or Point3(0, 0, 0)
   add(origin, 'landing')
   pcall(function()
      local pop = stonehearth.population:get_population('player_1')
      local n = 0
      for _, c in pop:get_citizens():each() do
         local p = radiant.entities.get_world_grid_location(c)
         if p then n = n + 1; add(p, 'citizen'); add(Point3(p.x, p.y + 1, p.z), 'citizen_head') end
         if n >= 8 then break end
      end
   end)
   pcall(function()
      local inv = stonehearth.inventory:get_inventory('player_1')
      local n = 0
      for _, group in pairs((inv and inv._sv and inv._sv._storage) or {}) do
         for _, se in pairs(group) do
            if se and se:is_valid() then
               local p = radiant.entities.get_world_grid_location(se)
               if p then n = n + 1; add(p, 'storage'); add(Point3(p.x + 1, p.y, p.z), 'storage_x1') end
            end
            if n >= 8 then break end
         end
         if n >= 8 then break end
      end
   end)
   for dx = -8, 8, 4 do
      for dz = -8, 8, 4 do
         local base = Point3(origin.x + dx, origin.y, origin.z + dz)
         local p = base
         pcall(function()
            local on = radiant.terrain.get_point_on_terrain(base)
            if on then p = on end
         end)
         add(p, 'terrain')
         add(Point3(p.x, p.y - 3, p.z), 'underground')
      end
   end
   add(Point3(origin.x, origin.y + 60, origin.z), 'void')
   add(Point3(origin.x + 2000, origin.y, origin.z + 2000), 'far_edge')
   add(Point3(origin.x - 2000, origin.y, origin.z), 'far_edge_neg')
   return pts
end

function CELL.run(arg)
   local reps = tonumber(arg and arg.reps) or 200
   local out = { ok = true, ok_n = 1, points = 0, api_tile = false, tile_err = 0, tile_err_text = '', tile_shape_bad = 0,
                 equal_sets = 0, equal_order = 0, diff_sets = 0, diff_order = 0, nonempty = 0,
                 cube_us_per_call = -1, tile_us_per_call = -1, examples = '', err = '' }
   local okp, pts = pcall(_points)
   if not okp then out.ok = false; out.ok_n = 0; out.err = tostring(pts); return out end
   out.points = #pts
   local examples = {}
   for _, e in ipairs(pts) do
      local cube = _physics:get_entities_in_cube(Cube3(e.p), 0)
      local okt, tile = pcall(function() return _physics:get_entities_in_tile(e.p, 0) end)
      if not okt then
         out.tile_err = out.tile_err + 1
         if out.tile_err_text == '' then out.tile_err_text = tostring(tile) end
      else
         out.api_tile = true
         local co, cs, cn = _seq(cube)
         local to, ts = _seq(tile)
         if to == nil then
            out.tile_shape_bad = out.tile_shape_bad + 1
            if #examples < 5 then examples[#examples + 1] = e.tag .. ':shape=' .. type(tile) end
         else
            if cn > 0 then out.nonempty = out.nonempty + 1 end
            if _same_set(cs, ts) then
               out.equal_sets = out.equal_sets + 1
               if _same_order(co, to) then out.equal_order = out.equal_order + 1 else
                  out.diff_order = out.diff_order + 1
                  if #examples < 5 then examples[#examples + 1] = e.tag .. ':order cube=[' .. table.concat(co, ',') .. '] tile=[' .. table.concat(to, ',') .. ']' end
               end
            else
               out.diff_sets = out.diff_sets + 1
               if #examples < 5 then examples[#examples + 1] = e.tag .. ':set cube=[' .. table.concat(co, ',') .. '] tile=[' .. table.concat(to, ',') .. ']' end
            end
         end
      end
   end
   out.examples = table.concat(examples, ' | ')
   -- Timing: both forms over the same points, reps rounds each.
   if #pts > 0 then
      local a = _now_us()
      for _ = 1, reps do for _, e in ipairs(pts) do _physics:get_entities_in_cube(Cube3(e.p), 0) end end
      local b = _now_us()
      out.cube_us_per_call = (b - a) / (reps * #pts)
      if out.api_tile and out.tile_err == 0 then
         local c = _now_us()
         for _ = 1, reps do for _, e in ipairs(pts) do _physics:get_entities_in_tile(e.p, 0) end end
         local d = _now_us()
         out.tile_us_per_call = (d - c) / (reps * #pts)
      end
   end
   log:always('V425CELL points=%d api=%s tile_err=%d shape_bad=%d nonempty=%d equal_sets=%d equal_order=%d diff_sets=%d diff_order=%d cube_us=%.2f tile_us=%.2f examples=%s',
      out.points, tostring(out.api_tile), out.tile_err, out.tile_shape_bad, out.nonempty, out.equal_sets, out.equal_order, out.diff_sets, out.diff_order,
      out.cube_us_per_call, out.tile_us_per_call, out.examples ~= '' and out.examples or '-')
   return out
end

-- Information only (batch113: the point form returned nothing wherever the cube
-- found entities). physics_service.lua:74-81 calls the sibling
-- get_physics_entities_in_tile with dirty-TILE coordinates, so `(point, 0)` may
-- be a tile index rather than a world point. Reports, for every point where the
-- cube is nonempty, whether the cube's ids are contained in the tile-index
-- result for index = floor(p / 16). A superset is extra filtering work, never a
-- drop-in replacement; this arm makes no membership claim.
function CELL.alt()
   local out = { ok = true, ok_n = 1, points = 0, superset16 = 0, nonempty16 = 0, empty16 = 0, err = '', example = '' }
   local okp, pts = pcall(_points)
   if not okp then out.ok = false; out.ok_n = 0; out.err = tostring(pts); return out end
   for _, e in ipairs(pts) do
      local _, cs, cn = _seq(_physics:get_entities_in_cube(Cube3(e.p), 0))
      if cn > 0 then
         out.points = out.points + 1
         local idx = Point3(math.floor(e.p.x / 16), math.floor(e.p.y / 16), math.floor(e.p.z / 16))
         local okt, tile = pcall(function() return _physics:get_entities_in_tile(idx, 0) end)
         if okt and type(tile) == 'table' then
            local _, ts, tn = _seq(tile)
            if tn > 0 then out.nonempty16 = out.nonempty16 + 1 else out.empty16 = out.empty16 + 1 end
            local sup = true
            for id in pairs(cs) do if not ts[id] then sup = false; break end end
            if sup then out.superset16 = out.superset16 + 1 end
            if out.example == '' or (sup and not out.example:find('superset=true', 1, true)) then
               out.example = e.tag .. ' idx=' .. tostring(idx) .. ' tile_n=' .. tn .. ' cube_n=' .. cn .. ' superset=' .. tostring(sup)
            end
         elseif out.err == '' then
            out.err = okt and ('shape=' .. type(tile)) or tostring(tile)
         end
      end
   end
   log:always('V425CELL alt points=%d superset16=%d nonempty16=%d empty16=%d example=%s err=%s',
      out.points, out.superset16, out.nonempty16, out.empty16, out.example ~= '' and out.example or '-', out.err ~= '' and out.err or '-')
   return out
end

function CELL.drive(cmd, arg)
   assert(cmd == 'run' or cmd == 'alt', 'unknown command')
   return CELL[cmd](arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a42fd9a1
