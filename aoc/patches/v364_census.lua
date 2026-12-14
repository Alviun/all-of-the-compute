--[[
   V-364 census probe (gate v364_census, default OFF; census-first).
   ACE's PatrolBannerRenderer:_update_render clears the path node,
   re-adds every line and calls create_buffers on EVERY datastore/
   UI-mode/highlight/selection poke without any identity check
   (patrol_banner_renderer.lua:112-132,151-166); prev-banner metadata
   writes dirty three times per swap. This probe wraps the live body
   and counts calls whose full input snapshot (mode, player match,
   world location, subterranean visibility, path RGBA and every path
   coordinate) is identical to the previous call on the same renderer
   instance -- exactly the geometry rebuilds the contracted snapshot
   memo would skip. No behavior change.
]]

local V364 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v364'))
local _installed = false
local _c = { calls = 0, identical = 0, changed = 0, first = 0, nodigest = 0, err = 0 }
V364.counters = _c

local _memo = setmetatable({}, { __mode = 'k' })

local function _snapshot(self)
   local parts = {}
   parts[#parts + 1] = tostring(_radiant.client.get_player_id() == self._entity:get_player_id())
   parts[#parts + 1] = tostring(self:_in_appropriate_mode())
   local loc = radiant.entities.get_world_location(self._entity)
   parts[#parts + 1] = loc and string.format('%.2f,%.2f,%.2f', loc:get_xyz()) or 'niloc'
   parts[#parts + 1] = tostring(stonehearth.subterranean_view:is_visible(self._entity))
   local data = self._datastore:get_data()
   local col = data.path_color
   parts[#parts + 1] = col and table.concat(col, ',') or 'defcol'
   local path = data.path_to_next_banner or {}
   for i, p in ipairs(path) do
      local x, y, z = p:get_xyz()
      parts[#parts + 1] = string.format('%.2f,%.2f,%.2f', x, y, z)
   end
   return table.concat(parts, '|')
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local PBR = radiant.mods.require('stonehearth_ace.renderers.patrol_banner.patrol_banner_renderer')
   assert(type(PBR) == 'table', 'PatrolBannerRenderer saknas')
   assert(rawget(PBR, '_sperf_v364') == nil, 'already installed')
   local old = PBR._update_render
   assert(type(old) == 'function', '_update_render saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('patrol_banner_renderer', 1, true)
      and d.linedefined == 112 and d.lastlinedefined == 132,
      '_update_render okand kropp: ' .. tostring(d.short_src)
      .. ':' .. tostring(d.linedefined))
   PBR._sperf_v364 = true

   PBR._update_render = function(self, ...)
      local okS = pcall(function()
         _c.calls = _c.calls + 1
         local okD, dig = pcall(_snapshot, self)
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
      return old(self, ...)
   end

   radiant.set_realtime_interval('sperf v364 census', 60000, function()
      log:always('V364CENSUS SUMMARY calls=%d first=%d identical=%d changed=%d nodigest=%d err=%d',
         _c.calls, _c.first, _c.identical, _c.changed, _c.nodigest, _c.err)
   end)
end

function V364.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v364_census', false) ~= true then
      log:always('PATCH v364_census SKIPPED (gate off; census-first)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v364_census %s%s',
      ok and 'INSTALLED (identisk-snapshot-census pa PatrolBannerRenderer._update_render)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V364
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9db7e1db
