--[[
   V-563 host cell on demand (route aoc:drive_v563 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). ONE synchronous command: a real 3x1 farm field is
   created through the farming service, its three plots are tilled and planted through the real
   field methods (turnips; growth is irrelevant) and marked harvestable through the field method
   the crop calls at its harvest stage. Then the LIVE HarvestCropAdjacent.start_thinking runs
   with a recording ai shell on:
     A  the crop was destroyed through the real crop path after the destination was chosen
        (its point and reference are already gone; the cell holds the compound's reservation)
     C  the plot lost its crop reference while the harvestable point stayed (the stale shape the
        fix targets; synthetic clear -- the crop entity is destroyed by the teardown through its
        own field notification), driven twice
     B  a healthy crop
   Fix: no throw and no ready output on A/C, C's point gone and staying gone, B ready with the
   protected crop, the crop count unchanged by the thinks, the reservation kept until the cell
   releases it; control: A and C throw inside the shipped body (caught here, no error block) and
   C's point stays. Everything runs inside one RPC call, so no farmer AI can touch the fixture;
   the fixture is destroyed before the call returns.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local CROP = 'stonehearth:crops:turnip_crop'
local SESSION = { player_id = 'player_1' }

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

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

local function _ai_shell()
   local lg = require('lib.quiet_log').wrap(radiant.log.create_logger('v563cell'))
   local ai = { CURRENT = {}, ready = 0, lines = 0 }
   ai.log = { detail = function(_, ...) ai.lines = ai.lines + 1; lg:detail(...) end }
   function ai:get_log() return self.log end
   function ai:protect_argument(a) self.protected = a end
   function ai:set_think_output() self.ready = self.ready + 1 end
   return ai
end

local function _has_point(layer, x, z)
   return layer:get_component('destination'):get_region():get():contains(Point3(x - 1, 0, z - 1)) and 1 or 0
end

local function _reserved(layer, x, z)
   return layer:get_component('destination'):get_reserved():get():contains(Point3(x - 1, 0, z - 1)) and 1 or 0
end

function CELL.probe(arg)
   local V = require 'patches.v563_harvestrecovery'
   V._cell_active = true
   local fx = {}
   local out = {}
   local ok, r = pcall(function()
      local HCA = radiant.mods.require('stonehearth.ai.actions.harvest_crop_adjacent')
      local d = debug.getinfo(HCA.start_thinking, 'S')
      out.wrapper_n = d.short_src:find('v563_harvestrecovery', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('ace_harvest_crop_adjacent', 1, true) and 1 or 0
      -- A worker for the shipped healthy path (its job lookup is read-only); the field stands in
      -- when the village has no citizen.
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            fx.worker = c
            break
         end
      end)
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or -12, tonumber(arg and arg.dz) or 10)
      local field_entity = stonehearth.farming:create_new_field(SESSION, origin, { x = 3, y = 1 }, 'farm', 0)
      fx.field = field_entity
      fx.worker = fx.worker or field_entity
      out.worker_is_citizen = (fx.worker ~= field_entity) and 1 or 0
      local field = field_entity:get_component('stonehearth:farmer_field')
      local base = field._location
      assert(base, 'field has no _location')
      field:set_crop(nil, nil, CROP)
      local crops = {}
      for x = 1, 3 do
         local loc = Point3(base.x + x - 1, base.y, base.z)
         field:notify_till_location_finished(loc)         -- the real till completion: creates the dirt plot
         field:plant_crop_at(x, 1)                        -- the real planting: crop entity, count, score
         -- ACE's plant_crop_at wrapper (:629-644) returns nothing; the plot holds the crop.
         crops[x] = field._sv.contents[x][1].contents
         assert(crops[x] and crops[x]:is_valid(), 'plant_crop_at gave no crop at ' .. x)
         field:notify_crop_harvestable(x, 1)              -- what the crop does at its harvest stage
      end
      fx.crops = crops
      local layer = field._sv._harvestable_layer
      assert(layer and layer:is_valid(), 'no harvestable layer')
      out.count_planted = field._sv.num_crops
      out.points_planted = _has_point(layer, 1, 1) + _has_point(layer, 2, 1) + _has_point(layer, 3, 1)
      local locA = Point3(base.x, base.y, base.z)
      local locB = Point3(base.x + 1, base.y, base.z)
      local locC = Point3(base.x + 2, base.y, base.z)
      -- The compound's Reserve action holds A's block while the harvest action thinks.
      layer:get_component('destination'):get_reserved():modify(function(c) c:add_point(Point3(0, 0, 0)) end)
      out.reserved_a_before = _reserved(layer, 1, 1)
      -- A: destroyed through the real crop path after the destination was chosen.
      radiant.entities.destroy_entity(crops[1])
      out.count_after_destroy = field._sv.num_crops
      out.a_point_after_destroy = _has_point(layer, 1, 1)
      -- C: the stale shape.
      field._sv.contents[3][1].contents = nil
      out.c_point_before = _has_point(layer, 3, 1)

      local function think(loc)
         local ai = _ai_shell()
         local inst = setmetatable({}, { __index = HCA })
         local okt, err = pcall(HCA.start_thinking, inst, ai, fx.worker, { field_layer = layer, location = loc })
         return okt, err, ai, inst
      end
      local okA, errA, aiA = think(locA)
      out.a_err_n = okA and 0 or 1
      out.a_err = okA and '' or tostring(errA):sub(1, 140)
      out.a_ready = aiA.ready
      out.count_after_a = field._sv.num_crops
      out.reserved_a_after = _reserved(layer, 1, 1)
      local okC, errC, aiC = think(locC)
      out.c_err_n = okC and 0 or 1
      out.c_err = okC and '' or tostring(errC):sub(1, 140)
      out.c_ready = aiC.ready
      out.c_point_after = _has_point(layer, 3, 1)
      local okC2, _, aiC2 = think(locC)
      out.c2_err_n = okC2 and 0 or 1
      out.c2_ready = aiC2.ready
      out.c_point_after_repeat = _has_point(layer, 3, 1)
      out.count_after_c = field._sv.num_crops
      local okB, errB, aiB, instB = think(locB)
      out.b_err_n = okB and 0 or 1
      out.b_err = okB and '' or tostring(errB):sub(1, 140)
      out.b_ready = aiB.ready
      out.b_protected = (aiB.protected == crops[2]) and 1 or 0
      out.b_location_n = (instB._location == locB) and 1 or 0
      out.b_point_end = _has_point(layer, 2, 1)
      out.count_end = field._sv.num_crops
      -- The Reserve owner releases A, as its stop would; the fix must not have done it.
      layer:get_component('destination'):get_reserved():modify(function(c) c:subtract_point(Point3(0, 0, 0)) end)
      out.reserved_a_released = _reserved(layer, 1, 1)
      return out
   end)
   local res = ok and r or { ok = false, ok_n = 0, err = tostring(r) }
   if ok then
      res.ok = true
      res.ok_n = 1
   end
   local c = V.counters
   res.thinks = c.thinks; res.healthy = c.healthy; res.recoveries = c.recoveries; res.recovered = c.recovered
   res.recovered_cleared = c.recovered_cleared; res.recovered_noop = c.recovered_noop
   res.unknown_shape = c.unknown_shape; res.cell_recovered = c.cell_recovered; res.delivered = c.delivered
   res.fix_err = c.err; res.delegated_mp = c.delegated_mp
   -- Teardown, owner-exact: C's crop through its own field notification, then the field (which
   -- destroys the remaining crop and its layers and unregisters from the town).
   res.destroyed_n = 0
   pcall(function()
      local cc = fx.crops and fx.crops[3]
      if cc and cc:is_valid() then
         radiant.entities.destroy_entity(cc)
         if not cc:is_valid() then res.destroyed_n = res.destroyed_n + 1 end
      end
   end)
   pcall(function()
      if fx.field and fx.field:is_valid() then
         radiant.entities.destroy_entity(fx.field)
         if not fx.field:is_valid() then res.destroyed_n = res.destroyed_n + 1 end
      end
   end)
   V._cell_active = false
   return res
end

function CELL.drive(cmd, arg)
   local fn = cmd and CELL[cmd]
   assert(cmd ~= 'drive' and type(fn) == 'function', 'unknown command')
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fc6a16dc
