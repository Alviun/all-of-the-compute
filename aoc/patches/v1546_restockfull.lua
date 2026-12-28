--[[
   V-1546 ACE's restock pass skips storage groups with no room (gate v1546_fix, default on; kill switch
   mods.aoc.v1546_fix=false; SP only via lib.mp_gate, MP runs ACE's body).

   Cost. A generation pass (RestockDirector:_get_next_restockable_item, ACE restock_director.lua:621-704) pops queued
   items until one has a storage; _eval_item_for_restocking (:706-750) tests each item against every storage group's
   filter (stonehearth.ai:fast_call_filter_fn) and only then asks the group's storages whether they can take one more.
   When no storage has room, the pass empties the whole queue in one game loop, two evaluations per item, each with a
   filter call per group: on Ottoman (storage full) after every reboot of a director and after the load, 100-290 ms
   in one loop (hitch sweep 2026-12-11, cells_fix_20261211_060837: 108 of the 139 restock samples in long loops in
   that pass, the filter calls the largest part).

   Fix. A replica of _eval_item_for_restocking with one change: inside a generation pass a group whose storage list
   (the high-quality one or the other, as ACE picks it) has no storage that can reserve space is passed over before
   its filter call. ACE would call the filter and then find no storage to use, so the result is the same: the same
   storage, the same filter and the same temp_failed entries. Whether a list has room is read once per pass and group
   (stock StorageComponent:can_reserve_space, :317-319, reads counts only); nothing reserves space inside a pass, the
   errand's lease is taken after it returns. A list that cannot be read is left to ACE's way. Outside a pass (no
   other caller in ACE) the replica is ACE's body. The pass bracket wraps the live _get_next_restockable_item (V-530's
   replica) and is cleared after an error too.
   The class slot stays V-206's: installed after V-206, the replica takes the place of ACE's body in V206._dep_eval, so
   V-831's hold and V-206's context wrap it as they wrapped ACE's body and both keep their own owner checks (a first
   form in the slot made both skip: cells_fix_20261211_082620). With V-206 off the replica takes the class slot, and
   V-831 knows it as an owner.
   Receipt: one bounded `V1546 DELIVERED #1` the first time, outside a cell, a pass passes over a group.

   V-1177 (addendum under v1546_fix, CR-880; diagnosis bit mods.aoc.v1177_full=false). Once one item of a pass has
   found every group without room for its quality (high or other), later items of that quality in the same pass skip
   the walk over the groups and go to temp_failed, which is where the walk would put them: the room of a group is read
   once per pass (above), so only a group added or removed inside the pass could change the answer. Every change of
   the groups after the director is built comes through its inventory's storage_added, storage_removed and
   storage_filter_changed events (ACE restock_director.lua:94-101); a listener on each, kept in the director's own
   _storage_listeners (ACE's destroy releases them, :115-118), drops the flag of a running pass. A group whose room
   could not be read keeps the walk. Receipt: one bounded `V1177 DELIVERED #1`.

   G-1536 (addendum under v1546_fix; diagnosis bit mods.aoc.v1546_list=false). When only some groups are full, every
   item still visited every full group (Rhekholm 2026-12-18: 8.2 million visits in 16 minutes, mostly in bursts). The
   first whole walk of a quality in a pass records the groups whose room is not false, in its pairs order; later items
   of that quality walk only that list. Room is read once per pass and group, and the group table does not change
   inside a pass (ACE's pass does not yield), so the walk sees the same groups in the same order and ties go to the same
   storage. Any group change heard by V-1177's listeners ends the list walk for the rest of the pass; a walk that an
   error or a change cut short records nothing. Without the listeners (v1177_full=false, no inventory) and in MP the
   walk is as before. Receipt: one bounded `V1546 DELIVERED list #1`.
]]

local MPGate = require 'lib.mp_gate'

local V1546 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1546'))
local _installed = false
local _active = false
local _c = { passes = 0, skipped = 0, checked = 0, unknown = 0, delegated_mp = 0, delivered = 0,
             full_items = 0, full_drops = 0, full_delivered = 0, list_items = 0, list_skipped = 0, list_drops = 0,
             list_delivered = 0 }
