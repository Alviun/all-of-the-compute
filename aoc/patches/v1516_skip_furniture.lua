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

   The building's own craft order gives the item up too (Codex G-1477, Alviun: a lantern clicked away was still crafted).
   ACE tags the orders a building queues with the building's id (ace_crafter_jobs_node.lua start: request_craft_product(
   uri, count, bid); ace_craft_order_list.lua request_order_of: a 'make' order, auto_queued, requested_amount = the
   building's count; insert_order: set_building_id). Only such an order, for this item (its recipe's product or an
   alternate of it) and with no crafter at work on it (is_crafting, or a crafter's progress past unstarted), gives up
   one item through ACE's own change_product_quantity, which rounds a recipe that makes several per craft and adjusts
   the order's ingredient orders, and removes the order at its last item. Items already made stay made: a made item
   lowers requested_amount and remaining (on_item_created), so the reduction only takes from what is still to be made.
   A manual order (no building id), another building's, a maintain order and one a crafter is working on stay in the
   queue, as does every order without ACE (stock orders carry no building) or with ACE bodies other than the pinned
   ones. The Cancel Placement tooltip says so.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1516'))
local _installed = false
local _c = { watched = 0, skipped = 0, completed = 0, not_waiting = 0, portal = 0, mp = 0, delivered = 0,
             order_reduced = 0, order_removed = 0, order_started = 0, order_kept = 0, order_none = 0, order_faults = 0 }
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

-- ACE's order bodies the order release relies on (0.9.6.23); any other body leaves every order alone
local ACE_ORDER = 'stonehearth_ace/monkey_patches/ace_craft_order.lua'
local ACE_LIST = 'stonehearth_ace/monkey_patches/ace_craft_order_list.lua'
local ACE_NODE = 'stonehearth_ace/monkey_patches/ace_crafter_jobs_node.lua'
V.ORDER_PINS = {
   { 'order', 'get_building_id', { ACE_ORDER, 701, 703, '14af88a9:123' } },
   { 'order', 'is_auto_queued', { ACE_ORDER, 631, 633, '846ddf05:150' } },
   { 'order', 'reduce_quantity', { ACE_ORDER, 740, 766, 'c4cb9b0d:1203' } },
   { 'order', 'change_product_quantity', { ACE_ORDER, 791, 809, 'a53049e4:904' } },
   { 'list', 'insert_order', { ACE_LIST, 361, 379, 'dcb6269f:1196' } },
   { 'list', 'request_order_of', { ACE_LIST, 382, 404, '8e4f742d:1188' } },
   { 'list', 'get_order', { ACE_LIST, 406, 411, '8c4570aa:214' } },
   { 'node', 'start', { ACE_NODE, 13, 48, 'a8ba4397:2366' } },
}
-- _on_order_list_changed is not pinned: the release only calls it to tell listeners the list changed, and AOC's V-133 and
-- V-222 wrap it in the default game (cells_fix_20261215_144153 armed nothing while it was pinned)
V._orders_on = false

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

-- The building's own untouched craft order for `uri` gives up one item (see the header). Returns what happened:
-- 'reduced', 'removed', 'started' (kept), 'kept' (a recipe making several per craft still needs the same crafts) or 'none'.
function V.release_order(building, uri)
   if not (building and building:is_valid()) or type(uri) ~= 'string' then return 'none' end
   local bid = building:get_id()
   local pjc = stonehearth.job:get_jobs_controller(radiant.entities.get_player_id(building))
   local jobs = pjc and pjc._sv and pjc._sv.jobs
   if type(jobs) ~= 'table' then return 'none' end
   local wanted_uris = radiant.entities.get_alternate_uris(uri) or {}
   wanted_uris[uri] = true
   for _, job_info in pairs(jobs) do
      local list = job_info._sv and job_info._sv.order_list
      local orders = list and list._sv and list._sv.orders
      if type(orders) == 'table' then
         for _, order in ipairs(orders) do
            local recipe, cond = order:get_recipe(), order:get_condition()
            if order:get_building_id() == bid and order:is_auto_queued() and cond and cond.type == 'make'
                  and recipe and wanted_uris[recipe.product_uri] then
               -- a crafter at work on it (gathering or crafting); items already made are not touched, since the
               -- reduction only lowers what is still to be made (on_item_created lowers requested_amount and remaining)
               local busy = order._sv.is_crafting == true
               local unstarted = stonehearth.constants.crafting_status and stonehearth.constants.crafting_status.UNSTARTED
               for _, p in pairs(order._sv._order_progress_by_crafter or {}) do
                  if p ~= unstarted then busy = true end
               end
               if busy then return 'started' end
               local id = order:get_id()
               local wanted = tonumber(cond.requested_amount) or tonumber(cond.amount) or 1
               local changed = order:change_product_quantity(wanted - 1)
               if list:get_order(id) == nil then
                  list:_on_order_list_changed()
                  return 'removed'
               end
               if changed then
                  list:_on_order_list_changed()
                  return 'reduced'
               end
               return 'kept'
            end
         end
      end
   end
   return 'none'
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
         -- and the building's own craft order for it (ACE, pinned; see the header)
         if V._orders_on then
            local okr, why = pcall(V.release_order, node._building, uri)
            local k = okr and ('order_' .. tostring(why)) or 'order_faults'
            _c[k] = (_c[k] or 0) + 1
         end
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

-- the order release runs only on ACE's pinned bodies; returns '' when armed, else why not
-- AOC's own layers known to keep a pinned body underneath: V-1284 wraps request_order_of (its Maintain branch only; a
-- 'make' order, as a building's, passes through unchanged) and keeps the original in V.orig (the default game:
-- cells_fix_20261215_143615 armed nothing without this)
V.LAYERS = { request_order_of = 'patches.v1284_merch' }

function V._arm_orders(classes)
   if rawget(_G, 'stonehearth_ace') == nil then return 'no ACE (stock orders carry no building)' end
   for _, pin in ipairs(V.ORDER_PINS) do
      local fn = classes[pin[1]] and classes[pin[1]][pin[2]]
      local ok, why = _matches(fn, pin[3])
      if not ok and V.LAYERS[pin[2]] then
         local okl, layer = pcall(function() local m = require(V.LAYERS[pin[2]]); return m end)
         local under = okl and type(layer) == 'table' and type(layer.orig) == 'table' and layer.orig[pin[2]]
         if under and fn ~= under and _matches(under, pin[3]) then ok = true end
      end
      if not ok then return pin[2] .. ' is not the pinned ACE body: ' .. tostring(why) end
   end
   return ''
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
   local orders = 'off'
   if ok then
      pcall(function() require('lib.perf_counters').register('v1516', _c) end)
      local okp, why = pcall(V._arm_orders, {
         order = radiant.mods.require('stonehearth.components.workshop.craft_order'),
         list = radiant.mods.require('stonehearth.components.workshop.craft_order_list'),
         node = radiant.mods.require('stonehearth.components.building2.plan.nodes.crafter_jobs_node') })
      V._orders_on = okp and why == ''
      orders = V._orders_on and 'on' or ('off: ' .. tostring(okp and why or ('fault ' .. tostring(why))))
   end
   log:always('PATCH v1516_fix %s', ok and ('INSTALLED (a furniture item clicked away leaves the building plan, so the building can complete; its building\'s craft order: ' .. orders .. ')')
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aa80b1ec
