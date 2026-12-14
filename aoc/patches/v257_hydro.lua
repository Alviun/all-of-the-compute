
local V257 = {}

local _installed = false
local _c = { fills = 0, one_water = 0, bounds_saved = 0 }
V257.counters = _c

local Region3 = _radiant.csg.Region3
local Point3 = _radiant.csg.Point3

local function _get_class()
   local HS = radiant.mods.require('stonehearth.services.server.hydrology.hydrology_service')
   assert(type(HS) == 'table', 'HydrologyService saknas')
   return HS
end

local function _install(HS)
   local d = debug.getinfo(HS.auto_fill_water_region, 'S')
   assert(d.short_src:find('ace_hydrology_service', 1, true)
      and d.linedefined == 426 and d.lastlinedefined == 486,
      'auto_fill_water_region moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   V257._stock_fill = HS.auto_fill_water_region

   local csg_lib = radiant.mods.require('stonehearth.lib.csg.csg_lib')
   assert(type(csg_lib.get_non_diagonal_xyz_inflated_region) == 'function', 'csg_lib-form okänd')
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('hydrology'))

   HS.auto_fill_water_region = function(self, region, prefill_fn)
      _c.fills = _c.fills + 1
      if not region or region:empty() then
         if prefill_fn then
            prefill_fn({}, 0)
         end
         return true
      end

      local inflated_region = csg_lib.get_non_diagonal_xyz_inflated_region(region)
      local waters = radiant.terrain.get_entities_in_region(inflated_region, function(entity) return entity:get_component('stonehearth:water') ~= nil end)
      local num_waters = radiant.size(waters)

      log:debug('considering auto-filling region %s with %s neighboring water regions', region:get_bounds(), num_waters)
      if num_waters == 1 then
         self:add_ignore_terrain_region_changes(region)
      end

      if prefill_fn and not prefill_fn(waters, num_waters) then
         return false
      end

-- Multiple water entities may intersect this region at different points.
      if num_waters ~= 1 then
         return nil
      end

      _c.one_water = _c.one_water + 1
      local water_entity = waters[next(waters)]
      local water_comp = water_entity:get_component('stonehearth:water')
      local water_location = water_comp:get_location()
      local water_region = water_comp:get_region():get():translated(water_location)
      local water_level = water_comp:get_water_level()
      local water_bounds = water_region:get_bounds()
      log:debug('found adjacent water region %s (%s) with water level %s', water_region, water_bounds, water_level)

      -- use the bounds of the region to clip the top down to the water level
      local new_region = Region3(region)
      local bounds = new_region:get_bounds()
      local water_max_y = water_bounds.max.y
      local region_max_y = bounds.max.y
      local region_min_y = bounds.min.y
      _c.bounds_saved = _c.bounds_saved + 2
      log:debug('prepping %s (%s) and adding water to world height %s', region, bounds, water_level)

      local cur_bounds = bounds
      if region_min_y > water_max_y then
         -- Return when the complete region is above the water.
         log:debug('region %s above water %s; canceling fill', bounds, water_bounds)
         return nil
      elseif region_max_y > water_max_y then
-- Shift by region height, then by the region-to-water height delta.
         new_region = new_region - bounds:translated(Point3(0, water_max_y - region_min_y, 0))
         cur_bounds = new_region:get_bounds()
         log:debug('region higher than water; reducing bounds to %s', cur_bounds)
      end

      log:debug('adding region %s (%s) to water body %s', new_region, cur_bounds, water_entity)
      new_region:translate(-water_location)
      water_comp:add_to_region(new_region)

      return true
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v257 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V257COUNTERS %s fills=%d one_water=%d bounds_saved=%d',
         finished and 'FINAL' or 'SUMMARY', _c.fills, _c.one_water, _c.bounds_saved)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local Cube3 = _radiant.csg.Cube3

