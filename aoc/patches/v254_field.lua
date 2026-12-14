
local V254 = {}

local _installed = false
local _c = { fields_created = 0, bulk_subtracts = 0, empty_cells = 0,
             season_listens = 0 }
V254.counters = _c

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local function _get_class()
   local FF = radiant.mods.require('stonehearth.components.farmer_field.farmer_field_component')
   assert(type(FF) == 'table', 'FarmerFieldComponent saknas')
   return FF
end

-- spans: { from, to } per ACE release that holds the same body (0.9.6.22c moved the field component's methods
-- after activate three lines down, text unchanged: research/ace22c_port_20261201)
local function _guard(fn, spans, name)
   local d = debug.getinfo(fn, 'S')
   local hit = false
   for _, s in ipairs(spans) do
      if d.linedefined == s[1] and d.lastlinedefined == s[2] then hit = true end
   end
   assert(d.short_src:find('ace_farmer_field_component', 1, true) and hit,
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

function V254._subtract_empty(self, cursor, size, farming_constants)
   local EMPTY = farming_constants.location_types.EMPTY
   local CROP = farming_constants.location_types.CROP
   local max_num_crops = 0
   local removal = nil
   for x = 1, size.x do
      local run_start = nil
      for y = 1, size.y do
         local location_type = self._pattern_calculator:get_location_type(x, y) or EMPTY
         if location_type == EMPTY then
            if run_start == nil then
               run_start = y
            end
            _c.empty_cells = _c.empty_cells + 1
         else
            if run_start ~= nil then
               removal = removal or Region3()
               removal:add_cube(Cube3(Point3(x - 1, 0, run_start - 1), Point3(x, 1, y - 1)))
               run_start = nil
            end
            if location_type == CROP then
               max_num_crops = max_num_crops + 1
            end
         end
      end
      if run_start ~= nil then
         removal = removal or Region3()
         removal:add_cube(Cube3(Point3(x - 1, 0, run_start - 1), Point3(x, 1, size.y)))
      end
   end
   if removal ~= nil then
      cursor:subtract_region(removal)
      _c.bulk_subtracts = _c.bulk_subtracts + 1
   end
   return max_num_crops
end

local function _install_v254(FF)
   _guard(FF.on_field_created, { { 243, 284 }, { 246, 287 } }, 'on_field_created')
   assert(type(FF._ace_old_on_field_created) == 'function', '_ace_old_on_field_created saknas')
   V254._stock_on_field_created = FF.on_field_created

   local constants = radiant.mods.require('stonehearth.constants')
   local farming_constants = constants.farming
   assert(farming_constants and farming_constants.location_types
      and farming_constants.location_types.EMPTY ~= nil
      and farming_constants.location_types.CROP ~= nil, 'farming_constants-form okänd')

   FF.on_field_created = function(self, town, size, field_type, rotation)
      _c.fields_created = _c.fields_created + 1
      self:_ace_old_on_field_created(town, size)

      radiant.terrain.place_entity(self._sv._fertilizable_layer, self._location)
      self._sv._queued_overwatered = {}

      -- change the soil layer to only fill in the spots this field type requires
      self._sv.field_type = field_type
      self._sv.rotation = rotation

      self:_load_field_type()
      if self._sv.harvest_enabled == nil then
         self._sv.harvest_enabled = not self._field_type_data.default_disable_harvest
      end

      local soil_layer = self._sv._soil_layer
      local soil_layer_region = soil_layer:get_component('destination'):get_region()
      local max_num_crops = 0
      soil_layer_region:modify(function(cursor)
         max_num_crops = V254._subtract_empty(self, cursor, size, farming_constants)
      end)

      self._sv.max_num_crops = math.max(1, max_num_crops)

      self:_cache_biome_elevation_levels()
      self:_create_water_listener()
      self:_create_climate_listeners()
      self:_check_sky_visibility()
      self:_consider_remove_from_town_patrol()
   end
end

local function _install_v261(FF)
   _guard(FF._create_climate_listeners, { { 739, 761 }, { 742, 764 } }, '_create_climate_listeners')
   V254._stock_climate = FF._create_climate_listeners
   FF._sperf_v261 = true

   FF._create_climate_listeners = function(self)
      -- periodically check sunlight and adjust growth rates accordingly
      self:_destroy_climate_listeners()

      if not self._sv.sunlight_level then
         self._sv.sunlight_level = 1
      end

      self._weather_listener = radiant.events.listen(radiant, 'stonehearth_ace:weather_state_started', function()
         self:_update_weather()
      end)
      self:_update_weather()

      _c.season_listens = _c.season_listens + 1
      self._season_listener = radiant.events.listen(stonehearth.seasons, 'stonehearth:seasons:changed', function()
         self:_update_season()
      end)
      self:_update_season()

      self._sunlight_timer = stonehearth.calendar:set_interval('farm sunlight check', stonehearth.constants.farming.SUNLIGHT_CHECK_FREQUENCY, function()
         self:_check_sky_visibility()
      end)
      self:_check_sky_visibility()
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v254 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V254COUNTERS %s fields=%d bulk_subtracts=%d empty_cells=%d season_listens=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.fields_created, _c.bulk_subtracts, _c.empty_cells, _c.season_listens)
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
local function _region_digest(r)
   local b = r:get_bounds()
   return string.format('a=%d b=%d,%d,%d-%d,%d,%d', r:get_area(),
      b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z)
