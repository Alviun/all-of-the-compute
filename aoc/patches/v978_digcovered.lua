--[[
   V-978 A building's dig step finishes or waits when its dig region yields no zone of its own (gate v978_fix, default
   on since its fix/control cells c140; kill switch mods.aoc.v978_fix=false; server, MPGate first).

   Build2's NewMiningNode (new_mining_node.lua:36-49) calls stonehearth.mining:dig_region per terrain region and listens
   only to the zones it gets back. dig_region (mining_service.lua:176-197) subtracts every existing zone of the town and
   returns nil when the region is already covered (a regular, perhaps paused, mining designation) or when the terrain
   is gone. With no zone of its own the node has no listener and never sends node_complete (:68-75), and restore
   (:51-60) re-listens to none, so the plan (plan.lua:92-113) never advances. ACE lists a monkey patch for this class
   (ace_new_mining_node) but ships no such file; ACE logs it as invalid and the stock class runs.

   Fix: after start and after a running restore, a node with regions but no zone of its own looks at its regions'
   remaining terrain (the same bounds/bedrock trim as dig_region). None left: node_complete as when its own zones are
   done. Some left: the node watches the town's zones that cover it (destroy, read only, ownership untouched) and runs
   its live start again when the last one is gone, so uncovered terrain gets its own zone or the node completes. The
   watch lives in a side table, never in the node's saved fields; destroy drops it. Zones made by that restart are
   paused when the building's saved status is paused, as Plan pauses a node it starts. A node with its own zones is stock.
]]

local MPGate = require 'lib.mp_gate'

local V978 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v978'))
local _installed = false
local _c = { settles = 0, empty_done = 0, watched = 0, watch_zones = 0, restarts = 0, uncovered = 0, mp = 0, faults = 0,
             delivered = 0 }
V978.counters = _c
V978._cell_active = false

local CLASS = 'stonehearth.components.building2.plan.nodes.new_mining_node'
local SRC = 'stonehearth/components/building2/plan/nodes/new_mining_node.lua'
local PINS = {
   start = { SRC, 36, 49, '416335fb:1191' },
   restore = { SRC, 51, 60, 'a5e8835f:558' },
   destroy = { SRC, 20, 30, 'edf398e3:632' },
   _on_mine_done = { SRC, 68, 75, '07a98257:450' },
}

-- node -> { traces = { zone id -> listener }, left = n }; weak so a dropped node never stays alive here
local _watch = setmetatable({}, { __mode = 'k' })
V978._watch = _watch

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _drop(node)
   local w = _watch[node]
   if not w then return end
   _watch[node] = nil
   for _, t in pairs(w.traces) do pcall(function() t:destroy() end) end
end
V978._drop = _drop

-- the region's terrain that a dig could still remove, trimmed as mining_service.lua:183-189 does
function V978._remaining(region)
   local trimmed = V978._landmark.intersect_with_terrain_bounds_and_remove_bedrock(region)
   return radiant.terrain.intersect_region(trimmed)
end

local function _zone_region(zone)
   local loc = radiant.entities.get_world_grid_location(zone)
   return zone:add_component('stonehearth:mining_zone'):get_region():get():translated(loc)
end

-- the saved building status (building.lua:897-915), so a pause survives a load the side table does not
function V978._building_paused(node)
   local ok, paused = pcall(function()
      local b = node._building:get('stonehearth:build2:building')
      return b._sv.building_status == stonehearth.constants.building.building_status.PAUSED
   end)
   return ok and paused == true
end

local function _receipt(what)
   if not V978._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V978 DELIVERED #1 a building dig step with no zone of its own %s', what) end)
   end
end

