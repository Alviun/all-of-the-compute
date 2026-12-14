--[[
   V-968 A released storage reservation resets V-848's failed-item backoff as a removed item does (kill switch
   v968_fix, default on since 2026-11-10; server, MPGate first). Fix/control cells c137 (Sumter) and c138 (Ottoman):
   16-19 wake-ups in about three game hours, none in the control legs; work counters of c137 over the whole boot:
   V-848 requeues scheduled 35 with the fix against 22 without, the same 12 back-offs in both, so the wake-ups cost
   13 extra requeue passes and V-848's backoff stays in force.

   can_reserve_space counts items and reserved slots (storage_component.lua:316-318). ACE's reserve_space
   (ace_storage_component.lua:240-267) hands out a lease whose release, on destroy or after the 3 h expiry timer, lowers
   _reserved_count with no capacity event. An item with no reservable destination goes to _failed_items
   (restock_director.lua:702-740), and V-848 backs that director's requeue off up to 3 600 game seconds, resetting it only
   when a full storage loses an item (v848_requeueback.lua:90-120). So when the only free slot was held by an errand
   that fails, the item behind it keeps waiting out the long delay although the slot is free again.

   Fix: reserve_space as ACE's body (pinned) whose release notes when the storage could not take a reservation before it
   and the release made room. The note is checked on the next game loop, after the director's own lease exchange
   (restock_director.lua:810-824 destroys the first lease and reserves a larger one in the same call): if the storage can
   still take a reservation and can take one of that player's failed restock items (its own filter; c123 showed that
   counting every natural release reset V-848's backoff about twice a second), V848._space_freed runs for its player
   exactly as for a removed item. Amounts, the exactly-once release, the 3 h expiry and every queue are ACE's; without
   V-848 installed nothing is kicked.
]]

local MPGate = require 'lib.mp_gate'

local V968 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v968'))
local _installed = false
local _c = { leases = 0, releases = 0, made_room = 0, checks = 0, kicks = 0, retaken = 0, unwanted = 0, gone = 0, mp = 0,
             faults = 0, delivered = 0 }
V968.counters = _c
V968._cell_active = false
V968.LEASE_EXPIRY = '3h'   -- ace_storage_component.lua:7 STORAGE_LEASE_EXPIRY

local CLASS = 'stonehearth.components.storage.storage_component'
local PIN = { 'stonehearth_ace/monkey_patches/ace_storage_component.lua', 240, 267, '8775c1d8:1147' }

local _pending = {}   -- storage component -> true, checked on the next game loop
local _loop = nil

local function _matches(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#PIN[1]) == PIN[1] and d.linedefined == PIN[2] and d.lastlinedefined == PIN[3] and h == PIN[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- c123 bound: a release counts only when this storage can take one of the player's failed restock items (its own
-- filter, StorageComponent:passes), scanning at most MAX_SCAN of them; an unknown inventory shape kicks nothing
V968.MAX_SCAN = 64
function V968._wants(sc, pid)
   local inv = stonehearth.inventory:get_inventory(pid)
   local dirs = inv and rawget(inv, '_restock_directors')
   if type(dirs) ~= 'table' then return false end
   local scanned = 0
   for _, d in pairs(dirs) do
      local failed = type(d) == 'table' and rawget(d, '_failed_items')
      if type(failed) == 'table' then
         for _, item in pairs(failed) do
            scanned = scanned + 1
            if item and item:is_valid() and sc:passes(item) then return true end
            if scanned >= V968.MAX_SCAN then return false end
         end
      end
   end
   return false
end

-- one pass over the noted storages: those that can still take a reservation free the player's backed-off requeues
function V968.check()
   local list = _pending
   _pending = {}
   local V848 = require('patches.v848_requeueback')
   for sc in pairs(list) do
      _c.checks = _c.checks + 1
      local ok, err = pcall(function()
         local e = sc._entity
         if not (e and e:is_valid()) then _c.gone = _c.gone + 1; return end
         if not sc:can_reserve_space() then _c.retaken = _c.retaken + 1; return end
         local pid = tostring(e:get_player_id())
         if not V968._wants(sc, pid) then _c.unwanted = _c.unwanted + 1; return end
         _c.kicks = _c.kicks + 1
         V848._space_freed(pid, function(dir, delay) return dir:_request_process_failed_items(delay) end)
         if not V968._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V968 DELIVERED #1 a released storage reservation retried the failed restock items at the short delay')
         end
      end)
      if not ok then _c.faults = _c.faults + 1 end
   end
end

local function _note(sc)
   _pending[sc] = true
   if _loop then return end
   _loop = radiant.on_game_loop('aoc v968 lease release', function()
      local l = _loop
      _loop = nil
      if l then l:destroy() end
      local ok = pcall(V968.check)
      if not ok then _c.faults = _c.faults + 1 end
   end)
end
V968._note = _note

-- ace_storage_component.lua:240-267; only the release adds the made-room note
function V968._reserve_space(self, unused_asker, reason, n)
   if self:can_reserve_space() then
      if not n then
         n = 1
      else
         local max = self:get_capacity() - self._sv.num_items - self._reserved_count
         if n > max then
            n = max
         end
      end
      self._reserved_count = self._reserved_count + n
      _c.leases = _c.leases + 1

      local destroyed = false
      local expiry_timer
      local clear_reservation = function()
            if not destroyed then
               local was_blocked = not self:can_reserve_space()
               self._reserved_count = self._reserved_count - n
               expiry_timer:destroy()
               expiry_timer = nil
               destroyed = true
               _c.releases = _c.releases + 1
               if was_blocked and self:can_reserve_space() then
                  _c.made_room = _c.made_room + 1
                  local ok = pcall(_note, self)
                  if not ok then _c.faults = _c.faults + 1 end
               end
            end
         end
      expiry_timer = stonehearth.calendar:set_timer('storage lease expiry', V968.LEASE_EXPIRY, clear_reservation)
      return { destroy = clear_reservation, quantity = n }
   else
      return nil
   end
end

function V968._install(SC, RD)
   assert(type(SC) == 'table', 'StorageComponent missing')
   assert(rawget(SC, '_aoc_v968') == nil, 'already patched')
   local orig = rawget(SC, 'reserve_space')
   local ok, why = _matches(orig)
   assert(ok, 'reserve_space is not the pinned ACE body: ' .. tostring(why))
   assert(type(SC.can_reserve_space) == 'function' and type(SC.get_capacity) == 'function', 'storage surface missing')
   assert(type(RD) == 'table' and rawget(RD, '_aoc_v848') == true, 'V-848 is not installed: nothing to reset')
   assert(type(require('patches.v848_requeueback')._space_freed) == 'function', 'V848._space_freed missing')
   SC._aoc_v968 = true
   SC.reserve_space = function(self, unused_asker, reason, n)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, unused_asker, reason, n)
      end
      return V968._reserve_space(self, unused_asker, reason, n)
   end
end

function V968.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v968_fix', true) == false then
      log:always('PATCH v968_fix SKIPPED (kill switch mods.aoc.v968_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      V968._install(radiant.mods.require(CLASS), radiant.mods.require('stonehearth.services.server.inventory.restock_director'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v968', _c) end) end
   log:always('PATCH v968_fix %s', ok and 'INSTALLED (a released storage reservation that makes room resets the failed-item backoff)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V968
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bb833a97
