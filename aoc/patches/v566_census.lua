--[[
   V-566 natural census (harness gate mods.aoc.v566_census, default off; observation only).

   ACE's container step (find_reachable_storage_containing_best_entity_type_action.lua:33-87) picks a storage by its
   contents and rating without item leases; the next step, ACE's FindEntityTypeInStorage.start_thinking
   (monkey_patches/ace_find_entity_type_in_storage_action.lua:6-61, mixed into
   stonehearth.ai.actions.find_entity_type_in_storage_action), thinks once and ends 'dead: no reservable matching
   items' when every matching item there is leased. The two fixtures could not raise a positive carrier (CR-6, CR-9),
   so this counts the case in a real town instead.

   The wrapper calls the original unchanged, then re-reads the same storage with the same filter: matching items, and
   how many of them this entity can lease. A think whose storage had matches but none leasable is an event; for a
   bounded number of events it also counts the other public storages of the entity's player that hold a leasable
   match (the alternative the chain did not take), and of them the ones the container step itself may pick (no
   stockpile, no consumer, public, removal allowed: its storage filter :33-59). One V566SUM row per minute; V566EVENT
   rows are bounded.
   The re-read goes through ACE's eval_best_passing_item (ace_storage_component.lua:401-), which moves tested items from
   the storage's untested to its passed cache: the census fills that cache earlier, with the results a later think
   would cache. No lease, item or AI state changes.
]]

local V566C = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v566c'))
local _installed = false
local EVENT_ROWS = 60
local ALT_SCAN_MAX = 60
local _c = { thinks = 0, events = 0, events_with_alt = 0, events_with_eligible = 0, alt_scans = 0, rows = 0, faults = 0 }
local _win = { thinks = 0, events = 0, events_with_alt = 0, events_with_eligible = 0 }
V566C.counters = _c

local function _matches(storage_c, filter_fn, entity, owner)
   local n, free = 0, 0
   storage_c:eval_best_passing_item(filter_fn, function(id, item)
      if item and item:is_valid() then
         n = n + 1
         if stonehearth.ai:can_acquire_ai_lease(item, entity, owner) then free = free + 1 end
      end
      return false
   end)
   return n, free
end

-- the storages the container step itself may pick (ACE find_reachable_storage_containing_best_entity_type_action.lua
-- :33-59): no stockpile, no consumer, public and allowing removal
local function _eligible(se)
   if se:get_component('stonehearth:stockpile') or se:get_component('stonehearth_ace:consumer') then return false end
   local sc = se:get_component('stonehearth:storage')
   return sc ~= nil and sc:is_public() and sc:allow_item_removal()
end

-- returns (any public storage with a leasable match, of them the ones the container step may pick)
local function _alternatives(entity, args, chosen)
   local inv = stonehearth.inventory:get_inventory(radiant.entities.get_work_player_id(entity) or radiant.entities.get_player_id(entity))
   if not inv then return -1, -1 end
   local alt, eligible, scanned = 0, 0, 0
   for id, se in pairs(inv:get_all_public_storage()) do
      if scanned >= ALT_SCAN_MAX then break end
      if se:is_valid() and se:get_id() ~= chosen:get_id() then   -- ids, not userdata equality (luabind)
         scanned = scanned + 1
         local sc = se:get_component('stonehearth:storage')
         if sc then
            local _, free = _matches(sc, args.filter_fn, entity, args.owner_player_id)
            if free > 0 then
               alt = alt + 1
               if _eligible(se) then eligible = eligible + 1 end
            end
         end
      end
   end
   return alt, eligible
end
V566C._matches = _matches

function V566C._observe(entity, args)
   _c.thinks = _c.thinks + 1
   _win.thinks = _win.thinks + 1
   local sc = args.storage and args.storage:get_component('stonehearth:storage')
   if not sc or not args.filter_fn then return end
   local n, free = _matches(sc, args.filter_fn, entity, args.owner_player_id)
   if n > 0 and free == 0 then
      _c.events = _c.events + 1
      _win.events = _win.events + 1
      local alt, eligible = -1, -1
      if _c.alt_scans < EVENT_ROWS * 4 then
         _c.alt_scans = _c.alt_scans + 1
         alt, eligible = _alternatives(entity, args, args.storage)
         if alt > 0 then
            _c.events_with_alt = _c.events_with_alt + 1
            _win.events_with_alt = _win.events_with_alt + 1
         end
         if eligible > 0 then
            _c.events_with_eligible = _c.events_with_eligible + 1
            _win.events_with_eligible = _win.events_with_eligible + 1
         end
      end
      if _c.rows < EVENT_ROWS then
         _c.rows = _c.rows + 1
         log:always('V566EVENT entity=%d player=%s storage=%d matches=%d leasable=0 other_storages_with_leasable=%d eligible=%d',
            entity:get_id(), tostring(entity:get_player_id()), args.storage:get_id(), n, alt, eligible)
      end
   end
end

function V566C.install(ctx)
   if _installed or ctx ~= 'server' then return end
   if radiant.util.get_config('v566_census', false) ~= true then return end
   _installed = true
   local ok, err = pcall(function()
      local C = radiant.mods.require('stonehearth.ai.actions.find_entity_type_in_storage_action')
      assert(type(C) == 'table', 'FindEntityTypeInStorage missing')
      assert(rawget(C, '_aoc_v566c') == nil, 'already patched')
      local orig = rawget(C, 'start_thinking')
      assert(type(orig) == 'function', 'start_thinking missing')
      C.start_thinking = function(self, ai, entity, args)
         local r = orig(self, ai, entity, args)
         if not pcall(V566C._observe, entity, args) then _c.faults = _c.faults + 1 end
         return r
      end
      rawset(C, '_aoc_v566c', { original = orig })
      radiant.set_realtime_interval('v566 census', 60000, function()
         pcall(function()
            log:always('V566SUM window thinks=%d events=%d events_with_alternative=%d run_thinks=%d run_events=%d run_with_alternative=%d faults=%d with_eligible=%d run_with_eligible=%d alt_scans=%d',
               _win.thinks, _win.events, _win.events_with_alt, _c.thinks, _c.events, _c.events_with_alt, _c.faults,
               _win.events_with_eligible, _c.events_with_eligible, _c.alt_scans)
         end)
         _win = { thinks = 0, events = 0, events_with_alt = 0, events_with_eligible = 0 }
      end)
   end)
   log:always('PATCH v566_census %s', ok and 'INSTALLED (observation only)' or ('SKIPPED ' .. tostring(err)))
end

-- like idle_census, the census also arms with patches_enabled=false (a stock-ACE control)
if radiant.is_server and radiant.events and radiant.events.listen_once then
   radiant.events.listen_once(radiant, 'stonehearth_ace:server:required_loaded', function() V566C.install('server') end)
end

return V566C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 81e6fde7
