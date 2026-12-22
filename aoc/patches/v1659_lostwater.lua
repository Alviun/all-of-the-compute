--[[
   V-1659 One missing water body no longer stops all water (server; with and without ACE; kill switch
   mods.aoc.v1659_fix=false; a player's error report 278190ae).

   The hydrology service keeps every water body in _sv._water_bodies and drops one only in its own destroy_water_body
   (hydrology_service.lua:860-870, with the game's note "TODO: trace pre-destroy and call this logic"). A water entity
   destroyed any other way stays in the list, saved with the town. From then on _get_water_bodies_descending (:1042-1050)
   fails on it at every tick: no water flows, falls, evaporates or is pumped anywhere on the map any more.

   The tick's two steps that read every body or link (ChannelManager:update_all_channels, HydrologyService:
   _process_water_queue) run as shipped. Only when one fails are entries whose entity is gone taken out, with their links
   to other water, and the step runs again: the first reads the link heights anew, the second fails in its sort before any
   water has moved. If none was gone the error is the game's own, reported as before. The list function itself is left
   alone: V-1332's quick step compares it with the game's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1659'))
local _installed = false
local _c = { failed = 0, dropped = 0, links = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local function _alive(e)
   local ok, v = pcall(function() return e:is_valid() end)
   return ok and v == true
end

-- the links are kept by id in both directions (channel_manager.lua _sv._links[from][to], _reverse_links[to][from])
local function _drop_links(cm, id)
   local found = {}
   for to, link in pairs(cm._sv._links[id] or {}) do found[#found + 1] = { id, to, link } end
   for from, link in pairs(cm._reverse_links[id] or {}) do found[#found + 1] = { from, id, link } end
   for _, f in ipairs(found) do
      for _, channel in pairs(f[3].waterfall_channels or {}) do pcall(cm._destroy_waterfall_channel, cm, channel) end
      local row = cm._sv._links[f[1]]
      if row then
         row[f[2]] = nil
         if not next(row) then cm._sv._links[f[1]] = nil end
      end
      cm:_remove_reverse_link(f[1], f[2])
      _c.links = _c.links + 1
   end
end

function V._drop_gone(self)
   local bodies, gone = self._sv._water_bodies, {}
   for id, e in pairs(bodies) do if not _alive(e) then gone[#gone + 1] = id end end
   for _, id in ipairs(gone) do
      bodies[id] = nil
      _c.dropped = _c.dropped + 1
      local ok, err = pcall(_drop_links, self._sv._channel_manager, id)
      if not ok then
         _c.faults = _c.faults + 1
         if _c.faults == 1 then log:always('V1659 the links of a missing water body were left: %s', tostring(err)) end
      end
   end
   if #gone > 0 then
      self.__saved_variables:mark_changed()
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         log:always('V1659 DELIVERED #1 %d missing water bodies taken off the list: the water runs again', #gone)
      end
   end
   return #gone
end

local function _again(old, service)
   return function(self, ...)
      if MPGate.latched() then _c.mp = _c.mp + 1; return old(self, ...) end
      local ok, err = pcall(old, self, ...)
      if ok then return end
      _c.failed = _c.failed + 1
      local ok2, gone = pcall(V._drop_gone, service(self))
      if ok2 and gone > 0 then return old(self, ...) end
      error(err, 0)
   end
end

function V._install(H, M)
   assert(type(H) == 'table' and type(M) == 'table', 'HydrologyService or ChannelManager missing')
   assert(rawget(H, '_aoc_v1659') == nil, 'already patched')
   local queue, update = H._process_water_queue, M.update_all_channels
   assert(type(queue) == 'function' and type(update) == 'function', '_process_water_queue or update_all_channels missing')
   rawset(H, '_aoc_v1659', true)
   H._process_water_queue = _again(queue, function(self) return self end)
   M.update_all_channels = _again(update, function() return stonehearth.hydrology end)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1659_fix', true) == false then
      log:always('PATCH v1659_fix SKIPPED (kill switch mods.aoc.v1659_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.services.server.hydrology.hydrology_service'),
      radiant.mods.require('stonehearth.services.server.hydrology.channel_manager')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1659', _c) end) end
   log:always('PATCH v1659_fix %s', ok and 'INSTALLED (a missing water body no longer stops the water)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cdda687a
