--[[
   V-439 targeted retirement fixture (gate v439_fixture, default OFF;
   G-553). Reproduces the watchdog replacement chain on a REAL
   RestockDirector against the live inventory, with an exact ledger
   for what destroy() leaves behind:

     1. construct a real director whose storage predicate accepts
        exactly ONE real public storage -- the constructor registers
        the fullness listener (:376) and starts the item machinery;
     2. fabricate three errands with REAL storage_space_leases in the
        three lifecycle states (unclaimed / considering / started);
     3. retire the director through the LIVE destroy chain (v167's
        wrapper and, when armed, v439_census both compose here);
     4. count what survived: the fullness listener the destroy never
        touches, the three leases, and then TRIGGER a real
        fullness_changed on the storage -- the leaked closure must run
        _on_errand_failed on the retired instance and arm a new
        game-loop timer on it (the zombie consequence);
     5. tear everything down idempotently, including the zombie timer,
        so the fixture leaves no live trace.

   Side effect, stated: the synthetic fullness trigger also reaches
   the player's real restock director for that one storage; its
   errands re-queue naturally. Run this in a disposable world only.
   The filter_from_key cache entry is immortal by engine design --
   the same leak the watchdog reboot itself causes (part of the
   finding, not of the fixture).
]]

local V439Fixture = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v439fixture'))
local _installed = false

