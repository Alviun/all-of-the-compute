--[[
   V-1523 (gate v1523_fix, default on; kill switch mods.aoc.v1523_fix=false; server, with ACE; MPGate first): a
   crafter's spilled ingredients land where the town can reach them.

   When a crafter is demoted or dies, ACE's _distribute_all_crafting_ingredients (ace_crafter_component.lua:86-121)
   outputs the carried ingredients to the town's default storage and spills the rest with require_reachable = the
   town banner (or hearth): output_spawned_items (ace_entities.lua:661) -> item_io_lib.try_output (:62-81) ->
   AceTerrain.find_placement_point(origin, 1, 4, nil, nil, banner) (ace_terrain.lua:27-129). Each candidate asks
   topology.are_connected(banner, point), and the banner's own cell is solid, so the topology has no cell to start
   from: 0 of 80 standing cells around the banner answer yes, while all 80 do from a hearthling and point to point from
   a standing cell beside the banner (CR-869, tools/probe_lua/v1523_anchor.lua). Every spill therefore comes back not
   found and lands on its origin; an origin the town cannot reach (spillroof: a mason demoted on a pillar top,
   cells_control_20261205_183733) keeps the item there.

   Fix: for the duration of ACE's _distribute_all_crafting_ingredients only (the one caller that asks for
   reachability; the same scoping as V-1004's guest search), radiant.terrain.find_placement_point answers through a
   wrapper. When the search comes back not found with an anchor entity (require_reachable itself, else `entity`, ACE's
   rule), ACE's own search without reachability finds a standing cell beside the anchor (the start). ACE's point is
   kept when it is strictly connected to the start (the ordinary case: an origin on the town's ground); otherwise
   V-1004's scan (ACE's loop with the hearthling proxy and strict connectivity to the start) looks around the anchor
   with the same radii and a found point is returned with found=true. No start, or nothing connected near the anchor:
   ACE's answer. Calls that find a point or ask no reachability are ACE's. The function is put back after the body
   (also on an error, which is raised again). MP runs ACE's body. First form (CR-825, parked) retried ACE's own search
   from the banner and failed in the game for the reason above. The cell judges the spot by a hauler: the town picks
   the item up and stores it (spillroof).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1523'))
local _installed = false
local _c = { scopes = 0, misses = 0, no_start = 0, kept = 0, moved = 0, none = 0, delegated_mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN_DISTRIBUTE = { 'CrafterComponent', '_distribute_all_crafting_ingredients', { 'stonehearth_ace/monkey_patches/ace_crafter_component.lua' }, 86, 121, 'be2f3c30:1779' }
V.PIN_FIND = { 'terrain', 'find_placement_point', { 'stonehearth_ace/monkey_patches/ace_terrain.lua' }, 27, 129, '5276bb8d:3178' }

local function delivered(what)
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1523 DELIVERED #1 %s', what)
   end
end

-- the wrapper around one search (exposed for the offline test). d: is_entity, grid_location, strict(a, b),
-- scan(origin, min_r, max_r, start, proxy), proxy()
function V._reachable(find, d)
   return function(origin, min_r, max_r, entity, step, require_reachable, ...)
      local pt, found = find(origin, min_r, max_r, entity, step, require_reachable, ...)
      if found or not require_reachable then return pt, found end
      local anchor = d.is_entity(require_reachable) and require_reachable or entity
      if not (anchor and anchor:is_valid()) then return pt, found end
      _c.misses = _c.misses + 1
      local at = d.grid_location(anchor)
      if not at then return pt, found end
      local start, sfound = find(at, 1, 2)
      if not sfound then
         _c.no_start = _c.no_start + 1
         return pt, found
      end
      if pt and d.strict(start, pt) then
         _c.kept = _c.kept + 1
         return pt, found
      end
      local pt2, found2 = d.scan(at, min_r, max_r, start, d.proxy())
      if not found2 then
         _c.none = _c.none + 1
         return pt, found
      end
      _c.moved = _c.moved + 1
      delivered('a spilled crafting ingredient was placed where the town can reach it')
      return pt2, true
   end
end

function V._install(C, terrain, matches, d)
   if type(C) ~= 'table' or type(terrain) ~= 'table' then error('CrafterComponent or terrain missing', 0) end
   if rawget(C, '_aoc_v1523') ~= nil then error('already patched', 0) end
   local old = rawget(C, '_distribute_all_crafting_ingredients')
   local ok, got = matches(old, V.PIN_DISTRIBUTE)
   if not ok then error('_distribute_all_crafting_ingredients is not ACE\'s pinned body: ' .. tostring(got), 0) end
   ok, got = matches(terrain.find_placement_point, V.PIN_FIND)
   if not ok then error('find_placement_point is not ACE\'s pinned body: ' .. tostring(got), 0) end
   for _, k in ipairs({ 'is_entity', 'grid_location', 'strict', 'scan', 'proxy' }) do
      if type(d) ~= 'table' or type(d[k]) ~= 'function' then error('helper missing: ' .. k, 0) end
   end
   C._aoc_v1523 = true
   C._distribute_all_crafting_ingredients = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ...)
      end
      local find = terrain.find_placement_point
      if type(find) ~= 'function' then return old(self, ...) end
      _c.scopes = _c.scopes + 1
      local scoped = V._reachable(find, d)
      terrain.find_placement_point = scoped
      local okc, err = pcall(old, self, ...)
      if terrain.find_placement_point == scoped then terrain.find_placement_point = find end
      if not okc then
         _c.faults = _c.faults + 1
         error(err, 0)
      end
   end
end

function V.state()
   local out = {}
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1523_fix', true) == false then
      log:always('PATCH v1523_fix SKIPPED (kill switch mods.aoc.v1523_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local V1004 = require 'patches.v1004_guestplace'
      local topo = _radiant.sim.topology
      V._install(radiant.mods.require('stonehearth.components.crafter.crafter_component'), radiant.terrain,
         require('patches.v098_lazy_matmap').matches, {
            is_entity = radiant.entities.is_entity,
            grid_location = radiant.entities.get_world_grid_location,
            strict = function(a, b) return topo.are_strictly_connected(a, b, 0) end,
            scan = V1004.scan,
            proxy = function() return radiant.terrain.get_standable_proxy() end,
         })
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1523', _c) end) end
   log:always('PATCH v1523_fix %s', ok and 'INSTALLED (a crafter\'s spilled ingredients land where the town can reach them; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 05c51072
