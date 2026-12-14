--[[
   V-264 real terrain-patch cell (route aoc:drive_v264 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). The remaining product gate (C-266/C-716): a disposable REAL patch
   (stonehearth:landmark:summon_stone:patch:dirt, ACE max_blocks 169) placed dry, next to a real water body, and
   rotated next to water; the full obstruction result, the placement order and a save/load, compared between the fix
   leg and the kill-switch control.
   The patch starts on the async stonehearth:on_added_to_world, so nothing is sampled from outside: two cell-scoped
   recorders on the live TerrainPatchComponent, active only for the cell's own patch ids and removed at cleanup:
     _ensure_water_obstruction  counts the native cube queries of that one call and digests the patch's
                                region_collision_shape (present, type, cubes) right after it; a patch marked `hold`
                                pauses the game there (the save fixture)
     _place_block               records the local placement order
   The fix counts these as cell_dry_skips (V264._in_cell), never the receipt.
     real_arm                     recorders on
     real_case{case,dx,dz,water,rotate,hold}  optional water body, the patch (turned 90 when rotate), placed
     real_state{case}             the recorded obstruction, placement order and completion of one case
     real_find{case,patch,water,pre}  after a load: the restored patch; the order recorder continues after the
                                  pre-save blocks
     real_resume{speed}           resume the game
     real_cleanup                 recorders off, water bodies and leftover patches destroyed, speed restored
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v264_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local PATCH = 'stonehearth:landmark:summon_stone:patch:dirt'
local fx = { by_id = {}, cases = {}, water = {}, armed = false }

local function _module()
   local V = require 'patches.v264_patchwater'
   assert(type(V) == 'table', 'v264 module missing')
   return V
end

local function _tp()
   local TP = radiant.mods.require('stonehearth.components.terrain_patch.terrain_patch_component')
   assert(type(TP) == 'table', 'TerrainPatchComponent missing')
   return TP
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   assert(o, 'no landing location')
   return o
end

local function _ground(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

local function _hash(s)
   local h = 5381
   for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
   return string.format('%08x', h)
end

-- the patch's region_collision_shape exactly as it stands: present, collision type, every cube (world-independent:
-- the region is local to the patch entity)
local function _rcs_digest(e)
   local out = { rcs_n = 0, rcs_type = -1, cubes = 0, area = 0, digest = '' }
   local rcs = e and e:is_valid() and e:get_component('region_collision_shape')
   if not rcs then return out end
   out.rcs_n = 1
   out.rcs_type = tonumber(rcs:get_region_collision_type()) or -1
   local r = rcs:get_region()
   local region = r and r:get()
   if not region then return out end
   local parts = {}
   for cube in region:each_cube() do
      parts[#parts + 1] = string.format('%d,%d,%d:%d,%d,%d', cube.min.x, cube.min.y, cube.min.z, cube.max.x, cube.max.y, cube.max.z)
   end
   table.sort(parts)
   out.cubes = #parts
   out.area = tonumber(region:get_area()) or -1
   out.digest = _hash(table.concat(parts, ';'))
   return out
end

function CELL.real_arm(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(not fx.armed, 'already armed')
      local TP = _tp()
      local V = _module()
      out.fix_wrapped_n = (rawget(TP, '_sperf_v264') == true) and 1 or 0
      fx.c0 = {}
      for k, v in pairs(V.counters) do fx.c0[k] = v end
      fx.inner_ewo = TP._ensure_water_obstruction
      fx.inner_pb = TP._place_block
      TP._ensure_water_obstruction = function(self, ...)
         local id = self._entity and self._entity:get_id()
         local rec = id and fx.by_id[id]
         if not rec then return fx.inner_ewo(self, ...) end
         local real_q = radiant.terrain.get_entities_in_cube
         local n = 0
         radiant.terrain.get_entities_in_cube = function(...) n = n + 1; return real_q(...) end
         V._in_cell = true
         local okc, errc = pcall(fx.inner_ewo, self, ...)
         V._in_cell = false
         radiant.terrain.get_entities_in_cube = real_q
         rec.calls = (rec.calls or 0) + 1
         rec.obstruction = _rcs_digest(self._entity)
         rec.obstruction.queries = n
         rec.obstruction.err = okc and '' or tostring(errc)
         if rec.hold then
            stonehearth.game_speed:set_game_speed(0, true)
            rec.held = true
         end
         if not okc then error(errc, 0) end
      end
      TP._place_block = function(self, location, ...)
         local id = self._entity and self._entity:get_id()
         local rec = id and fx.by_id[id]
         if rec then rec.order[#rec.order + 1] = string.format('%d,%d,%d', location.x, location.y, location.z) end
         return fx.inner_pb(self, location, ...)
      end
      fx.armed = true
      fx.speed0 = stonehearth.game_speed:get_game_speed()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function _counters(out)
   local V = _module()
   for _, k in ipairs({ 'calls', 'dry_skips', 'cell_dry_skips', 'wet_stock' }) do
      out['d_' .. k] = (V.counters[k] or 0) - ((fx.c0 and fx.c0[k]) or 0)
   end
end

function CELL.real_case(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.armed, 'recorders not armed')
      local case = tostring(arg and arg.case or 'dry')
      assert(fx.cases[case] == nil, 'case already run: ' .. case)
      local o = _origin()
      local p = _ground(o.x + (tonumber(arg and arg.dx) or 30), o.z + (tonumber(arg and arg.dz) or 30))
      out.base = string.format('%d,%d,%d', p.x, p.y, p.z)
      local water
      if arg and arg.water then
         -- a filled water body on the patch's own layer, inside its 13 x 13 spiral
         local region = Region3(Cube3(Point3(p.x + 2, p.y, p.z + 2), Point3(p.x + 5, p.y + 1, p.z + 5)))
         water = stonehearth.hydrology:create_water_body_with_region(region, 1)
         assert(water and water:is_valid(), 'no water body')
         fx.water[#fx.water + 1] = water
         out.water = water:get_id()
      end
      local e = radiant.entities.create_entity(PATCH, { owner = 'player_1' })
      if arg and arg.rotate then radiant.entities.turn_to(e, 90) end
      local rec = { case = case, entity = e, id = e:get_id(), order = {}, hold = (arg and arg.hold) and true or false }
      fx.by_id[rec.id] = rec
      fx.cases[case] = rec
      radiant.terrain.place_entity(e, p, { force_iconic = false })
      out.patch = rec.id
      out.facing = radiant.entities.get_facing(e)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function _case_out(rec, out)
   local ob = rec.obstruction or {}
   out.calls = rec.calls or 0
   out.queries = ob.queries or -1
   out.rcs_n = ob.rcs_n or -1
   out.rcs_type = ob.rcs_type or -1
   out.rcs_cubes = ob.cubes or -1
   out.rcs_area = ob.area or -1
   out.rcs_digest = ob.digest or ''
   out.ewo_err = ob.err or ''
   out.placed = #rec.order
   out.order_digest = _hash(table.concat(rec.order, ';'))
   out.order_list = table.concat(rec.order, ';')   -- the save fixture's pre-save order travels in the sidecar
   out.done_n = (rec.entity and not rec.entity:is_valid()) and 1 or 0
   out.held_n = rec.held and 1 or 0
end

function CELL.real_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local rec = fx.cases[tostring(arg and arg.case or '')]
      assert(rec, 'no such case')
      _case_out(rec, out)
      _counters(out)
      out.speed = stonehearth.game_speed:get_game_speed()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- After a load: the restored patch as the load's own activate left it (ACE re-ran _ensure_water_obstruction there,
-- before any cell could record it), then the order recorder follows the rest of the placement.
function CELL.real_find(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local e = radiant.entities.get_entity(tonumber(arg and arg.patch))
      assert(e and e:is_valid(), 'saved patch not found')
      local case = tostring(arg and arg.case or 'loaded')
      local rec = { case = case, entity = e, id = e:get_id(), order = {}, hold = false }
      -- the blocks placed before the save (the pause lands a tick late), so the order digest covers the whole sequence
      local pre = arg and arg.pre
      if type(pre) == 'string' and pre ~= '' then
         for item in pre:gmatch('[^;]+') do rec.order[#rec.order + 1] = item end
      end
      out.pre_placed = #rec.order
      rec.obstruction = _rcs_digest(e)
      rec.obstruction.queries = -1
      fx.by_id[rec.id] = rec
      fx.cases[case] = rec
      local tpc = e:get_component('stonehearth:terrain_patch')
      out.current_index = tpc and tpc._sv._current_index or -1
      out.max_index = tpc and tpc._sv._max_index or -1
      local w = radiant.entities.get_entity(tonumber(arg and arg.water))
      out.water_valid_n = (w and w:is_valid()) and 1 or 0
      if w and w:is_valid() then fx.water[#fx.water + 1] = w end
      _case_out(rec, out)
      _counters(out)
      out.speed = stonehearth.game_speed:get_game_speed()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_resume(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      stonehearth.game_speed:set_game_speed(tonumber(arg and arg.speed) or fx.speed0 or 1, true)
      out.speed = stonehearth.game_speed:get_game_speed()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_cleanup(arg)
   local out = { ok_n = 0, water_destroyed = 0, patches_destroyed = 0 }
   local errs = {}
   local ok, err = pcall(function()
      local TP = _tp()
      if fx.armed then
         TP._ensure_water_obstruction = fx.inner_ewo
         TP._place_block = fx.inner_pb
         fx.armed = false
      end
      _module()._in_cell = false
      for _, rec in pairs(fx.cases) do
         if rec.entity and rec.entity:is_valid() and not (arg and arg.keep_patches) then
            local okd, ed = pcall(radiant.entities.destroy_entity, rec.entity)
            if okd then out.patches_destroyed = out.patches_destroyed + 1 else errs[#errs + 1] = tostring(ed) end
         end
      end
      for _, w in ipairs(fx.water) do
         if w and w:is_valid() and not (arg and arg.keep_patches) then
            local okw, ew = pcall(function() stonehearth.hydrology:destroy_water_body(w) end)
            if not okw then okw, ew = pcall(radiant.entities.destroy_entity, w) end
            if okw then out.water_destroyed = out.water_destroyed + 1 else errs[#errs + 1] = tostring(ew) end
         end
      end
      if not (arg and arg.keep_speed) then stonehearth.game_speed:set_game_speed(fx.speed0 or 1, true) end
      out.speed = stonehearth.game_speed:get_game_speed()
      _counters(out)
      out.ok_n = 1
   end)
   out.destroy_err = table.concat(errs, ' | ')
   fx = { by_id = {}, cases = {}, water = {}, armed = false }
   if not ok then out.err = tostring(err); out.ok_n = 0 end
   return out
end

-- ---- delivery (G-962) ------------------------------------------------------------------------------------------------
-- The normal placement path: a fixture geomancer (a fresh citizen promoted to stonehearth:jobs:geomancer) and one
-- iconic dirt summon stone on the ground near town. The page then sends stonehearth:place_item_in_world (what the
-- item placer sends once the player has chosen a spot); the geomancer's own place_summon_stones task picks the stone up,
-- casts and places it, and the patch starts on its real on_added_to_world. No recorder and no cell flag here: the
-- first dry obstruction call books the product receipt. Observation is read-only: fix counters, entity state and one
-- listener on the stone's own on_added_to_world (where and when it entered the world, how far the geomancer stood;
-- batch273 v273a: the whole placement finished between two 5 s samples).
local dl = {}

local function _dl_state(out)
   local V = _module()
   for _, k in ipairs({ 'calls', 'dry_skips', 'cell_dry_skips', 'wet_stock' }) do
      out['d_' .. k] = (V.counters[k] or 0) - ((dl.c0 and dl.c0[k]) or 0)
   end
   out.in_cell_n = V._in_cell and 1 or 0
   out.recorders_n = fx.armed and 1 or 0
   local root, iconic = dl.root, dl.iconic
   out.root_valid_n = (root and root:is_valid()) and 1 or 0
   local rl = out.root_valid_n == 1 and radiant.entities.get_world_grid_location(root)
   out.root_in_world_n = rl and 1 or 0
   out.root_at = rl and string.format('%d,%d,%d', rl.x, rl.y, rl.z) or ''
   out.iconic_valid_n = (iconic and iconic:is_valid()) and 1 or 0
   local il = out.iconic_valid_n == 1 and radiant.entities.get_world_grid_location(iconic)
   out.iconic_in_world_n = il and 1 or 0
   local tpc = out.root_valid_n == 1 and root:get_component('stonehearth:terrain_patch')
   out.index = tpc and tpc._sv._current_index or -1
   out.max_index = tpc and tpc._sv._max_index or -1
   local g = dl.geomancer
   local job = g and g:is_valid() and g:get_component('stonehearth:job')
   local okj, uri = pcall(function() return job and job:get_job_uri() end)
   out.geomancer_job = okj and tostring(uri or '') or ''
   out.target = dl.target and string.format('%d,%d,%d', dl.target.x, dl.target.y, dl.target.z) or ''
   local a = dl.added
   out.added_n = a and 1 or 0
   out.added_at = a and a.at or ''
   out.added_geo_dist = a and a.geo_dist or -1
   out.added_iconic_in_world_n = a and a.iconic_in_world_n or -1
   out.speed = stonehearth.game_speed:get_game_speed()
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dl.root == nil and not fx.armed, 'a fixture is armed; cleanup first')
      local V = _module()
      out.fix_wrapped_n = (rawget(_tp(), '_sperf_v264') == true) and 1 or 0
      assert(V._in_cell == false, 'the cell flag must be down for the delivery')
      dl.c0 = {}
      for k, v in pairs(V.counters) do dl.c0[k] = v end
      local o = _origin()
      local pop = stonehearth.population:get_population('player_1')
      local g = pop:create_new_citizen()
      radiant.terrain.place_entity(g, _ground(o.x + 6, o.z + 6))
      g:add_component('stonehearth:job'):promote_to('stonehearth:jobs:geomancer')
      dl.geomancer = g
      local root = radiant.entities.create_entity(PATCH, { owner = 'player_1' })
      local efc = root:get_component('stonehearth:entity_forms')
      local iconic = efc and efc:get_iconic_entity()
      assert(iconic, 'the summon stone has no iconic form')
      radiant.terrain.place_entity(iconic, _ground(o.x + 8, o.z + 6))
      local inv = stonehearth.inventory:get_inventory('player_1')
      if inv and not inv:contains_item(iconic) then inv:add_item(iconic) end
      out.in_inventory_n = (inv and inv:contains_item(iconic)) and 1 or 0
      dl.root, dl.iconic = root, iconic
      dl.added = nil
      dl.listener = radiant.events.listen_once(root, 'stonehearth:on_added_to_world', function()
         local l = radiant.entities.get_world_grid_location(root)
         local gl = g:is_valid() and radiant.entities.get_world_grid_location(g)
         dl.added = {
            at = l and string.format('%d,%d,%d', l.x, l.y, l.z) or 'nil',
            geo_dist = (l and gl) and math.max(math.abs(l.x - gl.x), math.abs(l.z - gl.z)) or -1,
            iconic_in_world_n = (iconic:is_valid() and radiant.entities.get_world_grid_location(iconic)) and 1 or 0,
         }
         dl.listener = nil
      end)
      dl.target = _ground(o.x + (tonumber(arg and arg.dx) or 30), o.z + (tonumber(arg and arg.dz) or 30))
      out.root_id = root:get_id()
      out.iconic_id = iconic:get_id()
      out.geomancer_id = g:get_id()
      out.tx, out.ty, out.tz = dl.target.x, dl.target.y, dl.target.z
      _dl_state(out)
      log:always('V264DELIVER setup root=%d iconic=%d geomancer=%d target=%s', out.root_id, out.iconic_id, out.geomancer_id, out.target)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dl.c0, 'delivery fixture not armed')
      _dl_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0 }
   local errs = {}
   local ok, err = pcall(function()
      if dl.listener then dl.listener:destroy(); dl.listener = nil end
      for _, k in ipairs({ 'root', 'iconic', 'geomancer' }) do
         local e = dl[k]
         if e and e:is_valid() then
            local okd, ed = pcall(radiant.entities.destroy_entity, e)
            if okd and not e:is_valid() then out.destroyed_n = out.destroyed_n + 1 else errs[#errs + 1] = k .. ': ' .. tostring(ed) end
         end
      end
      out.ok_n = 1
   end)
   out.destroy_err = table.concat(errs, ' | ')
   dl = {}
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v264_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 49182a3e