local function _run()
   local inv = stonehearth.inventory:get_inventory('player_1')
   assert(inv, 'player_1 inventory saknas')

   -- Choose a storage that can actually grant three leases: the first
   -- pick in the Ottoman leg was full and reserve_space returned nil
   -- on lease 3. Trial leases are released again immediately.
   local storage_entity, chosen_sc = nil, nil
   for _, s in pairs(inv:get_all_public_storage()) do
      local sc = s:get('stonehearth:storage')
      if sc then
         local trial = {}
         for i = 1, 3 do
            trial[i] = sc:reserve_space(nil, 'restock errand')
            if not trial[i] then break end
         end
         local got = #trial
         for i = 1, got do
            pcall(function() trial[i]:destroy() end)
         end
         if got == 3 then
            storage_entity, chosen_sc = s, sc
            break
         end
      end
   end
   assert(storage_entity, 'ingen publik storage med 3 lediga leases i varlden')

   assert(chosen_sc, 'storagekomponent saknas')
   local RDC = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   local rd = RDC(inv, false, function(sc) return sc == chosen_sc end)

   local function count_fullness()
      local n = 0
      for _, entry in pairs(rd._storages_by_filter) do
         for _ in pairs(entry.fullness_listeners) do n = n + 1 end
      end
      return n
   end

   local listeners_pre = count_fullness()
   local only_entry = nil
   for _, entry in pairs(rd._storages_by_filter) do only_entry = entry end
   assert(only_entry, 'ingen filterentry -- predikatet accepterade aldrig storagen')

   -- WRAPPER IDENTITY (R7 lesson: callbacks_on_retired=0 with the
   -- listener structurally present): the fullness closure compares
   -- `errand.storage == storage_entity` against ITS OWN captured
   -- wrapper from the constructor's storage walk, and the trigger must
   -- reach the same sender. Use the director's own stored wrapper for
   -- both, never our separately retrieved one.
   local dir_storage = nil
   for _, s in pairs(only_entry.storages) do dir_storage = s end
   assert(dir_storage, 'direktoren lagrade ingen storage')

   local item = nil
   for _, it in pairs(inv:get_all_items()) do
      if it and it:is_valid() then item = it; break end
   end
   assert(item, 'inga items i inventoryt')

   local filter_key = nil
   for _, key in pairs(rd._storage_filters) do filter_key = key end

   -- Three real-lease errands in the three lifecycle states.
   local lease_destroys = 0
   for i = 1, 3 do
      local lease = chosen_sc:reserve_space(nil, 'restock errand')
      assert(lease, 'reserve_space gav ingen lease (' .. i .. ')')
      pcall(function()
         local od = lease.destroy
         lease.destroy = function(...)
            lease_destroys = lease_destroys + 1
            return od(...)
         end
      end)
      rd._errands[900000 + i] = {
         filter_fn = only_entry.filter_fn,
         filter_key = filter_key,
         main_item = item,
         item_location = radiant.entities.get_world_grid_location(item)
            or _radiant.csg.Point3(0, 0, 0),
         extra_items = {},
         storage = dir_storage,
         storage_space_lease = lease,
         score = 0,
      }
   end
   rd._errands[900002].executor = item
   rd._errands[900002].lease_expiry = radiant.gamestate.now() + 60000
   rd._errands[900003].executor = item

   -- Synchronous callback ledger on the instance: shadows the class
   -- method (which v439_census may already wrap) and forwards.
   local callbacks_on_retired = 0
   local retired = false
   local class_oef = rd._on_errand_failed
   rd._on_errand_failed = function(self, eid)
      if retired then
         callbacks_on_retired = callbacks_on_retired + 1
      end
      return class_oef(self, eid)
   end

   local canceled_async = 0
   local cancel_listener = radiant.events.listen(rd,
      'stonehearth:restock:errand_canceled', function()
         canceled_async = canceled_async + 1
      end)

   -- RETIREMENT through the live chain.
   rd:destroy()
   retired = true

   local leaked_fullness = count_fullness()
   local errands_pre_trigger = radiant.size(rd._errands)

   -- The leaked closure must now run against the retired instance.
   -- Positive delivery control: our own probe listener on the same
   -- sender proves the trigger route, so callbacks=0 can never again
   -- be an unmeasured zero.
   local probe_fired = 0
   local probe = radiant.events.listen(dir_storage,
      'stonehearth:storage:fullness_changed', function()
         probe_fired = probe_fired + 1
      end)
   radiant.events.trigger(dir_storage, 'stonehearth:storage:fullness_changed', true)
   probe:destroy()

   local errands_after = radiant.size(rd._errands)
   local zombie_timer = rd._generate_on_next_frame_timer ~= nil

   -- Idempotent teardown of everything the leak left behind.
   cancel_listener:destroy()
   pcall(function()
      if rd._generate_on_next_frame_timer then
         rd._generate_on_next_frame_timer:destroy()
         rd._generate_on_next_frame_timer = nil
      end
   end)
   pcall(function()
      if rd._failed_item_requeue_timer then
         rd._failed_item_requeue_timer:destroy()
         rd._failed_item_requeue_timer = nil
      end
   end)
   for _, entry in pairs(rd._storages_by_filter) do
      for id, l in pairs(entry.fullness_listeners) do
         pcall(function() l:destroy() end)
         entry.fullness_listeners[id] = nil
      end
   end
   rd._storages_by_filter = {}
   for eid, er in pairs(rd._errands) do
      pcall(function() er.storage_space_lease:destroy() end)
      rd._errands[eid] = nil
   end

   local pass = (listeners_pre == 1)
      and (leaked_fullness == 1)
      and (errands_pre_trigger == 3)
      and (callbacks_on_retired == 3)
      and (errands_after == 0)
      and (lease_destroys == 3)
      and zombie_timer
   -- FINAL tag: the v087 window oracle only reads SUMMARY/FINAL rows.
   log:always('V439FIXTURE FINAL pass=%d listeners_pre=%d leaked_fullness=%d errands_pre=%d callbacks_on_retired=%d errands_after=%d lease_destroys=%d zombie_timer=%d canceled_async=%d probe_fired=%d',
      pass and 1 or 0, listeners_pre, leaked_fullness,
      errands_pre_trigger, callbacks_on_retired, errands_after,
      lease_destroys, zombie_timer and 1 or 0, canceled_async, probe_fired)
end

function V439Fixture.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v439_fixture', false) ~= true then
      return
   end
   log:always('V439FIXTURE ARMED (riktad retirement vid benchmark completion)')
   log:always('V439FIXTURE SUMMARY pass=0 listeners_pre=0 leaked_fullness=0 errands_pre=0 callbacks_on_retired=0 errands_after=0 lease_destroys=0 zombie_timer=0 canceled_async=0 probe_fired=0')
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      -- DISPATCH ISOLATION (R8b lesson, probe_fired=0): listeners
      -- registered while a trigger dispatch is running land in
      -- radiant.events' SIDE tables, and a synchronous trigger fired
      -- in the same dispatch only reads the MAIN tables -- so a
      -- fixture that constructs its director AND triggers fullness
      -- inside the completion dispatch can never deliver. The whole
      -- fixture runs on a realtime timer, outside any dispatch; the
      -- side tables merge into main when the dispatch unwinds.
      radiant.set_realtime_timer('aoc v439 fixture run', 300, function()
         local ok, err = pcall(_run)
         if not ok then
            log:always('V439FIXTURE FAIL korfel=' .. tostring(err))
         end
      end)
   end)
end

return V439Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2bb8c251
