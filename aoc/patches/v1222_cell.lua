--[[
   V-1222 cell on demand (route aoc:drive_v1222 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Real ACE water, weather and sponge:
     setup     a real wetting-mode puddle (hydrology:create_water_body_with_region, height 0) of 3x3 blocks on flat dry
               ground near the landing location, and a real ACE water pump (its WaterSpongeComponent, activated by the
               entity's own creation; not placed)
     rain      the weather service's own override to stonehearth:weather:rain (the entry override_weather_script uses);
               reports is_rain
     probe     the pump's real _try_remove_water(puddle, a puddle block, 1) under pcall, as the hydrology tick calls
               it: ok, error text, the returned volume (what was NOT removed), the puddle's wetting area before and
               after and whether ACE stamped the evaporation time
     cleanup   restores the previous weather override, destroys the pump and the puddle
   A control leg runs with v1222_fix=false: the probe raises ACE's nil arithmetic.
]]

local CELL = {}
local Point3, Cube3, Region3 = _radiant.csg.Point3, _radiant.csg.Cube3, _radiant.csg.Region3
local fx = nil

local function _module()
   local ok, M = pcall(function()
      local m = require('patches.v1222_spongerain')
      return m
   end)
   return ok and M or nil
end

local function _rain()
   local ok, r = pcall(function()
      local w = stonehearth.weather:get_current_weather()
      return w ~= nil and w:is_rain() == true
   end)
   return ok and r == true
end

local function _site()
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   local wt = stonehearth.hydrology:get_water_tight_region()
   for _, off in ipairs({ { 20, 20 }, { 20, -20 }, { -20, 20 }, { -20, -20 }, { 30, 0 }, { -30, 0 }, { 0, 30 }, { 0, -30 },
                          { 36, 18 }, { -36, 18 }, { 36, -18 }, { -36, -18 } }) do
      local x0, z0 = o.x + off[1], o.z + off[2]
      local p = radiant.terrain.get_point_on_terrain(Point3(x0, o.y, z0))
      local y0 = p and p.y
      local ok = y0 ~= nil
      for dx = 0, 2 do
         for dz = 0, 2 do
            if ok then
               local q = radiant.terrain.get_point_on_terrain(Point3(x0 + dx, o.y, z0 + dz))
               ok = q ~= nil and q.y == y0 and not wt:contains(Point3(x0 + dx, y0, z0 + dz)) and wt:contains(Point3(x0 + dx, y0 - 1, z0 + dz))
            end
         end
      end
      if ok then
         for _, e in pairs(radiant.terrain.get_entities_in_cube(Cube3(Point3(x0 - 2, y0 - 2, z0 - 2), Point3(x0 + 5, y0 + 3, z0 + 5))) or {}) do
            if e:get_component('stonehearth:water') then ok = false end
         end
      end
      if ok then return x0, y0, z0 end
   end
   error('no flat dry 3x3 site with watertight ground near the landing location')
end

local function _area()
   local wc = fx and fx.water and fx.water:is_valid() and fx.water:get_component('stonehearth:water')
   if not wc then return -1, -1 end
   return wc._sv._wetting_layer:get():get_area(), wc:get_height()
end

function CELL.setup()
   assert(not fx, 'already set up')
   fx = { override0 = stonehearth.weather._sv.weather_override }
   local x0, y0, z0 = _site()
   local r = Region3()
   r:add_cube(Cube3(Point3(x0, y0, z0), Point3(x0 + 3, y0 + 1, z0 + 3)))
   fx.water = stonehearth.hydrology:create_water_body_with_region(r, 0)
   fx.loc = Point3(x0 + 1, y0, z0 + 1)
   fx.pump = radiant.entities.create_entity('stonehearth_ace:gizmos:water_pump', { owner = 'player_1' })
   local sponge = fx.pump:get_component('stonehearth_ace:water_sponge')
   assert(sponge, 'the water pump has no water sponge')
   fx.sponge = sponge
   local area, height = _area()
   local M = _module()
   if M then M._cell_active = true end
   return { x = x0, y = y0, z = z0, area = area, height = height, wetting_volume = tonumber(sponge._wetting_volume) or -1,
            module_n = M and 1 or 0, shape = M and tostring(M.shape) or 'none', rain_n = _rain() and 1 or 0 }
end

function CELL.rain()
   stonehearth.weather:set_weather_override('stonehearth:weather:rain', 'player_1')
   return { rain_n = _rain() and 1 or 0 }
end

function CELL.probe()
   assert(fx and fx.water and fx.water:is_valid(), 'no puddle')
   local wc = fx.water:get_component('stonehearth:water')
   local area0 = _area()
   local t0 = wc._sv._last_evaporation_time
   local now = stonehearth.calendar:get_elapsed_time()
   local ok, res = pcall(fx.sponge._try_remove_water, fx.sponge, fx.water, fx.loc, 1)
   local area1, height1 = _area()
   local M = _module()
   return { ok_call_n = ok and 1 or 0, err = ok and '' or tostring(res), left = ok and tonumber(res) or -1,
            area_before = area0, area_after = area1, height = height1, rain_n = _rain() and 1 or 0,
            stamped_n = (wc._sv._last_evaporation_time ~= t0 and wc._sv._last_evaporation_time == now) and 1 or 0,
            rain_calls = M and M.counters.rain_calls or -1 }
end

function CELL.cleanup()
   local out = {}
   if fx then
      pcall(function() stonehearth.weather:set_weather_override(fx.override0, 'player_1') end)
      if fx.pump and fx.pump:is_valid() then radiant.entities.destroy_entity(fx.pump) end
      if fx.water and fx.water:is_valid() then pcall(function() stonehearth.hydrology:destroy_water_body(fx.water) end) end
      out.rain_n = _rain() and 1 or 0
   end
   fx = nil
   local M = _module()
   if M then M._cell_active = false end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[cmd]
   assert(type(f) == 'function' and cmd ~= 'drive', 'unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 85d0903b
