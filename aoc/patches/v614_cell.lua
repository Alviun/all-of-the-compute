--[[
   V-614 real carrier on demand (route aoc:drive_v614 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). A disposable 1x1 farm field through the real farming service, tilled and
   planted with ACE's paddy crop (stonehearth_ace:crops:paddy_crop, require_flooding) exactly as a farmer would
   (notify_till_location_finished + plant_crop_at, the V-563 form), in ONE synchronous RPC per step so no farmer AI
   touches it. The water state is driven through the field's own flood path (_set_flooded -> _set_crops_flooded ->
   growing:set_flooded), the stage change through the persistent timer's own fire(now) (what TimeTracker calls).
   Readings: the crop's growth timer (present / active / duration / expiry), booked progress, enabled flag, stage.
     real_setup{dx,dz}     field, till, paddy; snapshot
     real_flood{flooded}   the field's flood callback (true / false)
     real_modifier{m}      growing:set_environmental_growth_time_modifier(m) (the climate path); m=null restores
     real_fire             fire the active growth timer once (the real callback) -> stage change
     real_state            readings
     real_find{field_id,crop_id}  the load half: resolve a saved fixture (no drive)
     real_cleanup          crop + field destroyed, modifier restored
   Cell-driven steps run under V614._in_cell (cell_cleared/cell_created), never the receipt.
   The delivery fixture (deliver_setup / deliver_water / deliver_drain / deliver_cleanup, below) never raises it.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v614_cell'))
local Point3 = _radiant.csg.Point3

local CROP = 'stonehearth_ace:crops:paddy_crop'
local SESSION = { player_id = 'player_1' }

local fx = {}

local function _module()
   local V = require 'patches.v614_paddytimer'
   assert(type(V) == 'table', 'v614 module missing')
   return V
end

local function _counters(out)
   local V = _module()
   local c = V.counters
   out.v614_module_n = c and 1 or 0
   if c then for k, v in pairs(c) do out['v614_' .. k] = v end end
   if fx.counters0 and c then for k, v in pairs(c) do out['d_' .. k] = v - (fx.counters0[k] or 0) end end
   out.v614_in_cell_n = V._in_cell and 1 or 0
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin (landing location or citizen)')
   return o
end

local function _ground(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

local function _gc()
   assert(fx.crop and fx.crop:is_valid(), 'no crop')
   local gc = fx.crop:get_component('stonehearth:growing')
   assert(gc, 'crop has no growing component')
   return gc
end

local function _now()
   local ok, t = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return ok and tonumber(t) or -1
end

local function _state(out)
   local gc = _gc()
   local h = gc._sv._growth_timer
   out.timer_n = h and 1 or 0
   out.timer_id = h and tostring(h) or ''
   local okA, active = pcall(function() return h and h.is_active and h:is_active() end)
   out.active_n = (okA and active) and 1 or 0
   local okD, dur = pcall(function() return h and h:get_duration() end)
   out.duration = (okD and type(dur) == 'number') and dur or -1
   local okE, exp = pcall(function() return h and h:get_expire_time() end)
   out.expire = (okE and type(exp) == 'number') and exp or -1
   out.progress = tonumber(gc._sv._current_growth_recalculate_progress) or -1
   out.enabled_n = gc._sv._enabled and 1 or 0
   out.flooded_n = gc._sv._is_flooded and 1 or 0
   out.uncertain_n = gc._sv._aoc_v614_create_uncertain and 1 or 0
   out.stage = tostring(gc._sv.current_growth_stage)
   out.stage_name = tostring(gc:get_current_stage_name())
   out.field_flooded_n = (fx.field and fx.field:is_valid() and fx.field:get_component('stonehearth:farmer_field')._sv.flooded) and 1 or 0
   out.modifier = tostring(gc._sv._environmental_growth_time_modifier)
   out.t = _now()
end

function CELL.real_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.field == nil, 'carrier already armed; real_cleanup first')
      local V = _module()
      local GC = radiant.mods.require('stonehearth.components.growing.growing_component')
      out.wrapped_n = rawget(GC, '_aoc_v614') and 1 or 0
      out.r155_n = rawget(GC, '_sperf_v155') and 1 or 0
      local o = _origin()
      local origin = _ground(o.x + (tonumber(arg and arg.dx) or -16), o.z + (tonumber(arg and arg.dz) or 14))
      fx.field = stonehearth.farming:create_new_field(SESSION, origin, { x = 1, y = 1 }, 'farm', 0)
      local field = fx.field:get_component('stonehearth:farmer_field')
      local base = field._location
      assert(base, 'field has no _location')
      out.field = tostring(fx.field)
      out.field_flooded0_n = field._sv.flooded and 1 or 0
      field:set_crop(nil, nil, CROP)
      field:notify_till_location_finished(Point3(base.x, base.y, base.z))   -- the real till completion: the dirt plot
      field:plant_crop_at(1, 1)                                             -- the real planting: the crop entity
      fx.crop = field._sv.contents[1][1].contents
      assert(fx.crop and fx.crop:is_valid(), 'plant_crop_at gave no crop')
      out.crop = tostring(fx.crop)
      out.crop_id = fx.crop:get_id()
      out.field_id = fx.field:get_id()
      local gc = _gc()
      out.require_flooding_n = gc._require_flooding and 1 or 0
      fx.modifier0 = gc._sv._environmental_growth_time_modifier
      fx.counters0 = {}
      for k, v in pairs(V.counters) do fx.counters0[k] = v end
      _state(out)
      _counters(out)
      log:always('V614REAL carrier: field %s paddy %s at %s (require_flooding=%d, field flooded=%d, timer=%d active=%d)',
         out.field, out.crop, tostring(base), out.require_flooding_n, out.field_flooded_n, out.timer_n, out.active_n)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_flood(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.field and fx.field:is_valid(), 'no carrier armed')
      local V = _module()
      local flooded = not (arg and (arg.flooded == false or arg.flooded == 0 or arg.flooded == 'false'))
      local field = fx.field:get_component('stonehearth:farmer_field')
      V._in_cell = true
      local okf, errf = pcall(function() field:_set_flooded(flooded) end)   -- the field's own flood callback path
      V._in_cell = false
      assert(okf, tostring(errf))
      out.flooded_arg_n = flooded and 1 or 0
      _state(out)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_modifier(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.crop, 'no carrier armed')
      local V = _module()
      local gc = _gc()
      local m = arg and tonumber(arg.m) or nil
      if m == nil then m = fx.modifier0 end
      V._in_cell = true
      local okm, errm = pcall(function() gc:set_environmental_growth_time_modifier(m) end)   -- the climate path
      V._in_cell = false
      assert(okm, tostring(errm))
      out.modifier_arg = tostring(m)
      _state(out)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_fire(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.crop, 'no carrier armed')
      local V = _module()
      local gc = _gc()
      local h = gc._sv._growth_timer
      out.stage_before = tostring(gc._sv.current_growth_stage)
      out.timer_before = h and tostring(h) or ''
      assert(h and h.is_active and h:is_active(), 'no active growth timer to fire')
      V._in_cell = true
      local okf, errf = pcall(function() h:fire(stonehearth.calendar:get_elapsed_time()) end)   -- TimeTracker's own call
      V._in_cell = false
      out.fire_ok_n = okf and 1 or 0
      out.fire_err = okf and '' or tostring(errf)
      _state(out)
      out.stage_after = out.stage
      out.timer_changed_n = (out.timer_id ~= out.timer_before) and 1 or 0
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- The load half of the save/load cell (G-961): the saved fixture is resolved by id in the fresh VM. Nothing drives
-- it here; the readings are what the restore (activate -> _start, the field's water/climate listeners) left, and
-- the d_* deltas are the module's counts since the load.
function CELL.real_find(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.field == nil, 'carrier already armed; real_cleanup first')
      _module()
      local GC = radiant.mods.require('stonehearth.components.growing.growing_component')
      out.wrapped_n = rawget(GC, '_aoc_v614') and 1 or 0
      local field = radiant.entities.get_entity(tonumber(arg and arg.field_id))
      local crop = radiant.entities.get_entity(tonumber(arg and arg.crop_id))
      out.field_valid_n = (field and field:is_valid()) and 1 or 0
      out.crop_valid_n = (crop and crop:is_valid()) and 1 or 0
      assert(out.field_valid_n == 1 and out.crop_valid_n == 1, 'saved fixture not found')
      fx.field, fx.crop = field, crop
      local gc = _gc()
      out.require_flooding_n = gc._require_flooding and 1 or 0
      fx.modifier0 = gc._sv._environmental_growth_time_modifier
      fx.counters0 = {}
      _state(out)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Read-only facts about the restored growth-timer handle (batch265b v265k: neither the live-class certification nor the
-- destroyed-controller stub test recognised it). Nothing is called on the handle except guarded reads.
function CELL.real_probe(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local gc = _gc()
      local h = gc._sv._growth_timer
      out.h_type = type(h)
      if type(h) ~= 'table' and type(h) ~= 'userdata' then out.ok_n = 1; return end
      out.h_str = tostring(h):sub(1, 80)
      local keys = {}
      if type(h) == 'table' then
         for k, v in next, h do keys[#keys + 1] = tostring(k) .. ':' .. type(v) end
         table.sort(keys)
      end
      out.raw_keys = table.concat(keys, ',')
      local sv = type(h) == 'table' and rawget(h, '_sv') or nil
      out.sv_type = type(sv)
      if type(sv) == 'table' then
         local sk = {}
         for k, v in next, sv do sk[#sk + 1] = tostring(k) .. ':' .. type(v) end
         table.sort(sk)
         out.sv_keys = table.concat(sk, ',')
      end
      local lt = type(h) == 'table' and rawget(h, '__lifetime_tracking') or nil
      out.lt_type = type(lt)
      if type(lt) == 'table' then out.lt = string.format('is_destroyed=%s born_dead=%s enabled=%s destroyed=%s', tostring(rawget(lt, 'is_destroyed')), tostring(rawget(lt, 'born_dead')), tostring(rawget(lt, 'enabled')), tostring(rawget(lt, 'destroyed'))) end
      local mt = getmetatable(h)
      out.mt_type = type(mt)
      if type(mt) == 'table' then
         local idx = rawget(mt, '__index')
         out.mt_index_type = type(idx)
         local mk = {}
         for k, v in next, mt do mk[#mk + 1] = tostring(k) .. ':' .. type(v) end
         table.sort(mk)
         out.mt_keys = table.concat(mk, ','):sub(1, 400)
         local cls = type(idx) == 'table' and idx or mt
         for _, name in ipairs({ 'destroy', 'is_active', 'get_expire_time', 'get_duration' }) do
            local fn = rawget(cls, name)
            if type(fn) == 'function' then
               local d = debug.getinfo(fn, 'S')
               out['span_' .. name] = tostring(d.short_src):sub(-40) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
            else
               out['span_' .. name] = type(fn)
            end
         end
      end
      local oks, nm = pcall(function() return h.__saved_variables:get_controller_name() end)
      out.controller_name = oks and tostring(nm) or ('err ' .. tostring(nm))
      local oki, id = pcall(function() return h.__saved_variables:get_id() end)
      out.datastore_id = oki and tostring(id) or ('err ' .. tostring(id))
      local V = _module()
      out.restored_stub_n = (V._restored_stub and V._restored_stub(h)) and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end
function CELL.real_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      _state(out)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Delivery fixture (G-962/G-963: the normal dry -> reflood -> grow path). Only the layout is laid by the harness: a
-- 3x3x1 pit on flat ground with a 1x1 paddy field on its floor. The water state then changes through the hydrology
-- service (add_water as a water source does, remove_water as a pump does) and ACE's field water signal; the stage
-- change is the growth timer's own natural expiry. V614._in_cell is never raised, so the product counters and the
-- receipt are the normal ones.
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local function _flat_pit_site(o, dx0, dz0)
   local tried = 0
   for ring = 0, 4 do
      for _, d in ipairs({ { 0, 0 }, { -6, 0 }, { 6, 0 }, { 0, -6 }, { 0, 6 } }) do
         if ring > 0 or (d[1] == 0 and d[2] == 0) then
            local x = o.x + dx0 + d[1] * ring
            local z = o.z + dz0 + d[2] * ring
            tried = tried + 1
            local c = _ground(x, z)
            local flat = true
            for ix = -2, 2 do
               for iz = -2, 2 do
                  if _ground(x + ix, z + iz).y ~= c.y then flat = false end
               end
            end
            if flat then
               local area = Cube3(Point3(x - 2, c.y - 1, z - 2), Point3(x + 3, c.y + 2, z + 3))
               local busy = 0
               for _, e in pairs(radiant.terrain.get_entities_in_cube(area)) do
                  if e:get_id() ~= radiant._root_entity_id then busy = busy + 1 end
               end
               if busy == 0 then return c, tried end
            end
         end
      end
   end
   error('no flat, empty 5x5 site near the landing location after ' .. tostring(tried) .. ' candidates')
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.field == nil, 'carrier already armed; deliver_cleanup first')
      local V = _module()
      assert(not V._in_cell, 'cell flag raised')
      local GC = radiant.mods.require('stonehearth.components.growing.growing_component')
      out.wrapped_n = rawget(GC, '_aoc_v614') and 1 or 0
      fx.counters0 = {}
      for k, v in pairs(V.counters) do fx.counters0[k] = v end
      local c, tried = _flat_pit_site(_origin(), tonumber(arg and arg.dx) or -16, tonumber(arg and arg.dz) or 14)
      out.site_tries = tried
      -- the pit: the 3x3 (pit=3) or 1x1 (pit=1) layer under the surface; its neighbours at that layer and its floor stay
      -- terrain. batch306: ACE's field water level counts every full water voxel in the field region extruded x+-1, so a
      -- 3x3 pit around a 1x1 paddy is always 'drowned' (x10); a 1x1 pit keeps the water to the field's own voxel.
      local r = (tonumber(arg and arg.pit) == 1) and 0 or 1
      out.pit_size = 2 * r + 1
      radiant.terrain.subtract_region(Region3(Cube3(Point3(c.x - r, c.y - 1, c.z - r), Point3(c.x + r + 1, c.y, c.z + r + 1))))
      local floor = Point3(c.x, c.y - 1, c.z)
      fx.water_at = floor
      out.pit = tostring(floor)
      fx.field = stonehearth.farming:create_new_field(SESSION, floor, { x = 1, y = 1 }, 'farm', 0)
      local field = fx.field:get_component('stonehearth:farmer_field')
      local base = field._location
      assert(base, 'field has no _location')
      field:set_crop(nil, nil, CROP)
      field:notify_till_location_finished(Point3(base.x, base.y, base.z))
      field:plant_crop_at(1, 1)
      fx.crop = field._sv.contents[1][1].contents
      assert(fx.crop and fx.crop:is_valid(), 'plant_crop_at gave no crop')
      out.field = tostring(fx.field)
      out.crop = tostring(fx.crop)
      out.field_id = fx.field:get_id()
      out.crop_id = fx.crop:get_id()
      out.field_at = tostring(base)
      local gc = _gc()
      out.require_flooding_n = gc._require_flooding and 1 or 0
      fx.modifier0 = gc._sv._environmental_growth_time_modifier
      _state(out)
      _counters(out)
      log:always('V614DELIVER fixture: pit floor %s, field %s paddy %s (require_flooding=%d, flooded=%d, timer=%d)',
         out.pit, out.field, out.crop, out.require_flooding_n, out.field_flooded_n, out.timer_n)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- add_water{volume}: water into the pit floor through the hydrology service; the field's own signal floods it.
-- An empty pit takes more than one add, as a running source gives them: the first add only grows the body over the
-- floor in wetting mode (height 0; the rest is discarded as 'edge area exceeded', and wetting water evaporates, which
-- dried batch298's field twice); the next add raises the level inside the contained pit.
function CELL.deliver_water(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.water_at, 'no pit')
      local vol = tonumber(arg and arg.volume) or 8
      local first = tonumber(arg and arg.first) or 3
      local adds = {}
      local wc
      for i = 1, 3 do
         local rest, info = stonehearth.hydrology:add_water(i == 1 and first or vol, fx.water_at)
         adds[#adds + 1] = string.format('%g:%s', tonumber(rest) or -1, info and tostring(info.result) or 'ok')
         local body = stonehearth.hydrology:get_water_body_at(fx.water_at)
         wc = body and body:get_component('stonehearth:water')
         if body then fx.water_body = body end   -- the drain finds it by entity, not by point (batch309)
         if wc and not wc:top_layer_in_wetting_mode() then break end
      end
      out.adds = table.concat(adds, ',')
      out.wetting_n = (not wc or wc:top_layer_in_wetting_mode()) and 1 or 0
      out.height = wc and tonumber(wc._sv.height) or -1
      _state(out)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- remove_water (a pump's path); with destroy=true the emptied body is destroyed by the service as its tick would.
function CELL.deliver_drain(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.water_at, 'no pit')
      -- batch309: once its height is gone a 1x1 body no longer shows at the point (get_water_body_at uses the physics
      -- presence) while its one-block region still floods the field, and a body with an empty top layer never
      -- evaporates; the body recorded at the add is used first
      local body = (fx.water_body and fx.water_body:is_valid()) and fx.water_body or stonehearth.hydrology:get_water_body_at(fx.water_at)
      out.body_n = body and 1 or 0
      if body and arg and arg.destroy then
         stonehearth.hydrology:destroy_water_body(body)
         fx.water_body = nil
         out.path = 'destroy_water_body'
      elseif body then
         out.rest = tonumber(stonehearth.hydrology:remove_water(100, nil, body)) or -1
         out.path = 'remove_water'
      end
      _state(out)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_cleanup(arg)
   local out = { ok_n = 0 }
   pcall(function()
      if fx.water_at then
         local body = (fx.water_body and fx.water_body:is_valid()) and fx.water_body or stonehearth.hydrology:get_water_body_at(fx.water_at)
         if body then stonehearth.hydrology:destroy_water_body(body); out.water_removed_n = 1 end
      end
   end)
   local cu = CELL.real_cleanup(arg)
   for k, v in pairs(cu) do out[k] = v end
   return out
end

function CELL.real_cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0 }
   pcall(function()
      local V = _module()
      V._in_cell = false
      if fx.crop and fx.crop:is_valid() then
         pcall(function() fx.crop:get_component('stonehearth:growing'):set_environmental_growth_time_modifier(fx.modifier0) end)
         pcall(radiant.entities.destroy_entity, fx.crop)
         if not fx.crop:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
      end
      if fx.field and fx.field:is_valid() then
         pcall(radiant.entities.destroy_entity, fx.field)
         if not fx.field:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
      end
      _counters(out)
   end)
   fx = {}
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v614_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2ff2c64a