-- a node whose regions gave no zone of its own: complete when no terrain is left, else wait for the covering zones
function V978._settle(node)
   if not radiant.empty(node._mining_zones) or radiant.empty(node._mining_regions) then return end
   _drop(node)
   _c.settles = _c.settles + 1
   local remaining = {}
   for _, region in pairs(node._mining_regions) do
      local r = V978._remaining(region)
      if not r:empty() then remaining[#remaining + 1] = r end
   end
   if #remaining == 0 then
      _c.empty_done = _c.empty_done + 1
      _receipt('completed: its terrain is already gone')
      radiant.events.trigger_async(node, 'stonehearth:build2:plan:node_complete')
      return
   end
   local player_id = radiant.entities.get_player_id(node._building)
   local town = stonehearth.town:get_town(player_id)
   local covering = {}
   for id, zone in pairs(town and town:get_mining_zones() or {}) do
      if zone and zone:is_valid() then
         local zr = _zone_region(zone)
         for _, r in ipairs(remaining) do
            if not r:intersect_region(zr):empty() then covering[id] = zone; break end
         end
      end
   end
   if not next(covering) then
      _c.uncovered = _c.uncovered + 1   -- terrain left, no zone over it: the stock outcome, nothing to wait for
      return
   end
   local w = { traces = {}, left = 0 }
   _watch[node] = w
   for id, zone in pairs(covering) do
      w.left = w.left + 1
      _c.watch_zones = _c.watch_zones + 1
      w.traces[id] = radiant.events.listen_once(zone, 'radiant:entity:destroy', function()
         if _watch[node] ~= w then return end
         w.traces[id] = nil
         w.left = w.left - 1
         if w.left > 0 then return end
         _watch[node] = nil
         _c.restarts = _c.restarts + 1
         local ok = pcall(function()
            node:start()
            if not radiant.empty(node._mining_zones) then
               -- Plan._advance_plan pauses a node it starts while the building is paused (plan.lua:109-113)
               if V978._building_paused(node) then node:set_paused(true) end
               _receipt('dug the terrain another zone had covered')
            end
         end)
         if not ok then _c.faults = _c.faults + 1 end
      end)
   end
   _c.watched = _c.watched + 1
end

local function _after(node)
   if MPGate.latched() then _c.mp = _c.mp + 1; return end
   local ok = pcall(V978._settle, node)
   if not ok then _c.faults = _c.faults + 1 end
end

function V978._install(N, landmark)
   assert(type(N) == 'table', 'NewMiningNode missing')
   assert(rawget(N, '_aoc_v978') == nil, 'already patched')
   assert(type(landmark) == 'table' and type(landmark.intersect_with_terrain_bounds_and_remove_bedrock) == 'function',
      'LandmarkLib trim missing')
   for _, name in ipairs({ 'start', 'restore', '_on_mine_done' }) do
      local ok, why = _matches(rawget(N, name), PINS[name])
      assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   -- radiant.class keeps destroy; unclasslib would move it to __user_destroy: wrap the slot that holds the pinned body
   local slot
   for _, name in ipairs({ 'destroy', '__user_destroy' }) do
      if _matches(rawget(N, name), PINS.destroy) then slot = name; break end
   end
   assert(slot, 'destroy is not the pinned stock body')
   V978._landmark = landmark
   local start, restore, destroy = rawget(N, 'start'), rawget(N, 'restore'), rawget(N, slot)
   N._aoc_v978 = true
   N.start = function(self, ...)
      local r = { start(self, ...) }
      _after(self)
      return unpack(r)
   end
   N.restore = function(self, running, ...)
      local r = { restore(self, running, ...) }
      if running then _after(self) end
      return unpack(r)
   end
   N[slot] = function(self, ...)
      _drop(self)
      return destroy(self, ...)
   end
end

function V978.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v978_fix', true) == false then
      log:always('PATCH v978_fix SKIPPED (kill switch mods.aoc.v978_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V978._install(radiant.mods.require(CLASS), radiant.mods.require('stonehearth.lib.landmark.landmark_lib'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v978', _c) end) end
   log:always('PATCH v978_fix %s', ok and 'INSTALLED (a building dig step with no zone of its own completes or waits for the covering zone)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V978
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a91104b3
