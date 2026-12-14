--[[
   V-332 host carrier (route aoc:drive_v332 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only).

   The release gate wants a REAL early-storage queued transfer in a save: an
   entity that carries both stonehearth_ace:universal_storage (an access node)
   and a stonehearth:storage with items. On load ACE's storage restore
   (ace_storage_component.lua:40-49) queues those items for the group storage,
   the node registers before stonehearth:inventory:initialized, and the transfer
   runs from that event (universal_storage.lua:83-99, 431-459) -- the path
   v080_wins.lua's V-332 replica guards.
     setup   build the carrier in the running village: a large crate placed in
             the world near a real public storage, the universal_storage
             component added (registers with the default category, creates the
             group storage at Point3.zero), then oak logs added to the crate's own
             storage AFTER registration so they are still there at save time.
     verify  after a load: the crate lost its storage component, kept the access
             node, every log now sits in the group storage, the queues are empty,
             the replica counters (resets / skipped_unactivated) and whether the
             group storage had a filter cache.
   The driver saves the world (benchmark_save_at_end) and loads it under fix and
   control; this module never calls the transfer bodies itself.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v332cell'))

-- Harness-only entity (aoc/entities/harness/v332_crate.json): the access node is
-- defined in the entity JSON, the storage component too. batch91/92 showed a
-- node added at runtime restores AFTER the JSON storage component, so ACE's
-- storage restore never sees it; a JSON node exists before any restore -- the
-- shape of an older save whose container became an access node.
local CRATE = 'aoc:harness:v332_crate'
local LOG = 'stonehearth:resources:wood:oak_log'
local N_LOGS = 3

local function _first_public_storage()
   local inv = stonehearth.inventory:get_inventory('player_1')
   for _, group in pairs((inv and inv._sv and inv._sv._storage) or {}) do
      for _, se in pairs(group) do
         local sc = se and se:is_valid() and se:get_component('stonehearth:storage')
         if sc and sc:is_public() and radiant.entities.get_world_location(se) then return se end
      end
   end
   return nil
end

local function _ids(list)
   local t = {}
   for _, e in ipairs(list) do t[#t + 1] = tostring(e:get_id()) end
   return table.concat(t, ',')
end

local function _split_ids(s)
   local out = {}
   for id in tostring(s or ''):gmatch('%d+') do out[#out + 1] = tonumber(id) end
   return out
end

local function _storage_items(entity)
   local sc = entity and entity:is_valid() and entity:get_component('stonehearth:storage')
   if not sc then return nil, {} end
   local ids = {}
   for id, item in pairs(sc:get_items() or {}) do
      if item and item:is_valid() then ids[item:get_id()] = true end
   end
   return sc, ids
end

local fx = { crate = nil, us = nil, logs = {} }

local function _set_speed(speed)
   local ok, err = pcall(function() stonehearth.game_speed:set_game_speed(speed, true) end)
   if not ok then log:always('V332CELL set_game_speed(%s) failed: %s', tostring(speed), tostring(err)) end
   return ok
end

function CELL.setup()
   local out = { crate_id = -1, us_id = -1, log_ids = '', placed = false, registered = false, paused = false,
                 json_node = false, crate_items = -1, us_items = -1, group_id = -1, storage_ref = -1 }
   -- batch90 v90a: the village hauled 164 items in the window and the crate's
   -- logs were gone at save time; freeze the sim for the whole save leg.
   out.paused = _set_speed(0)
   local ref = _first_public_storage()
   assert(ref, 'no public storage with a world location')
   out.storage_ref = ref:get_id()
   local base = radiant.entities.get_world_grid_location(ref)
   local crate = radiant.entities.create_entity(CRATE, { owner = 'player_1' })
   out.crate_id = crate:get_id()
   local loc = base + _radiant.csg.Point3(4, 0, 4)
   radiant.terrain.place_entity_at_exact_location(crate, loc, { force_iconic = false })
   out.placed = radiant.entities.get_world_location(crate) ~= nil
   assert(out.placed, 'crate did not land in the world')
   -- The node comes from the entity JSON: its activate (on create) registered
   -- the node with the default category and created/joined the group storage
   -- while the JSON storage component was still empty, so nothing moved yet.
   out.json_node = crate:get_component('stonehearth_ace:universal_storage') ~= nil
   assert(out.json_node, 'harness crate JSON lacks the universal_storage component')
   local us = stonehearth_ace.universal_storage:get_storage_from_access_node(crate)
   out.registered = us ~= nil and us:is_valid()
   assert(out.registered, 'access node did not register')
   out.us_id = us:get_id()
   local usc = crate:get_component('stonehearth_ace:universal_storage')
   out.group_id = (usc and usc:get_group_id()) or -1
   -- A storage component added at RUNTIME (stock defaults: crate, capacity 8;
   -- not in the JSON, so a load never re-creates it after ACE's restore removed
   -- it -- batch93/94 showed the JSON storage coming back and the node removing
   -- itself in post_activate). Items go in after registration: the early-
   -- storage state a save carries (ACE moves them out only at restore).
   local sc = crate:add_component('stonehearth:storage')
   assert(sc, 'harness crate storage component could not be added')
   local logs = {}
   for _ = 1, N_LOGS do
      local item = radiant.entities.create_entity(LOG, { owner = 'player_1' })
      sc:add_item(item, true)
      logs[#logs + 1] = item
   end
   out.log_ids = _ids(logs)
   local _, crate_ids = _storage_items(crate)
   local _, us_ids = _storage_items(us)
   local c, u = 0, 0
   for _, item in ipairs(logs) do
      if crate_ids[item:get_id()] then c = c + 1 end
      if us_ids[item:get_id()] then u = u + 1 end
   end
   out.crate_items, out.us_items = c, u
   fx.crate, fx.us, fx.logs = crate, us, logs
   log:always('V332CELL carrier crate=%d us=%d group=%s logs=%s in_crate=%d in_us=%d placed=%s paused=%s json_node=%s',
      out.crate_id, out.us_id, tostring(out.group_id), out.log_ids, c, u, tostring(out.placed), tostring(out.paused), tostring(out.json_node))
   return out
end

-- Carrier facts right before the save (the driver's post hook): the logs must
-- still be in the crate's own storage, none in the group storage.
function CELL.state()
   local out = { crate_valid = false, us_valid = false, crate_has_storage = false, crate_has_us = false,
                 logs_valid = 0, logs_in_crate = 0, logs_in_us = 0, speed = -1 }
   local crate, us = fx.crate, fx.us
   out.crate_valid = crate ~= nil and crate:is_valid()
   out.us_valid = us ~= nil and us:is_valid()
   if out.crate_valid then
      out.crate_has_storage = crate:get_component('stonehearth:storage') ~= nil
      out.crate_has_us = crate:get_component('stonehearth_ace:universal_storage') ~= nil
   end
   local _, crate_ids = _storage_items(crate)
   local _, us_ids = _storage_items(us)
   for _, item in ipairs(fx.logs) do
      if item and item:is_valid() then
         out.logs_valid = out.logs_valid + 1
         if crate_ids[item:get_id()] then out.logs_in_crate = out.logs_in_crate + 1 end
         if us_ids[item:get_id()] then out.logs_in_us = out.logs_in_us + 1 end
      end
   end
   pcall(function() out.speed = stonehearth.game_speed:get_game_speed() end)
   log:always('V332CELL state crate=%s storage=%s us_comp=%s us=%s logs=%d in_crate=%d in_us=%d speed=%s',
      tostring(out.crate_valid), tostring(out.crate_has_storage), tostring(out.crate_has_us), tostring(out.us_valid),
      out.logs_valid, out.logs_in_crate, out.logs_in_us, tostring(out.speed))
   return out
end

function CELL.verify(arg)
   local crate_id = tonumber(arg and arg.crate_id) or -1
   local us_id = tonumber(arg and arg.us_id) or -1
   local log_ids = _split_ids(arg and arg.log_ids)
   local out = { crate_valid = false, crate_has_storage = false, crate_has_us = false, us_valid = false,
                 us_has_storage = false, logs_total = #log_ids, logs_valid = 0, logs_in_us = 0, logs_in_crate = 0,
                 node_maps_to_us = false, queued_items = -1, queued_destinations = -1, us_cache_present = false,
                 fix_installed = false, resets = -1, skipped_unactivated = -1, skipped_invalid = -1 }
   local crate = radiant.entities.get_entity(crate_id)
   local us = radiant.entities.get_entity(us_id)
   out.crate_valid = crate ~= nil and crate:is_valid()
   out.us_valid = us ~= nil and us:is_valid()
   if out.crate_valid then
      out.crate_has_storage = crate:get_component('stonehearth:storage') ~= nil
      out.crate_has_us = crate:get_component('stonehearth_ace:universal_storage') ~= nil
      local mapped = stonehearth_ace.universal_storage:get_storage_from_access_node(crate)
      out.node_maps_to_us = mapped ~= nil and mapped:is_valid() and mapped:get_id() == us_id
   end
   local usc, us_ids = _storage_items(us)
   out.us_has_storage = usc ~= nil
   out.us_cache_present = usc ~= nil and rawget(usc, '_storage_filter_cache') ~= nil
   local _, crate_ids = _storage_items(crate)
   for _, id in ipairs(log_ids) do
      local e = radiant.entities.get_entity(id)
      if e and e:is_valid() then out.logs_valid = out.logs_valid + 1 end
      if us_ids[id] then out.logs_in_us = out.logs_in_us + 1 end
      if crate_ids[id] then out.logs_in_crate = out.logs_in_crate + 1 end
   end
   -- Where did the logs end up: in the world (dropped), in some container, or gone.
   out.logs_in_world, out.logs_in_other_container, out.log_containers = 0, 0, ''
   pcall(function()
      local inv = stonehearth.inventory:get_inventory('player_1')
      local conts = {}
      for _, id in ipairs(log_ids) do
         local e = radiant.entities.get_entity(id)
         if e and e:is_valid() then
            if radiant.entities.get_world_location(e) then out.logs_in_world = out.logs_in_world + 1 end
            local c = inv and inv:container_for(e)
            if c and c:is_valid() then
               local cid = c:get_id()
               conts[#conts + 1] = tostring(cid)
               if cid ~= crate_id and cid ~= us_id then out.logs_in_other_container = out.logs_in_other_container + 1 end
            end
         end
      end
      out.log_containers = table.concat(conts, ',')
   end)
   out.storages, out.access_nodes = -1, -1
   pcall(function()
      local ps = stonehearth_ace.universal_storage:get_universal_storage_controller('player_1')
      local q, d, s, a, p = 0, 0, 0, 0, 0
      for _ in pairs(ps._queued_items or {}) do q = q + 1 end
      for _ in pairs(ps._queued_destination_storage or {}) do d = d + 1 end
      for _ in pairs((ps._sv and ps._sv.storages) or {}) do s = s + 1 end
      for _ in pairs(ps._access_nodes or {}) do a = a + 1 end
      -- The replica's owned pending transfers (G-853/G-855): saved with the
      -- controller; empty once a load settled, one entry with the crate's logs
      -- while a forced debt is held.
      local pi = 0
      for _, e in pairs((ps._sv and ps._sv._aoc_v332_pending) or {}) do
         p = p + 1
         for _ in pairs(e.items or {}) do pi = pi + 1 end
      end
      out.queued_items, out.queued_destinations, out.storages, out.access_nodes, out.pending_entries, out.pending_items = q, d, s, a, p, pi
   end)
   out.transfers_all, out.transfers_one, out.items_moved = -1, -1, -1
   if out.pending_entries == nil then out.pending_entries, out.pending_items = -1, -1 end
   pcall(function()
      local US = require 'stonehearth_ace.services.server.universal_storage.universal_storage'
      out.fix_installed = rawget(US, '_aoc_v332') == true
   end)
   pcall(function()
      local V080 = require 'patches.v080_wins'
      local c = V080._s9b_counters or {}
      out.resets, out.skipped_unactivated, out.skipped_invalid = c.resets or 0, c.skipped_unactivated or 0, c.skipped_invalid or 0
      out.transfers_all, out.transfers_one, out.items_moved = c.transfers_all or 0, c.transfers_one or 0, c.items_moved or 0
      out.deferred, out.replica_err = c.deferred or 0, c.err or 0
      out.exhausted, out.served, out.released, out.items_gone, out.items_uncertain = c.exhausted or 0, c.served or 0, c.released or 0, c.items_gone or 0, c.items_uncertain or 0
      out.force_defer = V080._s9b_force_defer == true
   end)
   log:always('V332CELL verify crate=%s storage=%s us_comp=%s us=%s logs=%d/%d in_us=%d in_crate=%d in_world=%d other_container=%d containers=[%s] queued=%d/%d storages=%d nodes=%d cache=%s fix=%s transfers=%d/%d moved=%d resets=%d skipped_unactivated=%d',
      tostring(out.crate_valid), tostring(out.crate_has_storage), tostring(out.crate_has_us), tostring(out.us_valid),
      out.logs_valid, out.logs_total, out.logs_in_us, out.logs_in_crate, out.logs_in_world, out.logs_in_other_container, out.log_containers,
      out.queued_items, out.queued_destinations, out.storages, out.access_nodes,
      tostring(out.us_cache_present), tostring(out.fix_installed), out.transfers_all, out.transfers_one, out.items_moved, out.resets, out.skipped_unactivated)
   return out
end

function CELL.drive(cmd, arg)
   assert(cmd == 'setup' or cmd == 'state' or cmd == 'verify', 'unknown command')
   return CELL[cmd](arg)
end

-- Harness ordering hook (mods.aoc.v332_carrier_hook, default off; installed
-- from aoc_server after the ACE boundary, before a save restores). In this
-- world the inventory activates BEFORE the node's activate registers it
-- (batch94: V332TRACE all queued_entries=1 destinations=0 at 10:30:09, the
-- node registered 10:30:11), so ACE's batched transfer runs with no
-- destination and the queued items are orphaned -- a different ordering than
-- the reported regression, where the node was registered first and the
-- batched reset hit an unactivated destination. The hook registers the node
-- the moment ACE queues its items at restore, i.e. before the inventory
-- activates, which is the reported ordering. Nothing else changes: the queue,
-- the transfer and the reset are ACE's / the replica's own bodies.
local _hook_installed = false
CELL._hook_counters = { registered = 0, skipped = 0, err = 0 }

function CELL.install(ctx)
   if _hook_installed or ctx ~= 'server' then return end
   _hook_installed = true
   -- Harness debt leg (mods.aoc.v332_force_defer, default off): every valid
   -- destination reads as not yet activated, so a load forms the long-lived
   -- pending debt (budget spent) that the driver then saves; the resume leg
   -- loads that save without the gate.
   if radiant.util.get_config('v332_force_defer', false) == true then
      local okf, errf = pcall(function()
         local V080 = require 'patches.v080_wins'
         V080._s9b_force_defer = true
      end)
      log:always('PATCH v332_force_defer %s', okf and 'INSTALLED (harness: every destination reads as not yet activated)' or ('SKIPPED err=' .. tostring(errf)))
   end
   if radiant.util.get_config('v332_carrier_hook', false) ~= true then return end
   local ok, err = pcall(function()
      local US = require 'stonehearth_ace.services.server.universal_storage.universal_storage'
      assert(rawget(US, '_aoc_v332_hook') == nil, 'already hooked')
      local old = US.queue_items_for_transfer_on_registration
      assert(type(old) == 'function', 'queue_items_for_transfer_on_registration missing')
      US._aoc_v332_hook = true
      US.queue_items_for_transfer_on_registration = function(self, entity, items)
         local rets = { old(self, entity, items) }
         -- register_storage -> _add_storage calls this same function again for the
         -- same entity (batch95: 196 nested rounds, C stack overflow): never
         -- re-enter while a registration started by the hook is in progress.
         if self._aoc_v332_hook_busy then return unpack(rets) end
         local okr, errr = pcall(function()
            if entity and entity:is_valid() and entity:get_component('stonehearth_ace:universal_storage')
               and not self._access_nodes[entity:get_id()] then
               self._aoc_v332_hook_busy = true
               local n = 0
               for _ in pairs(items or {}) do n = n + 1 end
               stonehearth_ace.universal_storage:register_storage(entity)
               CELL._hook_counters.registered = CELL._hook_counters.registered + 1
               log:always('V332HOOK node %d registered at queue time (items=%d, can_transfer=%s)',
                  entity:get_id(), n, tostring(self._can_transfer_items))
            else
               CELL._hook_counters.skipped = CELL._hook_counters.skipped + 1
            end
         end)
         self._aoc_v332_hook_busy = nil
         if not okr then
            CELL._hook_counters.err = CELL._hook_counters.err + 1
            log:always('V332HOOK register failed err=%s', tostring(errr))
         end
         return unpack(rets)
      end
   end)
   log:always('PATCH v332_carrier_hook %s', ok and 'INSTALLED (harness: node registers when ACE queues its items at restore)' or ('SKIPPED err=' .. tostring(err)))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7db5dd9b
