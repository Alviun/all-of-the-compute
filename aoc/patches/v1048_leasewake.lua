--[[
   V-1048 A storage item search that found every matching item leased by somebody else looks again when one of them
   is released (kill switch mods.aoc.v1048_fix=false; server, MPGate first; ACE only).

   ACE's FindEntityTypeInStorage (monkey_patches/ace_find_entity_type_in_storage_action.lua:6-61) scans the storage's
   matching items once. An item whose AI lease another citizen holds is passed over (:27); ReserveEntity takes such a
   lease for one second while its owner plans (reserve_entity.lua:33). When every matching item is held that way the
   search publishes nothing and installs no wake, so it stays silent until its parent gives up and asks again. On the
   Sumter stress-test save that took 4 to 5 real seconds each time, 21-69 times in eight minutes at one small barrel,
   and in half of them the item was free again after about a second (V1048CENSUS, c366/c367).

   Fix: after a think without output, each matching item that only another holder's lease kept out gets one owned
   listener on its own stonehearth:lease_released_entity_provider event (at most MAX_WATCH per search; the pattern of
   V-974's medicine search). A release schedules one retry on the next game loop, which runs ACE's unchanged body
   again with the same ai, entity and arguments; filter, self-reservation, lease test and rater are the shipped ones.
   After arming, the watched items are tested once more, so a release between the scan and the registration is not
   missed. The listeners and the pending retry are dropped when the search thinks again, when it stops (stop_thinking,
   which the class does not define, is added for that) and when MP latches. No scan of its own beyond the storage's
   filter cache, no polling, no lease or priority changed.

   Addendum 2026-12-02 (Codex G-1405, CLAUDE.md rule 9): the module read every matching item's lease a second time
   after ACE's scan (40 leased items: 88 lease reads instead of ACE's 40). ACE's own answers are now recorded while its
   body runs: for that one synchronous call the AI service instance carries a pass-through of can_acquire_ai_lease
   that notes, for this searcher and owner only, whether an item was takeable and which items were not; it is taken
   off right after the body (an instance observer that was there, a lab cell's, stays under it). The items ACE asks
   about are exactly the ones the old second pass read (valid, not self-reserved, from the same filter cache), so the
   decision and the watch are the same; the blocked case is ACE's 40 plus at most MAX_WATCH re-tests, a free item ACE's
   reads alone.
]]

local MPGate = require 'lib.mp_gate'

local V1048 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1048'))
local _installed = false
local _c = { thinks = 0, armed = 0, watched = 0, capped = 0, releases = 0, retries = 0, picked = 0, dropped = 0, mp = 0, faults = 0, delivered = 0 }
V1048.counters = _c
V1048._cell_active = false
V1048.MAX_WATCH = 8

local CLASS = 'stonehearth.ai.actions.find_entity_type_in_storage_action'
local PIN = { 'monkey_patches/ace_find_entity_type_in_storage_action', 6, 61 }
local EVENT = 'stonehearth:lease_released_entity_provider'

local _body = nil   -- ACE's start_thinking, set at install

-- the per-search watch lives on the action instance (AI actions are never saved)
local function _drop(self)
   local w = rawget(self, '_aoc_v1048')
   if not w then return end
   self._aoc_v1048 = nil
   _c.dropped = _c.dropped + 1
   for _, t in pairs(w.traces) do pcall(function() t:destroy() end) end
   if w.loop then pcall(function() w.loop:destroy() end) end
end
V1048._drop = _drop

-- ACE's own lease answers during its scan (see the addendum): the record of the running body, and the method it wraps
local _rec = nil
local _rec_orig = nil
local _rec_own = nil   -- the instance's own field before the last think (nil: the method lives on the class)
local function _recorder(svc, item, owner, faction)
   local r = _rec_orig(svc, item, owner, faction)
   local t = _rec
   if t and rawequal(owner, t.entity) and faction == t.faction then
      if r then
         t.free = true
      elseif item and not t.seen[item] then
         t.seen[item] = true
         t.n = t.n + 1
         t.list[t.n] = item
      end
   end
   return r
end
V1048._recorder = _recorder

-- ACE's body with its lease answers recorded: true when an item was there to take, else the items only another
-- holder's lease kept out (id -> item) and their count.
local function _scan(self, ai, entity, args)
   local svc = stonehearth.ai
   local own = rawget(svc, 'can_acquire_ai_lease')
   if own == _recorder then own = _rec_own end   -- left by a body that raised: what was there before it
   _rec_own = own
   rawset(svc, 'can_acquire_ai_lease', nil)
   _rec_orig = own or svc.can_acquire_ai_lease
   local t = { entity = entity, faction = args.owner_player_id, free = false, seen = {}, list = {}, n = 0 }
   _rec = t
   rawset(svc, 'can_acquire_ai_lease', _recorder)
   _body(self, ai, entity, args)
   _rec = nil
   rawset(svc, 'can_acquire_ai_lease', own)
   if t.free then return true end
   local items, n = {}, 0
   for i = 1, t.n do
      local item = t.list[i]
      local ok, id = pcall(item.get_id, item)
      if ok and id ~= nil and items[id] == nil then items[id] = item; n = n + 1 end
   end
   return false, items, n
end

local _think

local function _retry(self, w)
   w.loop = nil
   if rawget(self, '_aoc_v1048') ~= w then return end
   _drop(self)
   if MPGate.latched() then _c.mp = _c.mp + 1; return end
   if not w.ai.CURRENT or not (w.args.storage and w.args.storage:is_valid()) then return end
   _c.retries = _c.retries + 1
   if _think(self, w.ai, w.entity, w.args) then
      _c.picked = _c.picked + 1
      if not V1048._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V1048 DELIVERED #1 a storage item search took an item the moment another citizen\'s lease on it was released') end)
      end
   end
end

local function _schedule(self, w)
   if w.loop then return end
   w.loop = radiant.on_game_loop_once('aoc v1048 storage item lease released', function()
      local ok = pcall(_retry, self, w)
      if not ok then _c.faults = _c.faults + 1; pcall(_drop, self) end
   end)
end

local function _arm(self, ai, entity, args, items)
   local w = { traces = {}, ai = ai, entity = entity, args = args }
   self._aoc_v1048 = w
   _c.armed = _c.armed + 1
   local n = 0
   for id, item in pairs(items) do
      if n >= V1048.MAX_WATCH then _c.capped = _c.capped + 1; break end
      n = n + 1
      _c.watched = _c.watched + 1
      w.traces[id] = radiant.events.listen(item, EVENT, function()
         if rawget(self, '_aoc_v1048') ~= w then return end
         _c.releases = _c.releases + 1
         _schedule(self, w)
      end)
   end
   -- a release between the scan and this registration
   for id, item in pairs(items) do
      if w.traces[id] and stonehearth.ai:can_acquire_ai_lease(item, entity, args.owner_player_id) then
         _schedule(self, w)
         break
      end
   end
end

-- ACE's body, then the watch when it found only leased items; true when an item was there to take
_think = function(self, ai, entity, args)
   local free, items, n = _scan(self, ai, entity, args)
   if free then return true end
   if n > 0 then
      local oka = pcall(_arm, self, ai, entity, args, items)
      if not oka then _c.faults = _c.faults + 1; pcall(_drop, self) end
   end
   return false
end

local function _is(fn, pin)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source):gsub('\\', '/'):find(pin[1], 1, true) ~= nil and d.linedefined == pin[2] and d.lastlinedefined == pin[3]
end

function V1048._install(C)
   assert(type(C) == 'table' and C.does == 'stonehearth:find_entity_type_in_storage', 'FindEntityTypeInStorage missing')
   assert(rawget(C, '_aoc_v1048') == nil, 'already patched')
   local start = C.start_thinking
   assert(_is(start, PIN), 'start_thinking is not ACE\'s body')
   local stop = C.stop_thinking
   _body = start
   C._aoc_v1048 = true
   C.start_thinking = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         pcall(_drop, self)
         return start(self, ai, entity, args)
      end
      pcall(_drop, self)
      _c.thinks = _c.thinks + 1
      _think(self, ai, entity, args)
   end
   C.stop_thinking = function(self, ...)
      pcall(_drop, self)
      if stop then return stop(self, ...) end
   end
end

function V1048.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1048_fix', true) == false then
      log:always('PATCH v1048_fix SKIPPED (kill switch mods.aoc.v1048_fix=false)')
      return
   end
   local ok, err = pcall(function() V1048._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1048', _c) end) end
   log:always('PATCH v1048_fix %s', ok and 'INSTALLED (a storage item search that found only leased items looks again when one is released; MP keeps stock)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1048
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9a2be15d
