--[[
   V-520 in-VM cells (route aoc:drive_v520 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only).
   probe  record-only seam probe: before the StairsData hole-region fix can install, the three sinks
          and the only modifiable seam are bound IN THE GAME VM, not in an offline model:
            - StairsData._new (stock stairs_data.lua:232-276) and StairsData.dangerous_rotate (:310-355)
              on the live class from require 'stonehearth.lib.building.stairs_data';
            - the ACTIVE StairsData_FromJson: a global of template_utils' module environment (ACE
              :121-150 or stock :118-147), reached through getfenv(template_utils.load_template_as_temp)
              -- the sandbox has no debug.getupvalue, so the environment is the only path to the helper
              _json_to_data resolves at call time.
          type(getfenv)/type(debug.getupvalue)/type(setfenv); pins (basename:lo-hi) of _new,
          dangerous_rotate, the env's StairsData_FromJson and BuildingData_FromJson; whether the env is
          the module's own (not _G); the shared BuildingData:_init pin (:46-61); a synthetic _new({}) on
          a stairs with a one-cube hole to show the loss (model, no entity created).
   real   one disposable building through the REAL building service command bracket (the same
          _begin_command/_commit_data/_end_command do_command uses, building_service.lua:594-620):
          stairs (add_stairs_command), a one-cube hole (add_hole_command -> BuildingData:add_hole ->
          StairsData:_new), rotate_command (StairsData:rotate -> _new with the rotated hole), undo/redo
          through the building's op stack, dangerous_rotate on a fresh data object, the template export
          copy (get_template_save_data -> _new({})), the written template's JSON, the real import
          (load_template_as_temp -> StairsData_FromJson, captured at the service's add_data seam), then
          teardown (temp building, template file, building).
          Fix leg: every path keeps the hole (area 1, bounds rotated where rotated) and the cell never
          seeds. Control leg: the shipped add_hole already empties the hole, so the control seeds it
          through the one path stock keeps -- constructor argument 19 committed with mutate_data --
          before each later sink, and the sink empties it again; the written JSON gets the hole the same
          way so the import sink is decisive in both legs. Cell provenance: V520._cell_active routes the
          module's receipt to cell_kept; no product DELIVERED row is consumed.
   preview_setup / preview_cleanup   the server side of the CLIENT preview cell (tools/cells/v520preview.ps1): one
          disposable building with stairs and a one-cube hole through the real command bracket, its template
          written by the server's own two save calls, and the truth the client's preview is compared with (the
          stairs' world real region with the hole, the same stairs whole, the hole cube). The cleanup destroys
          the building and deletes the template.
]]

local CELL = {}
local PID_OWNER = 'player_1'

local function _pin(fn)
   if type(fn) ~= 'function' then return 'missing' end
   local ok, d = pcall(debug.getinfo, fn, 'S')
   if not ok or type(d) ~= 'table' then return 'noinfo' end
   local s = tostring(d.short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

local function _area(region)
   if region == nil then return -1 end
   local ok, a = pcall(function() return region:get_area() end)
   return (ok and type(a) == 'number') and a or -1
end

local function _bounds(region)
   if region == nil then return 'nil' end
   local ok, s = pcall(function()
      if region:get_area() == 0 then return 'empty' end
      local b = region:get_bounds()
      return tostring(b.min) .. '/' .. tostring(b.max)
   end)
   return ok and s or ('err:' .. tostring(s))
end

function CELL.probe(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      out.getfenv_type = type(rawget(_G, 'getfenv'))
      out.setfenv_type = type(rawget(_G, 'setfenv'))
      out.getupvalue_type = type(debug and debug.getupvalue)
      local StairsData = radiant.mods.require('stonehearth.lib.building.stairs_data')
      local BuildingData = radiant.mods.require('stonehearth.lib.building.building_data')
      out.stairs_new_pin = _pin(StairsData._new)
      out.stairs_dangerous_rotate_pin = _pin(StairsData.dangerous_rotate)
      out.stairs_rotate_pin = _pin(StairsData.rotate)
      out.stairs_init_pin = _pin(StairsData.__init)
      out.building_init_pin = _pin(BuildingData._init)
      out.building_add_hole_pin = _pin(BuildingData.add_hole)
      local TU = radiant.mods.require('stonehearth.lib.building.template_utils')
      out.template_utils_load_pin = _pin(TU.load_template_as_temp)
      out.template_utils_load_from_data_pin = _pin(TU.load_template_from_data)
      local Building = radiant.mods.require('stonehearth.components.building2.building')
      out.building_add_blueprint_pin = _pin(Building.add_blueprint)
      if type(rawget(_G, 'getfenv')) == 'function' then
         local env = getfenv(TU.load_template_as_temp)
         out.env_is_G_n = (env == _G) and 1 or 0
         out.env_fromjson_pin = _pin(rawget(env, 'StairsData_FromJson'))
         out.env_building_fromjson_pin = _pin(rawget(env, 'BuildingData_FromJson'))
         out.env_keys_n = 0
         for _ in pairs(env) do out.env_keys_n = out.env_keys_n + 1 end
      end
      -- the loss in a model: a stairs with a one-cube hole loses it through _new({}) (the template export copy).
      -- With the fix installed this copy KEEPS the hole: it runs under cell provenance so the model never consumes
      -- the product receipt (batch172 v172a: the probe's copy booked V520 DELIVERED #1 -- corrected here).
      local Point2, Point3, Region3, Cube3 = _radiant.csg.Point2, _radiant.csg.Point3, _radiant.csg.Region3, _radiant.csg.Cube3
      local V520 = require 'patches.v520_stairshole'
      local s = StairsData(0, 1, Point2(0, 0), Point2(3, 3), Point3(0, 0, 0), 3, 1, 'block', StairsData.EAST, '#D3D3D3', nil, nil, nil, nil, nil, nil, nil, false, Region3(Cube3(Point3(0, 0, 0), Point3(1, 1, 1))))
      out.model_hole_area = s.hole_region:get_area()
      local was_active = V520._cell_active
      V520._cell_active = true
      local okc, copy = pcall(function() return s:_new({}) end)
      V520._cell_active = was_active
      assert(okc, copy)
      out.model_copy_hole_area = copy.hole_region:get_area()
      out.model_loss_n = (out.model_hole_area > 0 and out.model_copy_hole_area == 0) and 1 or 0
      out.model_kept_n = (out.model_hole_area > 0 and out.model_copy_hole_area == out.model_hole_area) and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real(arg)
   local out = { ok_n = 0, seeded_n = 0, json_seeded_n = 0 }
   local Point3, Region3, Cube3 = _radiant.csg.Point3, _radiant.csg.Region3, _radiant.csg.Cube3
   local B = stonehearth.building
   local V520 = require 'patches.v520_stairshole'
   local StairsData = radiant.mods.require('stonehearth.lib.building.stairs_data')
   local TU = radiant.mods.require('stonehearth.lib.building.template_utils')
   local fx = {}
   local c0 = {}
   for k, v in pairs(V520.counters) do c0[k] = v end
   V520._cell_active = true
   out.fix_installed_n = rawget(StairsData, '_aoc_v520') == true and 1 or 0
   out.gate_on_n = radiant.util.get_config('v520_fix', false) == true and 1 or 0

   local steps, steps_ok = 0, 0
   local function step(name, fn)
      steps = steps + 1
      local ok, err = pcall(fn)
      out['step_' .. name .. '_n'] = ok and 1 or 0
      if ok then steps_ok = steps_ok + 1 else out['err_' .. name] = tostring(err) end
      return ok
   end
   -- the service's own command bracket (do_command :594-620); a throwing body ends the transaction without a commit
   local function cmd(fn)
      B:_begin_command(fx.building_id)
      local ok, r = pcall(fn)
      if not ok then
         pcall(B._end_command, B, fx.building_id)
         error(r, 0)
      end
      B:_commit_data(fx.building_id)
      B:_end_command(fx.building_id)
      return r
   end
   local function data() return B:get_data(fx.bid) end
   -- control only: constructor argument 19 is the one path the shipped code keeps a hole on
   local function seed(local_hole)
      local d = data()
      local s = StairsData(d.building_id, d.bid, d.p1, d.p2, d.origin, d.height, d.stride, d.style, d.facing, d.stairs_brush,
                           d.fixtures, d.masks, d.masked, d.supports, d.supported, d.adjacent, d.color_region, d.invalid_placement, local_hole)
      cmd(function() B:mutate_data(s:deferred_build()) end)
      out.seeded_n = out.seeded_n + 1
      return _area(data().hole_region)
   end

   step('setup', function()
      local base
      local pop = stonehearth.population:get_population('player_1')
      for _, c in pop:get_citizens():each() do
         if c and c:is_valid() then base = radiant.entities.get_world_grid_location(c) break end
      end
      assert(base, 'no citizen for a base point')
      base = base + Point3(14, 0, 14)
      fx.building_id = B:_create_new_building('player_1')
      fx.bid = cmd(function()
         return B:add_stairs_command(fx.building_id, base, base + Point3(4, 0, 4), 3, 1, 'block', StairsData.EAST, '#D3D3D3')
      end)
      local d = data()
      out.building_id = fx.building_id
      out.bid = fx.bid
      out.shape_area = _area(d.shape)
      out.facing0 = tostring(d.facing)
      local first
      for cube in d:get_world_shape():each_cube() do first = cube break end
      assert(first, 'stairs shape empty')
      fx.cube_w = Cube3(first.min, first.min + Point3(1, 1, 1))
      local o = d:get_world_origin()
      fx.hole_local = Region3(Cube3(fx.cube_w.min - o, fx.cube_w.max - o))
      out.hole_local_bounds = _bounds(fx.hole_local)
   end)

   step('add_hole', function()
      cmd(function() B:add_hole_command(fx.building_id, { [fx.bid] = true }, fx.cube_w) end)
      local d = data()
      out.add_hole_area = _area(d.hole_region)
      out.add_hole_bounds = _bounds(d.hole_region)
      out.add_shape_minus_hole = _area(d:get_shape())
      if out.add_hole_area == 0 then
         out.pre_rotate_hole_area = seed(fx.hole_local)
      else
         out.pre_rotate_hole_area = out.add_hole_area
      end
      out.pre_rotate_hole_bounds = _bounds(data().hole_region)
   end)

   step('rotate', function()
      cmd(function() B:rotate_command(fx.building_id, { [fx.bid] = true }) end)
      local d = data()
      out.facing1 = tostring(d.facing)
      out.facing_changed_n = (out.facing1 ~= out.facing0) and 1 or 0
      out.rotate_hole_area = _area(d.hole_region)
      out.rotate_hole_bounds = _bounds(d.hole_region)
      out.rotate_bounds_changed_n = (out.rotate_hole_area > 0 and out.rotate_hole_bounds ~= out.pre_rotate_hole_bounds) and 1 or 0
   end)

   step('undo_redo', function()
      B:undo(fx.building_id)
      local d = data()
      out.undo_hole_area = _area(d.hole_region)
      out.undo_hole_bounds = _bounds(d.hole_region)
      out.undo_facing = tostring(d.facing)
      B:redo(fx.building_id)
      d = data()
      out.redo_hole_area = _area(d.hole_region)
      out.redo_hole_bounds = _bounds(d.hole_region)
      out.redo_facing = tostring(d.facing)
   end)

   -- pure: a fresh data object with the hole (argument 19), rotated in place about the stairs' middle
   step('dangerous_rotate', function()
      local d = data()
      local probe = StairsData(d.building_id, d.bid, d.p1, d.p2, d.origin, d.height, d.stride, d.style, d.facing, d.stairs_brush,
                               nil, nil, nil, nil, nil, nil, nil, false, fx.hole_local)
      out.drot_before_area = _area(probe.hole_region)
      local before = _bounds(probe.hole_region)
      probe:dangerous_rotate(probe:get_world_origin() + Point3(2, 0, 2), 90)
      out.drot_hole_area = _area(probe.hole_region)
      out.drot_hole_bounds = _bounds(probe.hole_region)
      out.drot_bounds_changed_n = (out.drot_hole_area > 0 and out.drot_hole_bounds ~= before) and 1 or 0
   end)

   step('template_export', function()
      local building = B:get_building(fx.building_id)
      assert(building, 'building missing')
      if _area(data().hole_region) == 0 then
         out.pre_export_hole_area = seed(fx.hole_local)
      else
         out.pre_export_hole_area = _area(data().hole_region)
      end
      -- save_template's own two calls (:275-280), split so the generated id is known
      local template, template_id = TU.get_template_save_data(building, nil)
      assert(type(template) == 'table' and type(template.data) == 'table', 'no template data')
      fx.template_id = template_id
      out.template_id = tostring(template_id)
      local exp = template.data[fx.bid]
      assert(exp, 'exported stairs entry missing')
      out.export_hole_area = _area(exp.hole_region)
      out.export_hole_bounds = _bounds(exp.hole_region)
      if out.export_hole_area == 0 then
         -- control: the shipped export copy emptied it; the file gets the hole so the import sink is decisive
         exp.hole_region = fx.hole_local
         out.json_seeded_n = 1
      end
      TU.save_template_data(template, template_id)
      fx.template_saved = true
      local json = TU.load_template_data(template_id)
      local entry = json and json.data and (json.data[tostring(fx.bid)] or json.data[fx.bid])
      out.json_entry_n = entry and 1 or 0
      out.json_hole_kind = entry and type(entry.hole_region) or 'none'
      if entry and entry.hole_region ~= nil then
         local r = Region3()
         r:load(entry.hole_region)
         out.json_hole_area = _area(r)
         out.json_hole_bounds = _bounds(r)
      else
         out.json_hole_area = -1
         out.json_hole_bounds = 'none'
      end
   end)

   -- the REAL server placement (ACE BuildingService:load_building :34-41 -> template_utils.load_template_from_data
   -- :636-769): a NEW building gets the template's blueprints, rotated 90 degrees about rot_point (dangerous_rotate on
   -- every blueprint). The client temp preview (load_template_as_temp) is client-only and is not driven here.
   step('template_import', function()
      assert(fx.template_saved, 'no template saved')
      local o = data():get_world_origin()
      local placed_id = B:load_building(PID_OWNER, fx.template_id, Point3(0, 0, 0), o + Point3(2, 0, 2), 90)
      assert(placed_id, 'load_building returned nothing')
      fx.placed_id = placed_id
      out.placed_building_id = placed_id
      local pb = B:get_building(placed_id)
      assert(pb, 'placed building missing')
      local found, blueprints = nil, 0
      for _, bp in pb:get('stonehearth:build2:building'):get_blueprints():each() do
         blueprints = blueprints + 1
         local dd = bp:get('stonehearth:build2:blueprint'):get_data()
         if dd and dd.get_uri and dd:get_uri() == StairsData.URI then found = dd end
      end
      out.placed_blueprints = blueprints
      out.import_captured_n = found and 1 or 0
      out.import_hole_area = found and _area(found.hole_region) or -1
      out.import_hole_bounds = found and _bounds(found.hole_region) or 'none'
      out.import_facing = found and tostring(found.facing) or ''
      out.import_facing_changed_n = (found and out.import_facing ~= out.facing0) and 1 or 0
      -- placed with a 90-degree rotation: a kept hole is non-empty and no longer at the JSON's (unrotated) bounds
      out.import_rotated_n = (out.import_hole_area > 0 and out.import_hole_bounds ~= out.json_hole_bounds) and 1 or 0
   end)

   step('cleanup', function()
      if fx.placed_id then
         B:destroy_building(fx.placed_id)
         out.placed_gone_n = (B:get_building(fx.placed_id) == nil) and 1 or 0
      end
      if fx.template_saved then
         out.template_removed = tostring(TU.delete_template(fx.template_id))
         fx.template_saved = false
         local again
         pcall(function() again = TU.load_template_data(fx.template_id) end)
         out.template_gone_n = (again == nil) and 1 or 0
      end
      if fx.building_id then
         B:destroy_building(fx.building_id)
         out.building_gone_n = (B:get_building(fx.building_id) == nil) and 1 or 0
      end
   end)

   V520._cell_active = false
   for k, v in pairs(V520.counters) do
      out['c_' .. k] = v
      out['d_' .. k] = v - (c0[k] or 0)
   end
   out.steps = steps
   out.steps_ok = steps_ok
   out.ok_n = (steps_ok == steps) and 1 or 0
   return out
end

-- Persistence leg (G-803 applicable persistent-state cell): `persist` builds the disposable building with the stairs
-- and the hole through the real command bracket and LEAVES it for the save (the fix keeps the hole at add_hole; the
-- control seeds it through constructor argument 19 so the save carries a hole in both legs); `verify` (after a load,
-- arg.building_id / arg.bid / arg.hole_bounds from the sidecar) reads the restored blueprint data, then runs a real
-- rotate_command on the restored class (fix: hole kept and rotated; control: emptied) and destroys the building.
function CELL.persist(arg)
   local out = { ok_n = 0, seeded_n = 0 }
   local Point3, Region3, Cube3 = _radiant.csg.Point3, _radiant.csg.Region3, _radiant.csg.Cube3
   local B = stonehearth.building
   local StairsData = radiant.mods.require('stonehearth.lib.building.stairs_data')
   local ok, err = pcall(function()
      out.fix_installed_n = rawget(StairsData, '_aoc_v520') == true and 1 or 0
      local base
      local pop = stonehearth.population:get_population(PID_OWNER)
      for _, c in pop:get_citizens():each() do
         if c and c:is_valid() then base = radiant.entities.get_world_grid_location(c) break end
      end
      assert(base, 'no citizen for a base point')
      base = base + Point3(-16, 0, 14)
      local building_id = B:_create_new_building(PID_OWNER)
      local function cmd(fn)
         B:_begin_command(building_id)
         local okc, r = pcall(fn)
         if not okc then pcall(B._end_command, B, building_id); error(r, 0) end
         B:_commit_data(building_id)
         B:_end_command(building_id)
         return r
      end
      local bid = cmd(function()
         return B:add_stairs_command(building_id, base, base + Point3(4, 0, 4), 3, 1, 'block', StairsData.EAST, '#D3D3D3')
      end)
      local d = B:get_data(bid)
      local first
      for cube in d:get_world_shape():each_cube() do first = cube break end
      assert(first, 'stairs shape empty')
      local cube_w = Cube3(first.min, first.min + Point3(1, 1, 1))
      cmd(function() B:add_hole_command(building_id, { [bid] = true }, cube_w) end)
      d = B:get_data(bid)
      out.add_hole_area = _area(d.hole_region)
      if out.add_hole_area == 0 then
         local o = d:get_world_origin()
         local hole_local = Region3(Cube3(cube_w.min - o, cube_w.max - o))
         local s = StairsData(d.building_id, d.bid, d.p1, d.p2, d.origin, d.height, d.stride, d.style, d.facing, d.stairs_brush,
                              d.fixtures, d.masks, d.masked, d.supports, d.supported, d.adjacent, d.color_region, d.invalid_placement, hole_local)
         cmd(function() B:mutate_data(s:deferred_build()) end)
         out.seeded_n = 1
         d = B:get_data(bid)
      end
      out.building_id = building_id
      out.bid = bid
      out.hole_area = _area(d.hole_region)
      out.hole_bounds = _bounds(d.hole_region)
      out.facing = tostring(d.facing)
      out.shape_area = _area(d.shape)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.verify(arg)
   local out = { ok_n = 0 }
   local B = stonehearth.building
   local StairsData = radiant.mods.require('stonehearth.lib.building.stairs_data')
   local V520 = require 'patches.v520_stairshole'
   local ok, err = pcall(function()
      out.fix_installed_n = rawget(StairsData, '_aoc_v520') == true and 1 or 0
      local building_id = tonumber(arg and arg.building_id) or -1
      local bid = tonumber(arg and arg.bid) or -1
      local saved_bounds = tostring(arg and arg.hole_bounds or '')
      local b = B:get_building(building_id)
      out.building_present_n = b and 1 or 0
      assert(b, 'restored building missing')
      out.has_data_n = B:has_data(bid) and 1 or 0
      assert(B:has_data(bid), 'restored stairs data missing')
      local d = B:get_data(bid)
      out.loaded_hole_area = _area(d.hole_region)
      out.loaded_hole_bounds = _bounds(d.hole_region)
      out.loaded_facing = tostring(d.facing)
      out.loaded_equal_n = (out.loaded_hole_area > 0 and out.loaded_hole_bounds == saved_bounds) and 1 or 0
      out.loaded_shape_minus_hole = _area(d:get_shape())
      -- a real rotate on the restored class: the sink after a load
      local c0 = {}
      for k, v in pairs(V520.counters) do c0[k] = v end
      V520._cell_active = true
      B:_begin_command(building_id)
      local okr, r = pcall(function() B:rotate_command(building_id, { [bid] = true }) end)
      if not okr then pcall(B._end_command, B, building_id); V520._cell_active = false; error(r, 0) end
      B:_commit_data(building_id)
      B:_end_command(building_id)
      V520._cell_active = false
      d = B:get_data(bid)
      out.rotated_facing = tostring(d.facing)
      out.rotated_facing_changed_n = (out.rotated_facing ~= out.loaded_facing) and 1 or 0
      out.rotated_hole_area = _area(d.hole_region)
      out.rotated_hole_bounds = _bounds(d.hole_region)
      out.rotated_moved_n = (out.rotated_hole_area > 0 and out.rotated_hole_bounds ~= out.loaded_hole_bounds) and 1 or 0
      for k, v in pairs(V520.counters) do out['d_' .. k] = v - (c0[k] or 0) end
      B:destroy_building(building_id)
      out.building_gone_n = (B:get_building(building_id) == nil) and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Client preview leg (tools/cells/v520preview.ps1; the client half is patches.v520_previewhole, gate
-- v520_preview_fix). The server fix keeps the hole at add_hole and in the export in both legs of that cell; without
-- it (v520_fix=false) the hole is seeded through constructor argument 19 and into the written JSON as `real` does,
-- and the reply says so.
local PREVIEW = nil

function CELL.preview_setup(arg)
   local out = { ok_n = 0, seeded_n = 0, json_seeded_n = 0 }
   local Point3, Region3, Cube3 = _radiant.csg.Point3, _radiant.csg.Region3, _radiant.csg.Cube3
   local B = stonehearth.building
   local V520 = require 'patches.v520_stairshole'
   local StairsData = radiant.mods.require('stonehearth.lib.building.stairs_data')
   local TU = radiant.mods.require('stonehearth.lib.building.template_utils')
   local fx = {}
   V520._cell_active = true
   local ok, err = pcall(function()
      assert(PREVIEW == nil, 'a preview fixture is already up; run preview_cleanup first')
      out.server_fix_installed_n = rawget(StairsData, '_aoc_v520') == true and 1 or 0
      local base
      local pop = stonehearth.population:get_population(PID_OWNER)
      for _, c in pop:get_citizens():each() do
         if c and c:is_valid() then base = radiant.entities.get_world_grid_location(c) break end
      end
      assert(base, 'no citizen for a base point')
      base = base + Point3(-16, 0, -18)
      fx.building_id = B:_create_new_building(PID_OWNER)
      PREVIEW = fx
      local function cmd(fn)
         B:_begin_command(fx.building_id)
         local okc, r = pcall(fn)
         if not okc then pcall(B._end_command, B, fx.building_id); error(r, 0) end
         B:_commit_data(fx.building_id)
         B:_end_command(fx.building_id)
         return r
      end
      fx.bid = cmd(function()
         return B:add_stairs_command(fx.building_id, base, base + Point3(4, 0, 4), 3, 1, 'block', StairsData.EAST, '#D3D3D3')
      end)
      local d = B:get_data(fx.bid)
      local first
      for cube in d:get_world_shape():each_cube() do first = cube break end
      assert(first, 'stairs shape empty')
      local cube_w = Cube3(first.min, first.min + Point3(1, 1, 1))
      local o = d:get_world_origin()
      local hole_local = Region3(Cube3(cube_w.min - o, cube_w.max - o))
      cmd(function() B:add_hole_command(fx.building_id, { [fx.bid] = true }, cube_w) end)
      d = B:get_data(fx.bid)
      out.add_hole_area = _area(d.hole_region)
      if out.add_hole_area == 0 then
         local s = StairsData(d.building_id, d.bid, d.p1, d.p2, d.origin, d.height, d.stride, d.style, d.facing, d.stairs_brush,
                              d.fixtures, d.masks, d.masked, d.supports, d.supported, d.adjacent, d.color_region, d.invalid_placement, hole_local)
         cmd(function() B:mutate_data(s:deferred_build()) end)
         out.seeded_n = 1
         d = B:get_data(fx.bid)
      end
      out.building_id = fx.building_id
      out.bid = fx.bid
      out.hole_area = _area(d.hole_region)
      out.hole_bounds = _bounds(d.hole_region)
      out.hole_x, out.hole_y, out.hole_z = cube_w.min.x, cube_w.min.y, cube_w.min.z
      out.shape_area = _area(d.shape)
      -- the truth for the preview: the stairs as placed (shape - hole, painted) and the same stairs without a hole
      local real = d:get_world_real_region()
      out.real_area = _area(real)
      out.real_bounds = _bounds(real)
      local whole = StairsData(d.building_id, d.bid, d.p1, d.p2, d.origin, d.height, d.stride, d.style, d.facing, d.stairs_brush)
      out.whole_area = _area(whole:get_world_real_region())
      -- the server's own save (building_service.lua:408-419, host branch): get_template_save_data + save_template_data
      local building = B:get_building(fx.building_id)
      local template, template_id = TU.get_template_save_data(building, nil)
      assert(type(template) == 'table' and type(template.data) == 'table' and template_id, 'no template data')
      local exp = template.data[fx.bid]
      assert(exp, 'exported stairs entry missing')
      out.export_hole_area = _area(exp.hole_region)
      if out.export_hole_area == 0 then
         exp.hole_region = hole_local
         out.json_seeded_n = 1
      end
      TU.save_template_data(template, template_id)
      fx.template_id = template_id
      out.template_id = tostring(template_id)
      local json = TU.load_template_data(template_id)
      local entry = json and json.data and (json.data[tostring(fx.bid)] or json.data[fx.bid])
      out.json_hole_area = -1
      if entry and entry.hole_region ~= nil then
         local r = Region3()
         r:load(entry.hole_region)
         out.json_hole_area = _area(r)
      end
      out.ok_n = 1
   end)
   V520._cell_active = false
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.preview_cleanup(arg)
   local out = { ok_n = 0, had_fixture_n = PREVIEW and 1 or 0 }
   local B = stonehearth.building
   local TU = radiant.mods.require('stonehearth.lib.building.template_utils')
   local fx = PREVIEW
   PREVIEW = nil
   local ok, err = pcall(function()
      if fx == nil then
         out.ok_n = 1
         return
      end
      if fx.template_id then
         out.template_removed = tostring(TU.delete_template(fx.template_id))
         -- a deleted template reads as nothing or as a table without a header; the cell also looks at the file
         local gone = true
         pcall(function()
            local again = TU.load_template_data(fx.template_id)
            gone = (again == nil) or (again.header == nil)
         end)
         out.template_gone_n = gone and 1 or 0
      end
      if fx.building_id then
         if B:get_building(fx.building_id) ~= nil then B:destroy_building(fx.building_id) end
         out.building_gone_n = (B:get_building(fx.building_id) == nil) and 1 or 0
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v520_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 177d5484
