--[[
   V-499 / V-500 (gates v499_fix and v500_fix, both default ON, SP-only via
   lib.mp_gate; kill switches mods.aoc.v499_fix=false / v500_fix=false).

   Collection quest payment (stock collection_quest_encounter.lua:397-421,
   ACE monkey_patches/ace_collection_quest_encounter.lua:114-153):
     V-499: `_on_collection_paid` consumes the quest storage, kills whatever
            matching items the frozen inventory tracker still lists and shows
            the success bulletin UNCONDITIONALLY -- three demanded, two
            present gives two debited and success. `have_enough` is UI data,
            not a server gate; the Ent request (ent_warning.json) shows a plain
            Accept button, so spending after the snapshot leaves the demand
            short.
     V-500: the pay and cancel callbacks only test that some bulletin exists.
            Two pays can both pass a quantity check and debit twice; a stale
            cancel after a pay still replaces the success bulletin with the
            failed one.

   Form: exact replica of ACE :114-153 with, in front, a server-owned phase
   gate (V-500: a paid quest never pays or cancels again; the flag lives in
   `_sv` so it survives save/load) and an authoritative preflight (V-499:
   quest-storage quantities + inventory-tracker counts per URI must cover the
   whole demand BEFORE the first destruction; a short demand is rejected with
   no debit and no success -- the current bulletin stands and the progress
   view is refreshed). The commit itself, quest-storage consumption order,
   kill semantics and the success bulletin are unchanged. No blind rollback,
   no recreated items, no deadline policy change.

   V-1583 (gate v1583_fix, default ON): a cancel during the collection
   (ACE's progress bulletin offers it) posts the failed bulletin but leaves the
   deadline timer and the inventory trace running; at the deadline stock
   :379-395 replaces the failed (or revenge) bulletin with the payment dialog,
   and a second cancel there runs the failed/revenge flow again. An accepted
   cancel now stops both, and a deadline call that still arrives after a
   cancel (a save from before the fix, persisted V-500 phase) only stops them.
]]

local V499 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v499'))
local _installed = false
local _c = { pays = 0, rejected = 0, committed = 0, repeat_pay_blocked = 0, stale_cancel_blocked = 0, pay_after_cancel_blocked = 0, cancels = 0, err = 0,
             v1583_stopped = 0, v1583_late = 0 }
V499.counters = _c
V499._gates = { v499 = true, v500 = true, v1583 = true }

-- ACE's _on_collection_timer_expired (ace_collection_quest_encounter.lua:94-106).
function V499._timer_pinned(fn)
   local d = type(fn) == 'function' and debug.getinfo(fn, 'S')
   return d and d.short_src:find('ace_collection_quest_encounter', 1, true) ~= nil
      and d.linedefined == 94 and d.lastlinedefined == 106 or false
end

-- Seam (real by default; the cell injects fakes).
V499._deps = {
   kill = function(entity) return radiant.entities.kill_entity(entity) end,
   mpg = nil,
}

-- Unique consumable items for `uri`: the basic inventory tracker tracks every
-- item regardless of its storage situation, so items parked in the quest
-- storage are ALREADY in this count (ace_collection_quest_encounter.lua:180-181:
-- "cached_count is just a separate value not being double-counted"). G-851:
-- adding the quest-storage quantity on top counted the same items twice
-- (demand 4, two unique cached items -> preflight 4, debit 2, success).
local function _available(self, uri, tracking_data)
   if not (tracking_data and tracking_data:contains(uri)) then
      return 0
   end
   local entry = tracking_data:get(uri)
   local n = entry and entry.count
   if type(n) ~= 'number' then
      n = 0
      for _ in pairs(entry and entry.items or {}) do n = n + 1 end
   end
   return n
end

local function _install()
   local CQ = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.collection_quest_encounter')
   assert(type(CQ) == 'table', 'CollectionQuest missing')
   assert(rawget(CQ, '_aoc_v499') == nil, 'already patched')
   local old_paid = CQ._on_collection_paid
   local old_cancel = CQ._on_collection_cancelled
   local dp = debug.getinfo(old_paid, 'S')
   assert(dp.short_src:find('ace_collection_quest_encounter', 1, true) and dp.linedefined == 114 and dp.lastlinedefined == 153,
      '_on_collection_paid is not the ACE body: ' .. tostring(dp.short_src) .. ':' .. tostring(dp.linedefined))
   local dc = debug.getinfo(old_cancel, 'S')
   assert(dc.short_src:find('ace_collection_quest_encounter', 1, true) and dc.linedefined == 109 and dc.lastlinedefined == 112,
      '_on_collection_cancelled is not the ACE body: ' .. tostring(dc.short_src) .. ':' .. tostring(dc.linedefined))
   assert(type(CQ._update_bulletin) == 'function' and type(CQ._destroy_quest_storage) == 'function', 'bulletin/storage helpers missing')
   local old_timer = CQ._on_collection_timer_expired
   if V499._gates.v1583 then
      if not (V499._timer_pinned(old_timer) and type(CQ._stop_collection_timer) == 'function' and type(CQ._stop_tracking_items) == 'function') then
         V499._gates.v1583 = false
         V499._v1583_skip = '_on_collection_timer_expired is not the ACE body or the stop helpers are missing'
      end
   end
   local mpg = V499._deps.mpg
   CQ._aoc_v499 = true
   CQ._aoc_v499_old_paid = old_paid
   CQ._aoc_v499_old_cancel = old_cancel

   -- V-1583: after an accepted cancel the deadline only stops what is left.
   if V499._gates.v1583 then
      CQ._aoc_v1583_old_timer = old_timer
      CQ._on_collection_timer_expired = function(self)
         if mpg ~= nil and mpg.latched() then return old_timer(self) end   -- SP-only
         if V499._gates.v1583 and (self._sv._aoc_v1583_cancelled or self._sv._aoc_v500_phase == 'cancelled') then
            _c.v1583_late = _c.v1583_late + 1
            self:_stop_collection_timer()
            self:_stop_tracking_items()
            return
         end
         return old_timer(self)
      end
   end

   -- Exact replica of ace_collection_quest_encounter.lua:114-153 behind the
   -- phase gate and the preflight.
   CQ._on_collection_paid = function(self)
      if mpg ~= nil and mpg.latched() then return old_paid(self) end   -- SP-only
      if not self._sv.bulletin then
         return false  -- Protect against spam clicks
      end
      _c.pays = _c.pays + 1
      local gates = V499._gates
      if gates.v500 and self._sv._aoc_v500_paid then
         _c.repeat_pay_blocked = _c.repeat_pay_blocked + 1
         if _c.repeat_pay_blocked == 1 then
            log:always('V500 DELIVERED #1 second payment of an already paid collection quest blocked (ACE would have debited again)')
         end
         return false
      end
      -- G-851: a cancelled request is a terminal phase too. Stock cancel (:433-447)
      -- destroys the request bulletin and posts a NEW failed bulletin, so a late
      -- pay from the old dialog would still debit and flip the quest to success.
      if gates.v500 and self._sv._aoc_v500_phase == 'cancelled' then
         _c.pay_after_cancel_blocked = _c.pay_after_cancel_blocked + 1
         return false
      end

      -- take the items!
      local tracking_data = self._player_inventory_tracking_data

      if gates.v499 then
         -- Authoritative preflight over the unique consumable items before
         -- anything is destroyed (the tracker already counts quest-storage items).
         for uri, info in pairs(self._sv.demand) do
            local have = _available(self, uri, tracking_data)
            if have < info.count then
               _c.rejected = _c.rejected + 1
               if _c.rejected == 1 then
                  log:always('V499 DELIVERED #1 collection payment rejected: %s has %d of %d (ACE debited the shortfall and showed success)', tostring(uri), have, info.count)
               end
               -- The current bulletin stands; refresh the progress view from live state.
               if type(self._update_progress) == 'function' then pcall(self._update_progress, self) end
               return false
            end
         end
      end

      if gates.v500 then
         -- Commit exactly once: the phase is owned by the server and persisted.
         self._sv._aoc_v500_paid = true
         self.__saved_variables:mark_changed()
         _c.committed = _c.committed + 1
      end

      -- first take from quest storage
      local removed = {}
      if self._sv._quest_storage then
         local consumed = self._sv._quest_storage:add_component('stonehearth_ace:quest_storage'):destroy_storage(true)
         -- destroying actually destroys the entity, so clear our reference to it and then destroy our listener
         self._sv._quest_storage = nil
         self:_destroy_quest_storage()

         for _, consumed_data in ipairs(consumed) do
            local uri = consumed_data.requirement.uri
            removed[uri] = (removed[uri] or 0) + consumed_data.num_consumed
         end
      end

      for uri, info in pairs(self._sv.demand) do
         local count = info.count - (removed[uri] or 0)
         if count > 0 and tracking_data:contains(uri) then
            local entities = tracking_data:get(uri).items
            for i = 1, count do
               local id, entity = next(entities)
               if entity then
                  V499._deps.kill(entity)
               end
            end
         end
      end

      --Should put a final bulletin here, as a reward
      local bulletin_data = self._sv._info.nodes.collection_success.bulletin
      bulletin_data.ok_callback = '_on_collection_success_ok'
      self:_update_bulletin(bulletin_data, { view = 'StonehearthCollectionQuestBulletinDialog' })
   end

   -- Exact replica of :109-112 behind the phase gate: a cancel that arrives
   -- after a completed payment is stale and changes nothing.
   CQ._on_collection_cancelled = function(self)
      if mpg ~= nil and mpg.latched() then return old_cancel(self) end   -- SP-only
      if V499._gates.v500 and self._sv._aoc_v500_paid then
         _c.stale_cancel_blocked = _c.stale_cancel_blocked + 1
         return false
      end
      if V499._gates.v500 and self._sv.bulletin then
         -- Server-owned terminal phase, persisted with the quest (G-851): a late
         -- pay after this cancel is refused; the failed/revenge flow is stock.
         self._sv._aoc_v500_phase = 'cancelled'
         self.__saved_variables:mark_changed()
         _c.cancels = _c.cancels + 1
      end
      if V499._gates.v1583 and self._sv.bulletin then
         -- V-1583: the cancel ends the collection; its deadline and trace go with it.
         if self._sv.collection_timer then
            _c.v1583_stopped = _c.v1583_stopped + 1
            if _c.v1583_stopped == 1 then
               log:always('V1583 DELIVERED #1 cancelled collection: deadline timer stopped (ACE would later replace the failed bulletin with the payment dialog)')
            end
         end
         self:_stop_collection_timer()
         self:_stop_tracking_items()
         self._sv._aoc_v1583_cancelled = true
         self.__saved_variables:mark_changed()
      end
      self:_ace_old__on_collection_cancelled()
      self:_destroy_quest_storage()
   end
end

-- V499CELL (gate v499_cell): synthetic quests through the installed replica.
local function _run_cell()
   local CQ = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.collection_quest_encounter')
   assert(rawget(CQ, '_aoc_v499') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved = V499._deps
   local killed = 0
   -- A killed item leaves the tracker's items (as the real tracker does), otherwise
   -- ACE's `next(entities)` loop (:139-144) would kill the same entry repeatedly.
   local function fake_kill(e) killed = killed + 1; e.dead = true; if e._items then e._items[e.id] = nil end end
   V499._deps = { kill = fake_kill, mpg = nil }
   local ok, err = pcall(function()
      local URI = 'stonehearth:food:berry'
      -- `have` = unique items the basic tracker lists; `stored_qty` of THOSE sit in
      -- the quest storage (the tracker counts them too -- G-851: the earlier
      -- disjoint stored+inventory model did not match ACE's real boundary).
      local function mk(have, stored_qty)
         local items = {}
         for i = 1, have do items[i] = { id = i, _items = items } end
         local tracking = { contains = function(_, u) return u == URI and have > 0 end,
                            get = function(_, u) return { count = have, items = items } end }
         local storage = nil
         if stored_qty then
            local qs = { get_requirements_status = function() return { { requirement = { uri = URI }, quantity = stored_qty, satisfied = false } } end,
                         destroy_storage = function()
                            -- consuming the storage destroys those items: they leave the tracker
                            for i = 1, stored_qty do local id, _ = next(items); if id then items[id] = nil end end
                            return { { requirement = { uri = URI }, num_consumed = stored_qty } }
                         end }
            storage = { add_component = function() return qs end }
         end
         local s = setmetatable({ _sv = { bulletin = {}, demand = { [URI] = { uri = URI, count = 3 } }, _quest_storage = storage,
                                          _info = { nodes = { collection_success = { bulletin = {} }, collection_failed = { bulletin = {} } } } },
                                  _player_inventory_tracking_data = tracking, __saved_variables = { mark_changed = function() end },
                                  bulletins = {}, cancels = 0, progress = 0 }, { __index = CQ })
         s._update_bulletin = function(self, data) self.bulletins[#self.bulletins + 1] = data end
         s._destroy_quest_storage = function() end
         s._update_progress = function(self) self.progress = self.progress + 1 end
         s._ace_old__on_collection_cancelled = function(self) self.cancels = self.cancels + 1 end
         return s
      end
      -- Arm 1: 2 of 3 present -> rejected, nothing killed, no success bulletin, progress refreshed.
      killed = 0
      local a = mk(2, nil)
      local r1 = a:_on_collection_paid()
      check(r1 == false and killed == 0 and #a.bulletins == 0 and a._sv._aoc_v500_paid == nil and a.progress == 1, 'arm1: 2/3 avvisas utan debit')
      -- Arm 2: 3 of 3 -> commit: 3 killed, success bulletin, phase set.
      killed = 0
      local b = mk(3, nil)
      b:_on_collection_paid()
      check(killed == 3 and #b.bulletins == 1 and b.bulletins[1].ok_callback == '_on_collection_success_ok' and b._sv._aoc_v500_paid == true, 'arm2: 3/3 debiteras exakt och lyckas')
      -- Arm 3: second pay on the same quest -> blocked, nothing killed.
      killed = 0
      local r3 = b:_on_collection_paid()
      check(r3 == false and killed == 0 and #b.bulletins == 1, 'arm3: andra betalningen blockeras')
      -- Arm 4: stale cancel after pay -> blocked.
      local r4 = b:_on_collection_cancelled()
      check(r4 == false and b.cancels == 0, 'arm4: sen cancel efter betalning blockeras')
      -- Arm 5: 3 unique items, 2 of them cached in the quest storage -> commit:
      -- the storage is consumed first (2), one more is killed from the tracker.
      killed = 0
      local c = mk(3, 2)
      c:_on_collection_paid()
      check(killed == 1 and #c.bulletins == 1 and c._sv._quest_storage == nil, 'arm5: 3 unika varav 2 cachade -> lagret forst, en dodad')
      -- Arm 6 (G-851 counterexample): only 2 unique items, both cached. The old
      -- preflight summed stored 2 + tracker 2 = 4 >= 3 and committed; the
      -- tracker already counts cached items, so this is 2 of 3 -> rejected.
      killed = 0
      local d = mk(2, 2)
      local r6 = d:_on_collection_paid()
      check(r6 == false and killed == 0 and d._sv._quest_storage ~= nil, 'arm6: 2 unika (bada cachade) avvisas -- ingen dubbelrakning av lagret')
      -- Arm 7: cancel before pay runs ACE's cancel exactly once.
      local e = mk(0, nil)
      e:_on_collection_cancelled()
      check(e.cancels == 1, 'arm7: cancel fore betalning ar ACE:s')
      -- Arm 8 (control): the ACE body debits the shortfall and shows success.
      -- It kills through radiant.entities directly, so that call is stubbed for this arm only.
      killed = 0
      local f = mk(2, nil)
      local RE = radiant.entities
      local sv_kill = RE.kill_entity
      RE.kill_entity = fake_kill
      local ok8, err8 = pcall(CQ._aoc_v499_old_paid, f)
      RE.kill_entity = sv_kill
      check(ok8 and killed == 2 and #f.bulletins == 1,
         'arm8: ACE-kroppen debiterar 2/3 och visar success -- defekten' .. (ok8 and '' or (' err=' .. tostring(err8))))
      -- Arm 9: no bulletin -> false (spam guard, stock).
      local g = mk(3, nil); g._sv.bulletin = nil
      check(g:_on_collection_paid() == false, 'arm9: utan bulletin false som stock')
      -- Arm 10 (G-851 counterexample 2): cancel, then a late pay from the old
      -- dialog -> refused: nothing killed, no success bulletin, phase cancelled.
      killed = 0
      local h = mk(3, nil)
      h:_on_collection_cancelled()
      local r10 = h:_on_collection_paid()
      check(r10 == false and killed == 0 and #h.bulletins == 0 and h._sv._aoc_v500_paid == nil and h._sv._aoc_v500_phase == 'cancelled' and h.cancels == 1,
         'arm10: sen betalning efter cancel avvisas utan debit')
      -- Arm 11 (control): the ACE body after the same cancel debits 3 and shows success.
      killed = 0
      local h2 = mk(3, nil)
      h2:_ace_old__on_collection_cancelled()
      local RE2 = radiant.entities
      local sv_kill2 = RE2.kill_entity
      RE2.kill_entity = fake_kill
      local ok11, err11 = pcall(CQ._aoc_v499_old_paid, h2)
      RE2.kill_entity = sv_kill2
      check(ok11 and killed == 3 and #h2.bulletins == 1,
         'arm11: ACE-kroppen betalar efter cancel och visar success -- defekten' .. (ok11 and '' or (' err=' .. tostring(err11))))
   end)
   V499._deps = saved
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V499CELL %s arms=11%s', #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V499.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local g499 = radiant.util.get_config('v499_fix', true) == true
   local g500 = radiant.util.get_config('v500_fix', true) == true
   local g1583 = radiant.util.get_config('v1583_fix', true) ~= false
   if not g499 then log:always('PATCH v499_fix SKIPPED (kill switch mods.aoc.v499_fix=false)') end
   if not g500 then log:always('PATCH v500_fix SKIPPED (kill switch mods.aoc.v500_fix=false)') end
   if not g1583 then log:always('PATCH v1583_fix SKIPPED (kill switch mods.aoc.v1583_fix=false)') end
   if not g499 and not g500 and not g1583 then
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v499_fix SKIPPED (ACE not present; stock body differs -- vanilla form not built)')
      if g1583 then log:always('PATCH v1583_fix SKIPPED (ACE not present; the cancel offered during the collection is ACE\'s)') end
      return
   end
   V499._gates = { v499 = g499, v500 = g500, v1583 = g1583 }
   V499._deps.mpg = require 'lib.mp_gate'
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v499_fix SKIPPED err=%s', tostring(err))
      if g1583 then log:always('PATCH v1583_fix SKIPPED err=%s', tostring(err)) end
      return
   end
   if g499 then log:always('PATCH v499_fix INSTALLED (collection payment preflights quest storage + inventory over the whole demand; short demand rejected without debit)') end
   if g500 then log:always('PATCH v500_fix INSTALLED (collection payment commits exactly once; stale cancel after pay is inert)') end
   if V499._gates.v1583 then
      log:always('PATCH v1583_fix INSTALLED (a cancelled collection stops its deadline timer; a late deadline keeps the failed bulletin)')
   elseif g1583 then
      log:always('PATCH v1583_fix SKIPPED (%s)', tostring(V499._v1583_skip))
   end
   pcall(function() require('lib.perf_counters').register('v499', _c) end)
   local want_cell = radiant.util.get_config('v499_cell', false)
   if want_cell == true or want_cell == 'true' then
      local fired = false
      local function arm() if fired then return end; fired = true; local okc, errc = pcall(_run_cell); if not okc then log:always('V499CELL FAIL err=%s', tostring(errc)) end end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
end

return V499
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 92bab304