V1546.full = true      -- V-1177; v1177_full=false (diagnosis) walks the groups for every item
V1546.list = true      -- G-1536; v1546_list=false (diagnosis) walks every group for every item
V1546.score_first = true   -- CR-900; v1546_score_first=false (diagnosis) asks reachability before every score
V1546.counters = _c
V1546._cell_active = false

local RD_PATH = 'stonehearth.services.server.inventory.restock_director'
local FILE = 'stonehearth_ace/services/server/inventory/restock_director.lua'
V1546.PIN = { FILE, 706, 750, '74083676:1979' }; V1546.PIN_23B = { FILE, 723, 767, '1a1ea3af:1979' }  -- ACE 0.9.6.23b: same text

-- whether a storage of the list can take one more item
local function _any_room(list)
   for _, storage in pairs(list) do
      local storage_component = storage:get('stonehearth:storage')
      if storage_component and storage_component:can_reserve_space() then
         return true
      end
   end
   return false
end

-- false only when the list was read and no storage has room; true or 'unknown' keep ACE's way
local function _room(pass, storage_entry, high_quality)
   local r = pass[storage_entry]
   if r == nil then
      r = {}
      pass[storage_entry] = r
   end
   local key = high_quality and 'hq' or 'lq'
   local v = r[key]
   if v == nil then
      local ok, any = pcall(_any_room, high_quality and storage_entry.high_quality_storages or storage_entry.storages)
      if ok then
         v = any
      else
         v = 'unknown'
         _c.unknown = _c.unknown + 1
      end
      r[key] = v
      _c.checked = _c.checked + 1
   end
   return v
end

local function _receipt()
   if _c.delivered == 0 and not V1546._cell_active then
      _c.delivered = 1
      pcall(function()
         log:always('V1546 DELIVERED #1 a restock pass passed over a storage group with no room before its filter calls')
      end)
   end
end

-- V-1177: a running pass forgets "every group is full" when the groups change; once per director
local GROUP_EVENTS = { 'stonehearth:inventory:storage_added', 'stonehearth:inventory:storage_removed',
                       'stonehearth:inventory:storage_filter_changed' }
local function _attach(self)
   if rawget(self, '_aoc_v1177') ~= nil then return end
   local inv, list = self._inventory, self._storage_listeners
   if inv == nil or type(list) ~= 'table' then
      rawset(self, '_aoc_v1177', false)
      return
   end
   local function drop()
      local pass = rawget(self, '_aoc_v1546_pass')
      if pass ~= nil and (pass.full_hq or pass.full_lq) then
         pass.full_hq, pass.full_lq = nil, nil
         _c.full_drops = _c.full_drops + 1
      end
      -- G-1536: any change of the groups ends the list walk for the rest of the pass
      if pass ~= nil then
         if pass.list_hq or pass.list_lq then _c.list_drops = _c.list_drops + 1 end
         pass.list_hq, pass.list_lq, pass.no_list = nil, nil, true
      end
   end
   for _, ev in ipairs(GROUP_EVENTS) do
      table.insert(list, radiant.events.listen(inv, ev, drop))
   end
   rawset(self, '_aoc_v1177', true)
end
V1546._attach = _attach

local function _done(self, ok, ...)
   self._aoc_v1546_pass = nil
   if not ok then
      error((...), 0)
   end
   return ...
end

