--[[
   V-864 read-only census (gate v864_census, default OFF; server only; no product change). A fish trap saved over a
   dug and filled pit (V-501's persistence leg) was gone after the load: ACE's FishTrapComponent destroys a trap whose
   water region is empty (fish_trap_component.lua:419-421), and at load its setup re-finds the water in front of the
   trap (recheck_water_entity(true) -> water_lib.get_water_in_front_of_entity). This records, per trap and call, what
   that lookup found and what _update_water_region left, so the load can say why the trap went.
   Pass-through wrappers on the live class: the original runs once with the same arguments and results; one V864 row
   per call, at most MAX_ROWS in a session.
]]

local V864 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v864'))
local _installed = false
local _c = { rechecks = 0, found = 0, missing = 0, updates = 0, destroyed = 0, rows = 0 }
V864.counters = _c
V864.MAX_ROWS = 40

local function _row(fmt, ...)
   if _c.rows >= V864.MAX_ROWS then return end
   _c.rows = _c.rows + 1
   log:always('V864 ' .. fmt, ...)
end

local function _install()
   local FT = radiant.mods.require('stonehearth_ace.components.fish_trap.fish_trap_component')
   assert(type(FT) == 'table', 'FishTrapComponent missing')
   assert(rawget(FT, '_aoc_v864') == nil, 'already wrapped')
   local recheck0, update0 = FT.recheck_water_entity, FT._update_water_region
   assert(type(recheck0) == 'function' and type(update0) == 'function', 'fish trap water methods missing')
   local water_lib = radiant.mods.require('stonehearth_ace.lib.water.water_lib')
   assert(type(water_lib) == 'table' and type(water_lib.get_water_in_front_of_entity) == 'function', 'water_lib missing')
   rawset(FT, '_aoc_v864', true)
   rawset(FT, 'recheck_water_entity', function(self, is_startup, ...)
      pcall(function()
         _c.rechecks = _c.rechecks + 1
         local water, origin = water_lib.get_water_in_front_of_entity(self._entity)
         if water then _c.found = _c.found + 1 else _c.missing = _c.missing + 1 end
         local loc = radiant.entities.get_world_grid_location(self._entity)
         _row('recheck trap=%d startup=%s at=%s facing=%s water=%s origin=%s', self._entity:get_id(), tostring(is_startup),
            tostring(loc), tostring(radiant.entities.get_facing(self._entity)), water and tostring(water:get_id()) or 'none', tostring(origin))
      end)
      return recheck0(self, is_startup, ...)
   end)
   rawset(FT, '_update_water_region', function(self, ...)
      local id = self._entity and self._entity:get_id() or -1
      local res = { update0(self, ...) }
      pcall(function()
         _c.updates = _c.updates + 1
         local gone = not self._entity:is_valid()
         if gone then _c.destroyed = _c.destroyed + 1 end
         local wr = self._sv.water_region
         _row('update trap=%d water=%s region_empty=%s destroyed=%s', id,
            self._sv.water_entity and tostring(self._sv.water_entity:is_valid() and self._sv.water_entity:get_id() or 'invalid') or 'none',
            tostring(wr == nil or wr:empty()), tostring(gone))
      end)
      return unpack(res)
   end)
end

function V864.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v864_census', false) ~= true then return end
   local ok, err = pcall(_install)
   if not ok then
      log:always('V864 census SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v864', _c) end)
   log:always('V864 census INSTALLED (fish trap water lookups and region updates, read-only)')
end

return V864
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 76790933
