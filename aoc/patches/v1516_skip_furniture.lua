--[[
   V-1516 A furniture item clicked away from a building under construction no longer keeps the building from completing
   (gate v1516_fix, default on; kill switch mods.aoc.v1516_fix=false; server; vanilla and ACE; MPGate first).

   A building's plan places its furniture in a fixture node (building2/plan/nodes/new_fixture_node.lua): one placement
   ghost per drawn-in item, and the node completes only when every ghost has had its item placed (_on_item_placed,
   :129-143). Clicking the ghost away (the destroy_item command, place_item_call_handler.lua:284-294) kills the ghost,
   but the node keeps waiting for it, so a building whose furniture cannot be crafted never completes (Alviun's case,
   Codex G-1410). The game itself drops a fixture whose ghost is gone when the building is loaded (the node's restore,
   stock :37-61 and ACE ace_new_fixture_node.lua:6-29).

   Fix (Alviun 2026-12-02: "man ska kunna klicka bort möbeln och byggnaden ska fortfarande kunna completas"): when the
   player clicks away a ghost the fixture node is waiting for, the node lets go of that one item at once, as a load
   would: its listener is removed, the fixture leaves the node and forgets the ghost, the building's cost row for that
   item is counted off once through the game's own fixture progress event, the building drops the fixture from its own
   list (Building:remove_fixture, so instabuild does not ask for it again), and the node completes when it was the last
   one. Only the player's own destroy_item reaches this (the same owner check as the command, before the ghost dies).
   Doors and windows (a ghost with stonehearth:portal; it cuts the wall) are never skipped (CR-743; Codex G-1411 found
   the first form skipped the cottage's door and window). Pausing, the node's own teardown, a placed item, a fixture's
   replacement ghost after a placed item was killed, and another player's ghost keep the game's behaviour. The ghost
   index drops a ghost when its item is placed and sweeps the node's ghosts that are gone when it registers new ones
   (pause and resume made 33 entries for three live ghosts). Pinned on the stock bodies; any other body keeps stock's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1516'))
local _installed = false
local _c = { watched = 0, skipped = 0, completed = 0, not_waiting = 0, portal = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
local FIXTURE = 'stonehearth:build2:fixture'

local NODE = 'stonehearth/components/building2/plan/nodes/new_fixture_node.lua'
local HANDLER = 'stonehearth/call_handlers/place_item_call_handler.lua'
local BUILDING = 'stonehearth/components/building2/building.lua'
V.PINS = {   -- release-949
   _create_listener = { NODE, 93, 95, '365e26ba:284' },
   _on_item_placed = { NODE, 129, 143, '2494d4da:822' },
   destroy_item = { HANDLER, 284, 294, '5217e939:586' },
   remove_fixture = { BUILDING, 588, 595, '20aadf56:483' },
}

-- ghost id -> the fixture node waiting for it (weak: a node that is gone lets its entries go)
local WAITING = setmetatable({}, { __mode = 'v' })
V._waiting = WAITING

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the node lets go of the fixture waiting for this ghost; true when it did. A door or window is never let go.
function V.skip(node, ghost_id, ghost)
   local fixtures = node._fixtures
   if type(fixtures) ~= 'table' then return false end
   if ghost ~= nil and ghost:get_component('stonehearth:portal') ~= nil then
      _c.portal = _c.portal + 1
      return false
   end
   for id, fixture in pairs(fixtures) do
      local fc = fixture:get(FIXTURE)
      if fc and fc:get_waiting_ghost_id() == ghost_id then
         local uri, quality = fc:get_uri(), fc:get_quality()
         local l = node._listeners and node._listeners[ghost_id]
         if l then l:destroy() end
         if node._listeners then node._listeners[ghost_id] = nil end
         fixtures[id] = nil
         fc:set_waiting_ghost_id(nil)
         WAITING[ghost_id] = nil
         -- the building's cost row for the item, counted off once as a placement does (fixture.lua:88)
         radiant.events.trigger_async(node._building, 'stonehearth:build2:building_fixture_progress', uri, quality)
         -- and the building's own list: instabuild would otherwise ask for the item again
         local bc = node._building and node._building:get('stonehearth:build2:building')
         if bc and type(bc.remove_fixture) == 'function' then bc:remove_fixture(fixture) end
         _c.skipped = _c.skipped + 1
         if node:empty() then
            _c.completed = _c.completed + 1
            radiant.events.trigger_async(node, 'stonehearth:build2:plan:node_complete')
         end
         if _c.delivered == 0 and not V._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V1516 DELIVERED #1 a furniture item clicked away left its building plan (%s)', tostring(uri)) end)
         end
         return true
      end
   end
   _c.not_waiting = _c.not_waiting + 1
   return false
end

function V._install(Node, Handler, Building)
   assert(type(Node) == 'table' and type(Handler) == 'table' and type(Building) == 'table', 'classes missing')
   assert(rawget(Node, '_aoc_v1516_installed') == nil, 'already patched')
   local where = { _create_listener = Node, _on_item_placed = Node, destroy_item = Handler, remove_fixture = Building }
   for name, p in pairs(V.PINS) do
      local ok, why = _matches(rawget(where[name], name), p)
      assert(ok, name .. ' is not the pinned body: ' .. tostring(why))
   end
   local o_listen, o_placed, o_destroy = Node._create_listener, Node._on_item_placed, Handler.destroy_item
   rawset(Node, '_aoc_v1516_installed', true)
   -- every ghost a fixture node waits for (start and restore both come here); the node's ghosts that are gone (a pause
   -- destroys them) leave the index first
   Node._create_listener = function(self, ghost)
      local r = o_listen(self, ghost)
      pcall(function()
         for gid, n in pairs(WAITING) do
            if n == self and radiant.entities.get_entity(gid) == nil then WAITING[gid] = nil end
         end
         WAITING[ghost:get_id()] = self
         _c.watched = _c.watched + 1
      end)
      return r
   end
   -- a placed item's ghost leaves the index
   Node._on_item_placed = function(self, event, ...)
      pcall(function() WAITING[event.ghost_id] = nil end)
      return o_placed(self, event, ...)
   end
   Handler.destroy_item = function(self, session, response, item)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
      else
         -- the command's own condition (:288), checked before the ghost dies
         pcall(function()
            if radiant.entities.exists(item) and radiant.entities.get_player_id(item) == session.player_id then
               local node = WAITING[item:get_id()]
               if node then V.skip(node, item:get_id(), item) end
            end
         end)
      end
      return o_destroy(self, session, response, item)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1516_fix', true) == false then
      log:always('PATCH v1516_fix SKIPPED (kill switch mods.aoc.v1516_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.building2.plan.nodes.new_fixture_node'),
         radiant.mods.require('stonehearth.call_handlers.place_item_call_handler'),
         radiant.mods.require('stonehearth.components.building2.building'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1516', _c) end) end
   log:always('PATCH v1516_fix %s', ok and 'INSTALLED (a furniture item clicked away leaves the building plan, so the building can complete)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aa80b1ec
