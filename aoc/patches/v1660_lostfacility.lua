--[[
   V-1660 A town whose hearth, banner or shrine is gone can still be upgraded (server; with and without ACE; kill switch
   mods.aoc.v1660_fix=false; a player's error report 78322007).

   TownUpgradeEncounter:start looks for the camp hearth, camp banner or shrine that the upgrade replaces among the town's
   items (town_upgrade_encounter.lua _find_facility :376-422) and asserts that it found one. When the thing is gone
   (stolen, destroyed, or turned into another item by a mod) the step stops there: the player has made the choice, but no
   celebration starts, the town keeps its tier and the story of the town never goes on.

   Only when the game finds nothing: the town's own hearth or banner is used if there still is one; otherwise a new one
   of the kind the step asked for is set down beside the banner's place, as at the start of a new game, and the upgrade
   goes on with it.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1660'))
local _installed = false
local _c = { missing = 0, own = 0, made = 0, mp = 0, faults = 0 }
V.counters = _c
V._cell_active = false
V.HEARTH, V.BANNER = 'stonehearth:decoration:firepit_hearth', 'stonehearth:camp_standard'

local function _usable(e) return e ~= nil and radiant.entities.exists(e) end

function V._replace(self)
   local pid, uri = self._sv.ctx.player_id, self._sv._info.old_facility_uri
   if not uri then return nil end
   local town = stonehearth.town:get_town(pid)
   local own = uri == V.HEARTH and town:get_hearth() or uri == V.BANNER and town:get_banner() or nil
   if _usable(own) then
      _c.own = _c.own + 1
      return own, 'the town\'s own'
   end
   local near = town:get_landing_location()
   if not near then return nil end
   local made = radiant.entities.create_entity(uri, { owner = pid })
   radiant.terrain.place_entity(made, radiant.terrain.find_placement_point(near, 2, 20, made), { force_iconic = false })
   stonehearth.inventory:get_inventory(pid):add_item(made)
   if uri == V.HEARTH then town:set_hearth(made) elseif uri == V.BANNER then town:set_banner(made) end
   _c.made = _c.made + 1
   return made, 'a new one'
end

function V._install(C)
   assert(type(C) == 'table', 'TownUpgradeEncounter missing')
   assert(rawget(C, '_aoc_v1660') == nil, 'already patched')
   local old = C._find_facility
   assert(type(old) == 'function', '_find_facility missing')
   rawset(C, '_aoc_v1660', true)
   C._find_facility = function(self, ...)
      local found = old(self, ...)
      if found ~= nil then return found end
      _c.missing = _c.missing + 1
      if MPGate.latched() then _c.mp = _c.mp + 1; return nil end
      local ok, e, how = pcall(V._replace, self)
      if not ok then
         _c.faults = _c.faults + 1
         log:always('V1660 nothing could be set down for the upgrade: %s', tostring(e))
         return nil
      end
      if e and not V._cell_active then
         log:always('V1660 DELIVERED #1 the upgrade found no %s: it goes on with %s', tostring(self._sv._info.old_facility_uri), how)
      end
      return e
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1660_fix', true) == false then
      log:always('PATCH v1660_fix SKIPPED (kill switch mods.aoc.v1660_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.town_upgrade_encounter')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1660', _c) end) end
   log:always('PATCH v1660_fix %s', ok and 'INSTALLED (a town without its hearth or banner can be upgraded)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1b6e2e91
