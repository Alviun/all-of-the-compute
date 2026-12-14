--[[
   CR-346 client mining-zone census for V-1102 (gate cr346m_census, default off; client; read-only besides the HUD view).
   Around every real MiningZoneRenderer:_update (ACE's mixed-in body) the boxed terrain-cut region is read before and
   after the call: in HUD mode a call whose new value has exactly the old structure (cube list in iteration order with
   tags) is a rewrite the candidate skips; outside HUD mode a clear of an already empty box is skipped. Point-set equality
   with a different structure is counted apart (the candidate rewrites those).
   One minute after install the client view is put in HUD mode (as the zone and mining tools do) and four minutes after
   install it is put back in the mode it had, so every live mining-zone renderer updates in both directions.
   The wrapper keeps the original call, returns and errors. One CR346M row per minute.
]]

local CR346M = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('cr346m'))
local Region3 = _radiant.csg.Region3
local _installed = false
local _c = { calls = 0, hud = 0, copy_same = 0, copy_diff = 0, set_same_struct_diff = 0, clear_empty = 0, clear_nonempty = 0,
             cubes = 0, zones = 0, forced_hud = 0, restored = 0, faults = 0 }
CR346M.counters = _c

local function _structure(region)
   local parts = {}
   for c in region:each_cube() do
      local tag = 0
      pcall(function() tag = c.tag or (c.get_tag and c:get_tag()) or 0 end)
      parts[#parts + 1] = string.format('%.17g,%.17g,%.17g,%.17g,%.17g,%.17g,%s', c.min.x, c.min.y, c.min.z, c.max.x, c.max.y, c.max.z, tostring(tag))
   end
   return table.concat(parts, ';'), #parts
end

local function _install()
   local MZR = radiant.mods.require('stonehearth.renderers.mining_zone.mining_zone_renderer')
   assert(type(MZR) == 'table' and type(MZR._update) == 'function' and type(MZR._in_hud_mode) == 'function', 'MiningZoneRenderer missing')
   local orig = MZR._update
   local seen = setmetatable({}, { __mode = 'k' })
   MZR._update = function(self, ...)
      local s0, e0, r0
      pcall(function()
         -- a copy: the box may hand out its live value
         r0 = Region3(self._boxed_region:get())
         s0 = _structure(r0)
         e0 = r0:empty()
      end)
      local r = { pcall(orig, self, ...) }
      local ok = pcall(function()
         _c.calls = _c.calls + 1
         if not seen[self] then seen[self] = true; _c.zones = _c.zones + 1 end
         if s0 == nil then return end
         local r1 = self._boxed_region:get()
         local s1, n1 = _structure(r1)
         if self:_in_hud_mode() then
            _c.hud = _c.hud + 1
            _c.cubes = _c.cubes + n1
            if s1 == s0 then
               _c.copy_same = _c.copy_same + 1
            else
               _c.copy_diff = _c.copy_diff + 1
               if r0:equals(r1) then _c.set_same_struct_diff = _c.set_same_struct_diff + 1 end
            end
         elseif e0 then
            _c.clear_empty = _c.clear_empty + 1
         else
            _c.clear_nonempty = _c.clear_nonempty + 1
         end
      end)
      if not ok then _c.faults = _c.faults + 1 end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2)
   end
   local t, prior = 0, nil
   radiant.set_realtime_interval('aoc cr346m census', 60000, function()
      t = t + 1
      if t == 1 then
         _c.forced_hud = _c.forced_hud + 1
         pcall(function()
            prior = stonehearth.renderer:get_ui_mode()
            stonehearth.renderer:set_ui_mode('hud')
         end)
      elseif t == 4 then
         _c.restored = _c.restored + 1
         pcall(function() stonehearth.renderer:set_ui_mode(prior or 'normal') end)
      end
      log:always('CR346M calls=%d hud=%d copy_same=%d copy_diff=%d set_same_struct_diff=%d clear_empty=%d clear_nonempty=%d cubes=%d zones=%d forced_hud=%d restored=%d faults=%d',
         _c.calls, _c.hud, _c.copy_same, _c.copy_diff, _c.set_same_struct_diff, _c.clear_empty, _c.clear_nonempty, _c.cubes, _c.zones,
         _c.forced_hud, _c.restored, _c.faults)
   end)
end

function CR346M.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('cr346m_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH cr346m_census %s', ok and 'INSTALLED (read-only: V-1102 unchanged mining-zone terrain cuts)' or ('SKIPPED err=' .. tostring(err)))
end

return CR346M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file edb99328