end

local function _run_cell(k)
   local constants = radiant.mods.require('stonehearth.constants')
   local fc = constants.farming
   local EMPTY = fc.location_types.EMPTY
   local CROP = fc.location_types.CROP
   local FURROW = fc.location_types.FURROW

   -- V-254 run subtraction against the stock per-point oracle.
   if V254._stock_on_field_created then
      local patterns = {
         { name = 'checker', size = { x = 7, y = 5 },
           fn = function(x, y) return ((x + y) % 2 == 0) and EMPTY or CROP end },
         { name = 'all_empty', size = { x = 6, y = 6 },
           fn = function() return EMPTY end },
         { name = 'all_crop', size = { x = 4, y = 9 },
           fn = function() return CROP end },
         { name = 'mixed_runs', size = { x = 8, y = 8 },
           fn = function(x, y)
              if y <= 2 then return EMPTY end
              if y == 3 then return FURROW end
              if x % 3 == 0 then return EMPTY end
              return CROP
           end },
         { name = 'nil_pattern', size = { x = 3, y = 3 },
           fn = function() return nil end },   -- nil => EMPTY-default
      }
      local parity_ok = true
      for _, pat in ipairs(patterns) do
         local fake = { _pattern_calculator = { get_location_type = function(_, x, y) return pat.fn(x, y) end } }
         -- Compare the run region with the real Region3 cursor.
         local rP = Region3(Cube3(Point3(0, 0, 0), Point3(pat.size.x, 1, pat.size.y)))
         local cropsP = V254._subtract_empty(fake, rP, pat.size, fc)
         -- Oracle: the exact stock per-point loop at 264-275.
         local rS = Region3(Cube3(Point3(0, 0, 0), Point3(pat.size.x, 1, pat.size.y)))
         local cropsS = 0
         for x = 1, pat.size.x do
            for y = 1, pat.size.y do
               local lt = fake._pattern_calculator:get_location_type(x, y) or EMPTY
               if lt == EMPTY then
                  rS:subtract_point(Point3(x - 1, 0, y - 1))
               elseif lt == CROP then
                  cropsS = cropsS + 1
               end
            end
         end
         if cropsP ~= cropsS or _region_digest(rP) ~= _region_digest(rS)
            or not rP:equals(rS) then
            parity_ok = false
         end
      end
      k.soil_parity = parity_ok and 1 or 0

      local before = _c.bulk_subtracts
      local fake = { _pattern_calculator = { get_location_type = function(_, x, y)
         return (x == 2) and EMPTY or CROP end } }
      local r = Region3(Cube3(Point3(0, 0, 0), Point3(4, 1, 4)))
      V254._subtract_empty(fake, r, { x = 4, y = 4 }, fc)
      k.single_bulk = (_c.bulk_subtracts == before + 1) and 1 or 0

      local size = { x = 3, y = 3 }
      local rD = Region3(Cube3(Point3(0, 0, 0), Point3(size.x, 1, size.y)))
      for x = 1, size.x do
         for y = 1, size.y - 1 do
            rD:subtract_point(Point3(x - 1, 0, y - 1))
         end
      end
      local rO = Region3(Cube3(Point3(0, 0, 0), Point3(size.x, 1, size.y)))
      for x = 1, size.x do
         for y = 1, size.y do
            rO:subtract_point(Point3(x - 1, 0, y - 1))
         end
      end
      local control_flags = (_region_digest(rD) ~= _region_digest(rO))
         or not rD:equals(rO)
      k.control_seen = control_flags and 1 or 0
   end

   -- ==== V-261: listener object ==========================================
   if V254._stock_climate then
      local FF = _get_class()
      local recorded = {}
      local saved_listen = radiant.events.listen
      local fake_cal = { set_interval = function() return { destroy = function() end } end }
      local ok, err = pcall(function()
         radiant.events.listen = function(obj, event, fn)
            recorded[#recorded + 1] = { obj = obj, event = event }
            return { destroy = function() end }
         end
         local function mk_ff()
            local f = setmetatable({ _sv = {} }, { __index = FF })
            f._destroy_climate_listeners = function() end
            f._update_weather = function() end
            f._update_season = function() end
            f._check_sky_visibility = function() end
            return f
         end
         local saved_si = stonehearth.calendar.set_interval
         stonehearth.calendar.set_interval = fake_cal.set_interval
         local oki, erri = pcall(function()
            recorded = {}
            local fP = mk_ff()
            fP:_create_climate_listeners()
            local fix_season_obj, fix_weather_obj = nil, nil
            for _, rec in ipairs(recorded) do
               if rec.event == 'stonehearth:seasons:changed' then
                  fix_season_obj = rec.obj
               elseif rec.event == 'stonehearth_ace:weather_state_started' then
                  fix_weather_obj = rec.obj
               end
            end
            recorded = {}
            local fS = mk_ff()
            fS._create_climate_listeners = V254._stock_climate
            fS:_create_climate_listeners()
            local stock_season_obj = nil
            for _, rec in ipairs(recorded) do
               if rec.event == 'stonehearth:seasons:changed' then
                  stock_season_obj = rec.obj
               end
            end
            k.season_object = (fix_season_obj == stonehearth.seasons
               and fix_weather_obj == radiant
               and stock_season_obj == radiant) and 1 or 0
         end)
         stonehearth.calendar.set_interval = saved_si
         if not oki then
            error(erri, 0)
         end
      end)
      radiant.events.listen = saved_listen
      if not ok then
         error(err, 0)
      end
   end
end

function V254.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v254'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v254_fix SKIPPED (ACE absent)')
      log:always('PATCH v261_fix SKIPPED (ACE absent)')
      return
   end
   local FF_ok, FF = pcall(_get_class)
   if not FF_ok then
      log:always('PATCH v254_fix SKIPPED err=%s', tostring(FF))
      return
   end

   if radiant.util.get_config('v254_fix', true) == true then
      local ok, err = pcall(_install_v254, FF)
      log:always('PATCH v254_fix %s%s',
         ok and 'INSTALLED (soil layer bulk subtract)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v254_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v261_fix', true) == true then
      local ok, err = pcall(_install_v261, FF)
      log:always('PATCH v261_fix %s%s',
         ok and 'INSTALLED (season listener on stonehearth.seasons)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v261_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v254_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v254_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v254_nonce', 'none'))
      radiant.set_realtime_timer('v254 cell start', 25000, function()
         local k = { soil_parity = -1, single_bulk = -1, season_object = -1,
                     control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V254CELL korfel: %s', tostring(errc))
         end
         log:always('V254CELL RESULT nonce=%s schema=2 soil_parity=%d single_bulk=%d season_object=%d control_seen=%d err=%d',
            nonce, k.soil_parity, k.single_bulk, k.season_object, k.control_seen, k.err)
      end)
   end
end

return V254
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file eab193ca
