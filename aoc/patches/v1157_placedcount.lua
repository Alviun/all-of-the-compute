--[[
   V-1157 A ghost whose root uri the catalog cannot give no longer throws when it is counted as placed (gate v1157_fix,
   default on; kill switch mods.aoc.v1157_fix=false; server, with and without ACE, MPGate first).

   GhostFormComponent:_calculate_root_uri (ghost_form_component.lua:207-220) leaves the root uri nil when the catalog
   has no root for the iconic uri (and reports "Could not find root entity uri"); ACE's _add_to_town and
   _remove_from_town (ace_ghost_form_component.lua:25-62) then pass that nil to Inventory:update_placeable_items_placed
   (inventory.lua:744-759), whose trackers:contains(nil) has no native overload: a second script error on every such
   placement (diagnostics: two installs, 16 each, through a furniture mod's ghost).

   Fix: a nil uri gets the answer an unknown uri gets (false, nothing counted), so _added_to_town stays unset and the
   later removal does not count it down either. The catalog report stays: it names the mod data at fault. Every other
   call is the game's. MP runs the game's.

   With ACE, _add_to_town then requests the town's placement task, and ACE's _request_placement_task
   (ace_town.lua:1102-1134) reads get_catalog_data(iconic_uri).root_entity_uri: an iconic uri the catalog has no entry
   for at all raises there instead. Such a request gets ACE's own answer for a catalog entry without a root (its error
   line, no task). Every other request is ACE's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1157'))
local _installed = false
local _c = { nil_uri = 0, no_catalog = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local function delivered(what)
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1157 DELIVERED #1 %s', what)
   end
end

function V._wrap(Inv)
   if type(Inv) ~= 'table' or type(Inv.update_placeable_items_placed) ~= 'function' then error('Inventory.update_placeable_items_placed missing', 0) end
   if rawget(Inv, '_aoc_v1157') ~= nil then error('already patched', 0) end
   local d = debug.getinfo(Inv.update_placeable_items_placed, 'S')
   if not (tostring(d.source):gsub('\\', '/'):find('services/server/inventory/inventory', 1, true) and d.linedefined == 744 and d.lastlinedefined == 759) then
      error('Inventory.update_placeable_items_placed is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   local old = Inv.update_placeable_items_placed
   Inv._aoc_v1157 = true
   Inv.update_placeable_items_placed = function(self, iconic_uri, quality, update_amount, ...)
      if iconic_uri == nil then
         if MPGate.latched() then
            _c.delegated_mp = _c.delegated_mp + 1
         else
            _c.nil_uri = _c.nil_uri + 1
            delivered('a ghost without a catalog root was not counted as placed (no script error)')
            return false
         end
      end
      return old(self, iconic_uri, quality, update_amount, ...)
   end
end

function V._wrap_town(Town)
   if type(Town) ~= 'table' or type(Town._request_placement_task) ~= 'function' then error('Town._request_placement_task missing (not ACE)', 0) end
   if rawget(Town, '_aoc_v1157') ~= nil then error('Town already patched', 0) end
   local d = debug.getinfo(Town._request_placement_task, 'S')
   if not (tostring(d.source):gsub('\\', '/'):find('monkey_patches/ace_town', 1, true) and d.linedefined == 1102 and d.lastlinedefined == 1134) then
      error('Town._request_placement_task is not the expected ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   local old = Town._request_placement_task
   Town._aoc_v1157 = true
   Town._request_placement_task = function(self, tasks, iconic_uri, ...)
      if iconic_uri ~= nil and stonehearth.catalog:get_catalog_data(iconic_uri) == nil then
         if MPGate.latched() then
            _c.delegated_mp = _c.delegated_mp + 1
         else
            _c.no_catalog = _c.no_catalog + 1
            self._log:error('%s cannot create placement task for iconic %s: it has no root entity!', self._sv.player_id, iconic_uri)
            delivered('an iconic uri without a catalog entry got no placement task (no script error)')
            return
         end
      end
      return old(self, tasks, iconic_uri, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1157_fix', true) == false then
      log:always('PATCH v1157_fix SKIPPED (kill switch mods.aoc.v1157_fix=false)')
      return
   end
   local ok, err = pcall(function() V._wrap(radiant.mods.require('stonehearth.services.server.inventory.inventory')) end)
   if not ok then
      log:always('PATCH v1157_fix SKIPPED (%s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1157', _c) end)
   local okt, errt = pcall(function() V._wrap_town(radiant.mods.require('stonehearth.services.server.town.town')) end)
   log:always('PATCH v1157_fix INSTALLED (a nil placed-item uri is not counted and does not throw; %s; MP runs the game\'s)',
      okt and 'an iconic uri without a catalog entry gets ACE\'s no-root answer in the town request'
      or ('town request half not installed: ' .. tostring(errt)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d840d15a
