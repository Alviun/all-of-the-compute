--[[
   V-283 census probe (gate v283_census, default OFF; census-first per
   the Verified contract "count hover calls and formatting_us"). ACE's
   ItemPlacer:_location_filter stringifies result.brick AND
   result.entity as spam-log arguments on EVERY hovered brick even
   with the spam level off (ace_item_placer.lua:179). This probe wraps
   the live body, counts hover calls, and on every 8th call measures
   the exact cost of those two tostring conversions (re-performed --
   the census adds its own sampled cost, which is why it is gated).
   result.entity may be nil (:181) -- counted separately, tostring(nil)
   is safe. No behavior change: the stock body runs untouched.

   The FIX form (version-locked replica gating only the formatting
   behind log:is_enabled(radiant.log.SPAM)) is built only after this
   census proves materiality on a real placement session.
]]

local V283 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v283'))
local _installed = false
local _c = { calls = 0, samples = 0, nil_entity = 0, fmt_us = 0, err = 0 }
V283.counters = _c

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local IP = radiant.mods.require('stonehearth.services.client.build_editor.item_placer')
   assert(type(IP) == 'table', 'ItemPlacer saknas')
   assert(rawget(IP, '_sperf_v283') == nil, 'already installed')
   local old = IP._location_filter
   assert(type(old) == 'function', '_location_filter saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('ace_item_placer', 1, true)
      and d.linedefined == 176 and d.lastlinedefined == 363,
      '_location_filter okand kropp: ' .. tostring(d.short_src)
      .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   IP._sperf_v283 = true

   local clock = nil
   pcall(function()
      clock = require('lib.sub_profiler').pick_clock(2000, 0.0001)
   end)

   IP._location_filter = function(self, result, selector, ...)
      local okS = pcall(function()
         _c.calls = _c.calls + 1
         if result and result.entity == nil then
            _c.nil_entity = _c.nil_entity + 1
         end
         if clock and result and _c.calls % 8 == 0 then
            _c.samples = _c.samples + 1
            local t0 = clock()
            local a = tostring(result.brick)
            local b = tostring(result.entity)
            local t1 = clock()
            _c.fmt_us = _c.fmt_us + (t1 - t0) * 1000000
            if a == nil and b == nil then _c.err = _c.err + 1 end
         end
      end)
      if not okS then _c.err = _c.err + 1 end
      return old(self, result, selector, ...)
   end

   radiant.set_realtime_interval('sperf v283 census', 60000, function()
      log:always('V283CENSUS SUMMARY calls=%d samples=%d nil_entity=%d fmt_us=%d err=%d',
         _c.calls, _c.samples, _c.nil_entity, math.floor(_c.fmt_us + 0.5), _c.err)
   end)
end

function V283.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v283_census', false) ~= true then
      log:always('PATCH v283_census SKIPPED (gate off; census-first)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v283_census %s%s',
      ok and 'INSTALLED (hover formatting census pa ItemPlacer._location_filter)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V283
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b3acea94
