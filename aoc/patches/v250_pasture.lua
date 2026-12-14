
local V250 = {}

local _installed = false
local _c = { queries = 0 }
V250.counters = _c

-- Injectable dependency seam without tail calls.
V250._dep_query = function(region, filter_fn)
   local r = radiant.terrain.get_entities_in_region(region, filter_fn)
   return r
end

local function _get_class()
   local SP = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
   assert(type(SP) == 'table', 'ShepherdPastureComponent saknas')
   return SP
end

local function _install(SP)
   local d = debug.getinfo(SP._find_all_grass, 'S')
   assert(d.short_src:find('ace_shepherd_pasture_component', 1, true)
      and d.linedefined == 134 and d.lastlinedefined == 146,
      '_find_all_grass moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   V250._stock_find = SP._find_all_grass

   local Cube3 = _radiant.csg.Cube3
   local Point3 = _radiant.csg.Point3
   local Region3 = _radiant.csg.Region3

   SP._find_all_grass = function(self)
      -- Match the URI prefix so every grass growth stage is included.
      local grass_uri = self:_get_grass_uri()
      local grass_uri_len = string.len(grass_uri)
      local filter_fn = function(entity)
         return string.sub(entity:get_uri(), 1, grass_uri_len) == grass_uri
      end

      local size = self:get_size()
      local world_loc = radiant.entities.get_world_grid_location(self._entity)
      local cube = Cube3(world_loc, world_loc + Point3(size.x, 1, size.z))
      local region = Region3(cube)
      _c.queries = _c.queries + 1
      return V250._dep_query(region, filter_fn)
   end
end

local function _install_v262(SP)
   local d = debug.getinfo(SP.activate, 'S')
   assert(d.short_src:find('ace_shepherd_pasture_component', 1, true)
      and d.linedefined == 50 and d.lastlinedefined == 94,
      'activate moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(SP._ace_old_activate) == 'function', '_ace_old_activate saknas')
   local hour = stonehearth.calendar:get_time_durations().hour
   assert(type(hour) == 'number' and hour > 0, 'time_durations.hour okänd')
   assert(type(stonehearth.constants.sleep.BEDTIME_START_HOUR) == 'number',
      'BEDTIME_START_HOUR okänd')
   V250._stock_activate = SP.activate

   local WEATHER_CHECK_TIME = '05:30am+2h'
   local GRASS_HARVEST_TIME = '2h'

   SP.activate = function(self)
      self:_ace_old_activate()

      if not self._sv.zone_color then
         local json = radiant.entities.get_json(self)
         self._sv.zone_color = json.zone_color
         self.__saved_variables:mark_changed()
      end

      if not self._sv._queued_slaughters then
         self._sv.harvest_animals_renewable = true
         self._sv.harvest_grass = false
         self._sv.maintain_animals = self:get_max_animals()
         self._sv._queued_slaughters = {}
         self:_set_has_renewable()
         self.__saved_variables:mark_changed()
      end

      self._pasture_items = {}
      self._troughs = {}

      self._weather_check_alarm = stonehearth.calendar:set_alarm(WEATHER_CHECK_TIME, function()
         self:_recalculate_duration()
      end)

      self._animal_sleep_alarm = stonehearth.calendar:set_alarm(
            stonehearth.constants.sleep.BEDTIME_START_HOUR * hour, function()
         self:_make_animals_sleepy()
      end)

      self._grass_harvest_timer = stonehearth.calendar:set_interval('pasture grass harvest', GRASS_HARVEST_TIME, function()
         if self._sv.harvest_grass then
            self:_try_harvesting_grass()
         end
      end)

      if self._sv.harvest_grass then
         self:_try_harvesting_grass()
      end

      self:_start_grass_spawn()

      if self._sv.pasture_type then
         self:_register_with_town()
      end
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v250 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V250COUNTERS %s queries=%d',
         finished and 'FINAL' or 'SUMMARY', _c.queries)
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
local GRASS_URI = 'stonehearth_ace:terrain:pasture_grass'

local function _mk_e(uri)
   return { get_uri = function() return uri end }
end

local function _run_cell(k)
   local SP = _get_class()
   if not V250._stock_find then
      return
   end

   local fake = setmetatable({
      _get_grass_uri = function() return GRASS_URI end,
      get_size = function() return { x = 4, z = 4 } end,
      _entity = 'fake',
   }, { __index = SP })

   local cases = {
      { uri = GRASS_URI, want = true },
      { uri = GRASS_URI .. '_2', want = true },
      { uri = GRASS_URI:sub(1, #GRASS_URI - 1), want = false },
      { uri = 'stonehearth:plants:frostsnap', want = false },
      { uri = '', want = false },
   }

   local saved_query = V250._dep_query
   local saved_loc = radiant.entities.get_world_grid_location
   local ok, err = pcall(function()
      radiant.entities.get_world_grid_location = function()
         return _radiant.csg.Point3(0, 0, 0)
      end
      local seen = nil
      V250._dep_query = function(region, filter_fn)
         seen = {}
         for i, case in ipairs(cases) do
            seen[i] = filter_fn(_mk_e(case.uri)) and true or false
         end
         return { }
      end

      fake:_find_all_grass()
      local filter_ok = seen ~= nil
      for i, case in ipairs(cases) do
         local stock_pred = string.sub(cases[i].uri, 1, string.len(GRASS_URI)) == GRASS_URI
         if seen[i] ~= stock_pred or seen[i] ~= case.want then
            filter_ok = false
         end
      end
      k.filter_parity = filter_ok and 1 or 0

      local defect_ok = true
      for _, case in ipairs(cases) do
         local defect_pred = (case.uri == GRASS_URI)
         if defect_pred ~= case.want then
            defect_ok = false
         end
      end
      k.control_seen = (not defect_ok) and 1 or 0

      local got_region = nil
      V250._dep_query = function(region, filter_fn)
         got_region = region
         return { marker = true }
      end
      local r = fake:_find_all_grass()
      local b = got_region and got_region:get_bounds()
      k.region_shape = (r ~= nil and r.marker == true and b ~= nil
         and b.min.x == 0 and b.min.y == 0 and b.min.z == 0
         and b.max.x == 4 and b.max.y == 1 and b.max.z == 4) and 1 or 0
   end)
   V250._dep_query = saved_query
   radiant.entities.get_world_grid_location = saved_loc
   if not ok then
      error(err, 0)
   end

   if V250._stock_activate then
      local SP = _get_class()
      local hour = stonehearth.calendar:get_time_durations().hour
      local BEDTIME = stonehearth.constants.sleep.BEDTIME_START_HOUR

      local function mk_pasture()
         local f = setmetatable({
            _sv = { zone_color = 'cell', _queued_slaughters = {},
                    harvest_grass = false, pasture_type = nil },
            __saved_variables = { mark_changed = function() end },
         }, { __index = SP })
         f._ace_old_activate = function() end
         f._start_grass_spawn = function() end
         return f
      end

      local captured = {}
      local saved_sa = stonehearth.calendar.set_alarm
      local saved_si = stonehearth.calendar.set_interval
      local ok2, err2 = pcall(function()
         stonehearth.calendar.set_alarm = function(_, time, fn)
            captured[#captured + 1] = { kind = 'alarm', time = time }
            return { destroy = function() end }
         end
         stonehearth.calendar.set_interval = function(_, name, time, fn)
            captured[#captured + 1] = { kind = 'interval', time = time }
            return { destroy = function() end }
         end

         captured = {}
         local fP = mk_pasture()
         fP:activate()
         local fix_seq = captured
         captured = {}
         local fS = mk_pasture()
         fS.activate = V250._stock_activate
         fS:activate()
         local stock_seq = captured

         k.v262_time = (#fix_seq == 3 and #stock_seq == 3
            and fix_seq[1].kind == 'alarm' and fix_seq[1].time == stock_seq[1].time
            and fix_seq[2].kind == 'alarm'
            and fix_seq[2].time == BEDTIME * hour
            and stock_seq[2].time == BEDTIME
            and fix_seq[3].kind == 'interval'
            and fix_seq[3].time == stock_seq[3].time) and 1 or 0
      end)
      stonehearth.calendar.set_alarm = saved_sa
      stonehearth.calendar.set_interval = saved_si
      if not ok2 then
         error(err2, 0)
      end
   end
end

function V250.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v250'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v250_fix SKIPPED (ACE absent)')
      return
   end
   local SP_ok, SP = pcall(_get_class)
   if not SP_ok then
      log:always('PATCH v250_fix SKIPPED err=%s', tostring(SP))
      return
   end

   if radiant.util.get_config('v250_fix', true) == true then
      local ok, err = pcall(_install, SP)
      log:always('PATCH v250_fix %s%s',
         ok and 'INSTALLED (hoisted grass uri length)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v250_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v262_fix', true) == true then
      local ok, err = pcall(_install_v262, SP)
      log:always('PATCH v262_fix %s%s',
         ok and 'INSTALLED (pasture sleep alarm at real bedtime hour)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v262_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v250_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v250_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v250_nonce', 'none'))
      radiant.set_realtime_timer('v250 cell start', 25000, function()
         local k = { filter_parity = -1, region_shape = -1, v262_time = -1,
                     control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V250CELL korfel: %s', tostring(errc))
         end
         log:always('V250CELL RESULT nonce=%s schema=3 filter_parity=%d region_shape=%d v262_time=%d control_seen=%d err=%d',
            nonce, k.filter_parity, k.region_shape, k.v262_time, k.control_seen, k.err)
      end)
   end
end

return V250
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b57aeb6e
