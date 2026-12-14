--[[
   Optional late-game server census, disabled by default.

   It measures equipment scans and other parked candidates before any
   optimization is allowed to alter their paths.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v540census'))

local V540Census = {}

local _installed = false
local _c = {
   k29_scans = 0,
   k29_pieces = 0,
   k29_hits = 0,
   k29_err = 0,
   k30_calls = 0,
   k30_unchanged_proxy = 0,
   k30_err = 0,
}

local function _k29()
   local FEU = radiant.mods.require('stonehearth.ai.actions.upgrade_equipment.find_equipment_upgrade_action')
   assert(type(FEU) == 'table', 'FindEquipmentUpgrade is missing')
   assert(type(FEU._check_all_tracker_equipment) == 'function', '_check_all_tracker_equipment is missing')
   assert(type(FEU._check_equipment_piece) == 'function', '_check_equipment_piece is missing')
   assert(rawget(FEU, '_sperf_k29') == nil, 'already probed')
   FEU._sperf_k29 = true

   local old_scan = FEU._check_all_tracker_equipment
   FEU._check_all_tracker_equipment = function(self, ...)
      _c.k29_scans = _c.k29_scans + 1
      local r = old_scan(self, ...)
      if self._ready then
         _c.k29_hits = _c.k29_hits + 1
      end
      return r
   end

   local old_piece = FEU._check_equipment_piece
   FEU._check_equipment_piece = function(self, ...)
      _c.k29_pieces = _c.k29_pieces + 1
      return old_piece(self, ...)
   end
end

local function _k30()
   local Water = radiant.mods.require('stonehearth.components.water.water_component')
   assert(type(Water) == 'table', 'WaterComponent is missing')
   assert(type(Water._update_destination) == 'function', '_update_destination is missing from the expected ACE implementation')
   assert(rawget(Water, '_sperf_k30') == nil, 'already probed')
   Water._sperf_k30 = true

   local old_upd = Water._update_destination
   Water._update_destination = function(self, ...)
      _c.k30_calls = _c.k30_calls + 1
      local before_area, before_bounds
      pcall(function()
         local dc = self._entity:get_component('destination')
         local reg = dc and dc:get_region()
         if reg then
            local r = reg:get()
            before_area = r:get_area()
            before_bounds = tostring(r:get_bounds())
         end
      end)
      local r = old_upd(self, ...)
      pcall(function()
         if before_area == nil then
            return
         end
         local dc = self._entity:get_component('destination')
         local reg = dc and dc:get_region()
         if reg then
            local after = reg:get()
            if after:get_area() == before_area
                  and tostring(after:get_bounds()) == before_bounds then
               _c.k30_unchanged_proxy = _c.k30_unchanged_proxy + 1
            end
         end
      end)
      return r
   end
end

function V540Census.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Never tail-call across get_config.
   local enabled = radiant.util.get_config('v540_census', false)
   if enabled ~= true then
      return
   end

   local ok29, err29 = pcall(_k29)
   log:always('PATCH k29_eqscan_census %s%s', ok29 and 'INSTALLED' or 'SKIPPED',
      ok29 and '' or (' err=' .. tostring(err29)))
   local ok30, err30 = pcall(_k30)
   log:always('PATCH k30_waterdest_census %s%s', ok30 and 'INSTALLED' or 'SKIPPED',
      ok30 and '' or (' err=' .. tostring(err30)))

   if not ok29 and not ok30 then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v540census summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V540CENSUS %s k29_scans=%d k29_pieces=%d k29_hits=%d k30_calls=%d k30_unchanged=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.k29_scans, _c.k29_pieces, _c.k29_hits, _c.k30_calls, _c.k30_unchanged_proxy)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V540Census
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1fc56681
