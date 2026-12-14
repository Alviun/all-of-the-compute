--[[
   V-363 census probe (gate v363_census, default OFF; census-first).
   Zone member churn dirty-marks the component without touching
   geometry (defense_zone_component.lua:91-100), yet the renderer's
   _update recomputes and calls ZoneRenderer:set_region every time
   (defense_zone_renderer.lua:45-49,76-105) which rebuilds designation
   and ground nodes plus the native stockpile node
   (zone_renderer.lua:93-98,246-270). This probe wraps the CLASS
   set_region and counts, per renderer instance (weak identity), how
   many calls carry a region identical to the previous one -- the
   exact rebuilds the contracted memo would skip. No behavior change.
]]

local V363 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v363'))
local _installed = false
local _c = { calls = 0, identical = 0, changed = 0, first = 0, nodigest = 0, err = 0 }
V363.counters = _c

local _memo = setmetatable({}, { __mode = 'k' })

-- Order-stable digest of a Region2: area + bounds + rect count. An
-- approximation good enough for a census (collisions only understate
-- nothing: equal digests with unequal regions would overcount
-- 'identical', so the digest folds every rect's coordinates too).
local function _digest(region)
   local parts = {}
   local n = 0
   for rect in region:each_cube() do
      n = n + 1
      parts[#parts + 1] = string.format('%d,%d;%d,%d',
         rect.min.x, rect.min.y, rect.max.x, rect.max.y)
   end
   table.sort(parts)
   return n .. '|' .. table.concat(parts, '|')
end

local function _install()
   local ZR = radiant.mods.require('stonehearth.renderers.zone_renderer')
   assert(type(ZR) == 'table', 'ZoneRenderer saknas')
   assert(rawget(ZR, '_sperf_v363') == nil, 'already installed')
   local old = ZR.set_region
   assert(type(old) == 'function', 'set_region saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('zone_renderer', 1, true)
      and d.linedefined == 94 and d.lastlinedefined == 99,
      'set_region okand kropp: ' .. tostring(d.short_src)
      .. ':' .. tostring(d.linedefined))
   ZR._sperf_v363 = true

   ZR.set_region = function(self, region, ...)
      local okS = pcall(function()
         _c.calls = _c.calls + 1
         local okD, dig = pcall(_digest, region)
         if not okD then
            _c.nodigest = _c.nodigest + 1
            return
         end
         local prev = _memo[self]
         if prev == nil then
            _c.first = _c.first + 1
         elseif prev == dig then
            _c.identical = _c.identical + 1
         else
            _c.changed = _c.changed + 1
         end
         _memo[self] = dig
      end)
      if not okS then _c.err = _c.err + 1 end
      return old(self, region, ...)
   end

   radiant.set_realtime_interval('sperf v363 census', 60000, function()
      log:always('V363CENSUS SUMMARY calls=%d first=%d identical=%d changed=%d nodigest=%d err=%d',
         _c.calls, _c.first, _c.identical, _c.changed, _c.nodigest, _c.err)
   end)
end

function V363.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v363_census', false) ~= true then
      log:always('PATCH v363_census SKIPPED (gate off; census-first)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v363_census %s%s',
      ok and 'INSTALLED (identisk-region-census pa ZoneRenderer.set_region)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V363
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file df3a68e2
