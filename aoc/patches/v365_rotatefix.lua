--[[
   V-365 (gate v365_fix, default ON since 2026-09-05, SP-only via
   lib.mp_gate in the server VM; kill switch mods.aoc.v365_fix=false).

   Build2's normal rotation path leaves a wall's paint and holes in the
   old orientation: PerimeterWallData:rotate (perimeter_wall_data.lua:
   314-325) rotates p1/p2 and the fixtures, then calls _new({p1, p2}) and
   _new (:112-125) defaults color_region/hole_region from self. The same
   class rotates both regions in dangerous_rotate (:327-340) and
   translates them in move (:223-239); RoomData:rotate (:511-549) rotates
   the room's own regions with BuildingData.rotate. Those are the intended
   contract -- the wall regions live in the same room-local frame as p1/p2
   (move translates them by the same delta), so they must turn around the
   same pivot.

   Form: exact replica of :314-325 whose ONLY change is passing rotated
   color_region/hole_region to _new -- the same region_utils.rotate call
   dangerous_rotate uses, with the 90-degree turn rotate_point_ninety
   applies to the endpoints. Empty regions are passed through untouched
   (stock outcome, no delivery). Any surprise in the region step drops
   back to stock's _new({p1, p2}) for that call. Installs in BOTH VMs
   (client preview and server commit, like V-403); each VM has its own
   module instance.

   Cell: patches/v365_cell.lua (gate v365_cell) proves the geometry with
   a disposable asymmetric wall in fix and stock mode.
]]

local V365F = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v365fix'))
local _installed = false
local _c = { rotates = 0, regions_rotated = 0, empty = 0, stock_fallback = 0, err = 0, cell_rotates = 0 }
V365F.counters = _c
-- Provenance: the cell's disposable wall rotates through the live class; it
-- is counted separately and never consumes the DELIVERED receipt (G-804).
V365F._in_cell = false

-- Server VM only: lib.mp_gate reads the session-server surface the
-- client VM does not have. Set in install before _install.
local _mpg = nil

local function _pin(PWD, name, lo, hi)
   local fn = PWD[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('perimeter_wall_data', 1, true)
      and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined)
         .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _install()
   local PWD = radiant.mods.require('stonehearth.lib.building.perimeter_wall_data')
   assert(type(PWD) == 'table', 'PerimeterWallData missing')
   assert(rawget(PWD, '_sperf_v365') == nil, 'already patched')
   local wall_utils = radiant.mods.require('stonehearth.lib.building.wall_utils')
   local region_utils = radiant.mods.require('stonehearth.lib.building.region_utils')
   assert(type(wall_utils) == 'table' and type(wall_utils.rotate_point_ninety) == 'function',
      'wall_utils.rotate_point_ninety missing')
   assert(type(region_utils) == 'table' and type(region_utils.rotate) == 'function',
      'region_utils.rotate missing')
   -- The replica was taken from these exact bodies; drift keeps stock.
   local old = _pin(PWD, 'rotate', 314, 325)
   _pin(PWD, '_new', 112, 125)
   _pin(PWD, 'dangerous_rotate', 327, 340)
   local Point2 = _radiant.csg.Point2
   local Point3 = _radiant.csg.Point3

   PWD._sperf_v365 = true
   PWD._sperf_v365_old_rotate = old

   -- Exact replica of :314-325; the ONLY change is the rotated regions
   -- handed to _new.
   PWD.rotate = function(self, degrees, point)
      if _mpg ~= nil and _mpg.latched_for('v365_fix') then return old(self, degrees, point) end   -- SP-only
      _c.rotates = _c.rotates + 1
      point = point or Point2((self.p1.x + self.p2.x) / 2, (self.p1.y + self.p2.y) / 2)
      local new_p1 = wall_utils.rotate_point_ninety(self.p1, point)
      local new_p2 = wall_utils.rotate_point_ninety(self.p2, point)

      for k, v in pairs(self.fixtures) do
         local fixture = stonehearth.building:get_data(k)
         stonehearth.building:mutate_data(fixture:rotate(point))
      end

      local params = { p1 = new_p1, p2 = new_p2 }
      local okR = pcall(function()
         local cr, hr = self.color_region, self.hole_region
         local has_paint = cr ~= nil and not cr:empty()
         local has_hole = hr ~= nil and not hr:empty()
         if has_paint or has_hole then
            -- Same pivot form as dangerous_rotate (:331-332); 90 degrees
            -- is what rotate_point_ninety applied to the endpoints.
            local pivot = -Point3(point.x, 0, point.y)
            params.color_region = cr and region_utils.rotate(cr, 90, pivot) or nil
            params.hole_region = hr and region_utils.rotate(hr, 90, pivot) or nil
            if V365F._in_cell then
               _c.cell_rotates = _c.cell_rotates + 1
            else
               _c.regions_rotated = _c.regions_rotated + 1
               -- One bounded receipt per VM at the first REAL delivery (a player's wall).
               if _c.regions_rotated == 1 then
                  log:always('V365 DELIVERED #1 wall paint/hole regions rotated with the wall (stock left them in the old orientation)')
               end
            end
         else
            _c.empty = _c.empty + 1
         end
      end)
      if not okR then
         -- Any surprise in the region step: stock's own _new({p1, p2}).
         _c.err = _c.err + 1
         _c.stock_fallback = _c.stock_fallback + 1
         params.color_region = nil
         params.hole_region = nil
      end
      return self:_new(params)
   end
end

function V365F.install(ctx)
   if _installed then
      return
   end
   if ctx ~= 'server' and ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v365_fix', true) ~= true then
      log:always('PATCH v365_fix SKIPPED (%s; kill switch mods.aoc.v365_fix=false)', ctx)
      return
   end
   if ctx == 'server' then _mpg = require 'lib.mp_gate' end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v365_fix SKIPPED (%s) err=%s', ctx, tostring(err))
      return
   end
   log:always('PATCH v365_fix INSTALLED (%s; PerimeterWallData:rotate turns paint/hole regions with the wall)', ctx)
   pcall(function()
      require('lib.perf_counters').register('v365', _c)
   end)
end

return V365F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file af394e98