local function _run_cell(k)
   local HS = _get_class()
   local stock = V257._stock_fill
   if not stock then
      return
   end

   local saved_query = radiant.terrain.get_entities_in_region
   local ok, err = pcall(function()
      local canned_waters = {}
      radiant.terrain.get_entities_in_region = function(region, filter)
         return canned_waters
      end

      local function mk_water(region_cube, level, loc)
         local added = {}
         local wr = Region3(region_cube)
         local water_comp = {
            get_location = function() return loc end,
            get_region = function()
               return { get = function() return Region3(wr) end }
            end,
            get_water_level = function() return level end,
            add_to_region = function(_, r) added[#added + 1] = Region3(r) end,
         }
         local entity = {
            get_component = function(_, name)
               if name == 'stonehearth:water' then
                  return water_comp
               end
            end,
         }
         return entity, added
      end

      local function mk_self(ignored)
         return setmetatable({
            add_ignore_terrain_region_changes = function(_, r)
               ignored.n = ignored.n + 1
            end,
         }, { __index = HS })
      end

      local geometries = {
         -- The mutation branch at 471-475 moves the region through the surface.
         Region3(Cube3(Point3(0, 0, 0), Point3(3, 8, 3))),
         Region3(Cube3(Point3(0, 0, 0), Point3(3, 3, 3))),
         Region3(Cube3(Point3(0, 10, 0), Point3(3, 12, 3))),
         Region3(),
      }
      local parity_ok = true
      for gi, region in ipairs(geometries) do
         for _, waters_case in ipairs({ 0, 1, 2 }) do
            for _, prefill_ok in ipairs({ true, false }) do
               local function run(body)
                  local w1, added1 = mk_water(Cube3(Point3(-5, 0, -5), Point3(0, 5, 0)), 4.5, Point3(-5, 0, -5))
                  local w2 = (mk_water(Cube3(Point3(5, 0, 5), Point3(8, 5, 8)), 3, Point3(5, 0, 5)))
                  canned_waters = {}
                  if waters_case >= 1 then
                     canned_waters.a = w1
                  end
                  if waters_case >= 2 then
                     canned_waters.b = w2
                  end
                  local prefill_calls = {}
                  local prefill = function(waters, n)
                     prefill_calls[#prefill_calls + 1] = tostring(n)
                     return prefill_ok
                  end
                  local ignored = { n = 0 }
                  local f = mk_self(ignored)
                  if body then
                     f.auto_fill_water_region = body
                  end
                  local r = f:auto_fill_water_region(Region3(region), prefill)
                  local added_digest = ''
                  for _, ar in ipairs(added1) do
                     local b = ar:get_bounds()
                     added_digest = added_digest .. string.format('[a=%d %d,%d,%d-%d,%d,%d]',
                        ar:get_area(), b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z)
                  end
                  return string.format('ret=%s ign=%d pf=%s add=%s',
                     tostring(r), ignored.n, table.concat(prefill_calls, ','), added_digest)
               end
               local dP = run(nil)      -- Replica through class-method dispatch.
               local dS = run(stock)
               if dP ~= dS then
                  parity_ok = false
               end
            end
         end
      end
      k.fill_parity = parity_ok and 1 or 0

      local w, added = mk_water(Cube3(Point3(-5, 0, -5), Point3(0, 5, 0)), 4.5, Point3(-5, 0, -5))
      canned_waters = { a = w }
      local ignored = { n = 0 }
      local f = mk_self(ignored)
      local r = f:auto_fill_water_region(Region3(Cube3(Point3(0, 0, 0), Point3(2, 2, 2))), nil)
      k.no_prefill = (r == true and ignored.n == 1 and #added == 1) and 1 or 0

      local function digest_of(body)
         local w1, added1 = mk_water(Cube3(Point3(-5, 0, -5), Point3(0, 5, 0)), 4.5, Point3(-5, 0, -5))
         canned_waters = { a = w1 }
         local ign = { n = 0 }
         local fc = mk_self(ign)
         if body then
            fc.auto_fill_water_region = body
         end
         local rc = fc:auto_fill_water_region(Region3(Cube3(Point3(0, 0, 0), Point3(3, 8, 3))), nil)
         local added_digest = ''
         for _, ar in ipairs(added1) do
            local b = ar:get_bounds()
            added_digest = added_digest .. string.format('[a=%d %d,%d,%d-%d,%d,%d]',
               ar:get_area(), b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z)
         end
         return string.format('ret=%s ign=%d add=%s', tostring(rc), ign.n, added_digest)
      end
      local dStockC = digest_of(stock)
      local dDefect = digest_of(function() return true end)
      k.control_seen = (dDefect ~= dStockC) and 1 or 0
   end)
   radiant.terrain.get_entities_in_region = saved_query
   if not ok then
      error(err, 0)
   end
end

function V257.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v257'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v257_fix SKIPPED (ACE absent)')
      return
   end
   local HS_ok, HS = pcall(_get_class)
   if not HS_ok then
      log:always('PATCH v257_fix SKIPPED err=%s', tostring(HS))
      return
   end

   if radiant.util.get_config('v257_fix', true) == true then
      local ok, err = pcall(_install, HS)
      log:always('PATCH v257_fix %s%s',
         ok and 'INSTALLED (autofill bounds reuse)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v257_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v257_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v257_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v257_nonce', 'none'))
      radiant.set_realtime_timer('v257 cell start', 25000, function()
         local k = { fill_parity = -1, no_prefill = -1, control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V257CELL korfel: %s', tostring(errc))
         end
         log:always('V257CELL RESULT nonce=%s schema=2 fill_parity=%d no_prefill=%d control_seen=%d err=%d',
            nonce, k.fill_parity, k.no_prefill, k.control_seen, k.err)
      end)
   end
end

return V257
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5065bdef