-- V206: the V-206 module when its wrapper owns the class slot (its _dep_eval is ACE's body), else nil
function V1546._wrap(RD, V206)
   local o_eval = V206 and V206._dep_eval or rawget(RD, '_eval_item_for_restocking')
   local o_next = RD._get_next_restockable_item
   V1546.orig_eval, V1546.orig_next = o_eval, o_next
   V1546.mode = V206 and 'under_v206' or 'slot'
   RD._aoc_v1546 = true

   RD._get_next_restockable_item = function(self, ...)
      if not _active or MPGate.latched() or rawget(self, '_aoc_v1546_pass') ~= nil then
         return o_next(self, ...)
      end
      if V1546.full then _attach(self) end
      self._aoc_v1546_pass = {}
      _c.passes = _c.passes + 1
      return _done(self, pcall(o_next, self, ...))
   end

   -- replica of ACE :706-750; the one change is the room check before a group's filter call
   local replica = function(self, item, is_primary, temp_failed)
      local pass = rawget(self, '_aoc_v1546_pass')
      if pass == nil or not _active or MPGate.latched() then
         if _active and MPGate.latched() then _c.delegated_mp = _c.delegated_mp + 1 end
         return o_eval(self, item, is_primary, temp_failed)
      end
      if item:is_valid() then
         local item_id = item:get_id()

         if not self._failed_items[item_id] and not self._reconsidering_items[item_id] and not self._covered_items[item_id] and
               stonehearth.ai:fast_call_filter_fn(self._is_restockable_predicate, item) then
            -- Select the best storage for this item.
            local item_quality = self._item_quality_cache[item_id]
            local high_quality = (item_quality and is_primary) or (not item_quality and not is_primary)
            -- V-1177: every group was found without room for this quality earlier in the pass
            local full_key = high_quality and 'full_hq' or 'full_lq'
            if pass[full_key] then
               _c.full_items = _c.full_items + 1
               if _c.full_delivered == 0 and not V1546._cell_active then
                  _c.full_delivered = 1
                  pcall(function() log:always('V1177 DELIVERED #1 a restock pass with every storage group full passed over the groups for an item') end)
               end
               temp_failed[item_id] = item
               return
            end
            local all_full = V1546.full and rawget(self, '_aoc_v1177') == true
            -- G-1536: the first walk of a quality records, in pairs order, the groups whose room is not false; later
            -- items of that quality walk only those (the room of a group is fixed for the pass, the table unchanged)
            local list_key = high_quality and 'list_hq' or 'list_lq'
            local list = pass[list_key]
            local building
            local iter, st, i0
            if list ~= nil then
               _c.list_items = _c.list_items + 1
               _c.list_skipped = _c.list_skipped + list.n_full
               if _c.list_delivered == 0 and not V1546._cell_active and list.n_full > 0 then
                  _c.list_delivered = 1
                  pcall(function() log:always('V1546 DELIVERED list #1 a restock pass walked only the storage groups with room for a later item') end)
               end
               iter, st, i0 = ipairs(list)
            else
               if V1546.list and rawget(self, '_aoc_v1177') == true and not pass.no_list then building = { n_full = 0 } end
               iter, st, i0 = pairs(self._storages_by_filter)
            end
            local best_storage, best_storage_score, filter_fn
            for _, storage_entry in iter, st, i0 do
               -- a group on the list has room or could not be read, and that holds for the whole pass: asked once
               local room = true
               if list == nil then room = _room(pass, storage_entry, high_quality) end
               if building then
                  if room == false then building.n_full = building.n_full + 1 else building[#building + 1] = storage_entry end
               end
               if room == false then
                  _c.skipped = _c.skipped + 1
                  _receipt()
               elseif stonehearth.ai:fast_call_filter_fn(storage_entry.filter_fn, item) then
                  all_full = false
                  -- first check the storages that prioritize the quality of item this item is
                  local storages
                  if high_quality then
                     storages = storage_entry.high_quality_storages
                  else
                     storages = storage_entry.storages
                  end

                  for _, storage in pairs(storages) do
                     local storage_component = storage:get('stonehearth:storage')
                     if storage_component and storage_component:can_reserve_space() then
                        -- ACE: also check to make sure the item isn't currently stored in an input bin of equal or greater priority
                        if self:_is_storage_higher_priority_for_item(item, storage_component) then
                           if not best_storage then
                              if self:_are_reachable(item, storage) then
                                 best_storage = storage
                                 best_storage_score = self:_rate_storage_for_item(storage, storage_component, item, item_quality)
                                 filter_fn = storage_entry.filter_fn
                              end
                           elseif V1546.score_first then
                              -- CR-900 (Codex G-1443 #2): with a reachable winner, only a strictly better score
                              -- needs the topology question; both are plain reads, the winner is ACE's
                              local storage_score = self:_rate_storage_for_item(storage, storage_component, item, item_quality)
                              if storage_score > best_storage_score and self:_are_reachable(item, storage) then
                                 best_storage = storage
                                 best_storage_score = storage_score
                                 filter_fn = storage_entry.filter_fn
                              end
                           elseif self:_are_reachable(item, storage) then
                              local storage_score = self:_rate_storage_for_item(storage, storage_component, item, item_quality)
                              if storage_score > best_storage_score then
                                 best_storage = storage
                                 best_storage_score = storage_score
                                 filter_fn = storage_entry.filter_fn
                              end
                           end
                        end
                     end
                  end
               else
                  all_full = false
               end
            end
            if all_full and pass[full_key] == nil then pass[full_key] = true end
            -- committed only after a whole walk; a group change inside it (listener) leaves the list unbuilt
            if building and not pass.no_list then pass[list_key] = building end
            if best_storage then
               return best_storage, filter_fn
            else
               temp_failed[item_id] = item
            end
         end
      end
   end
   if V206 then
      V206._dep_eval = replica
   else
      RD._eval_item_for_restocking = replica
   end
end

local function _pinned(fn, pin, body_hash)
   assert(type(fn) == 'function', '_eval_item_for_restocking missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if d.linedefined ~= pin[2] and d.linedefined == V1546.PIN_23B[2] then pin = V1546.PIN_23B end; assert(src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3],
      '_eval_item_for_restocking drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h = body_hash(fn)
   assert(h == pin[4], '_eval_item_for_restocking body differs: ' .. tostring(h) .. ' pinned ' .. pin[4])
end

function V1546._install(RD, body_hash, V206)
   assert(type(RD) == 'table', 'RestockDirector missing')
   assert(rawget(RD, '_aoc_v1546') == nil, 'already patched')
   assert(type(RD._get_next_restockable_item) == 'function', '_get_next_restockable_item missing')
   if rawget(RD, '_sperf_v206') == true then
      assert(type(V206) == 'table' and type(V206._dep_eval) == 'function', 'V-206 owns the slot but its _dep_eval is missing')
      _pinned(V206._dep_eval, V1546.PIN, body_hash)
   else
      V206 = nil
      _pinned(rawget(RD, '_eval_item_for_restocking'), V1546.PIN, body_hash)
   end
   V1546._wrap(RD, V206)
end

function V1546.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1546_fix SKIPPED (ACE not present)')
      return
   end
   if radiant.util.get_config('v1546_fix', true) == false then
      log:always('PATCH v1546_fix SKIPPED (kill switch mods.aoc.v1546_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V1546._install(radiant.mods.require(RD_PATH), require('patches.thought_icon_guard').body_hash, require('patches.v206_restock'))
   end)
   if ok then
      _active = true
      V1546.full = radiant.util.get_config('v1177_full', true) ~= false
      log:always('PATCH v1177_full %s', V1546.full and 'INSTALLED (a restock pass with every storage group full passes over the groups for its later items)'
         or 'SKIPPED (diagnosis bit mods.aoc.v1177_full=false: every item walks the groups)')
      V1546.score_first = radiant.util.get_config('v1546_score_first', true) ~= false
      log:always('PATCH v1546_score_first %s', V1546.score_first and 'INSTALLED (with a reachable winner a storage is scored first and asked for reachability only when strictly better)'
         or 'SKIPPED (diagnosis bit mods.aoc.v1546_score_first=false: reachability before every score)')
      V1546.list = V1546.full and radiant.util.get_config('v1546_list', true) ~= false
      log:always('PATCH v1546_list %s', V1546.list and 'INSTALLED (later items of a pass walk only the storage groups that may have room, in the first walk\'s order)'
         or 'SKIPPED (diagnosis bit mods.aoc.v1546_list=false or v1177_full=false: every item walks every group)')
   end
   log:always('PATCH v1546_fix %s', ok and ('INSTALLED (a restock pass skips the filter calls of storage groups with no room; ' .. tostring(V1546.mode) .. '; MP runs ACE\'s body)') or ('SKIPPED err=' .. tostring(err)))
   if ok then pcall(function() require('lib.perf_counters').register('v1546', _c) end) end
end

-- harness
V1546._set_active = function(on) _active = on == true end
function V1546.state()
   return { on = _active and 1 or 0, mode = tostring(V1546.mode), passes = _c.passes, skipped = _c.skipped, checked = _c.checked, unknown = _c.unknown,
            delegated_mp = _c.delegated_mp, delivered = _c.delivered, full = V1546.full and 1 or 0, full_items = _c.full_items,
            full_drops = _c.full_drops, full_delivered = _c.full_delivered, list = V1546.list and 1 or 0, list_items = _c.list_items,
            list_skipped = _c.list_skipped, list_drops = _c.list_drops, list_delivered = _c.list_delivered }
end

return V1546
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 18118ae2
