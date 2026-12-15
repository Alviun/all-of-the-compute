--[[
   V-1108 Builders keep a building fixture they still have a place for, and are not offered one whose places are all
   being served (gate v1108_fix, default on since its build-world legs of 2026-11-13; kill switch
   mods.aoc.v1108_fix=false; server, MPGate first; ACE only).

   ACE's build_item_type_on_structure (build_item_type_on_structure.lua:245-270) finds an item of a requested type, picks
   it up, walks to a ghost of that type and places it. A run that stops after the pickup (21-35 of 137-146 runs a
   build-world leg) leaves the fixture in the builder's hands: its type cursor (:117-135) moves on to the next entry, no
   other entry can use what it carries, and it either falls into idle, where stock's DropCarryingWhenIdle puts the
   fixture on the ground at once, or drops it to pick up the next entry's item. A hauler carries it back to storage and
   it is fetched again. The cursor also offers entries whose ghosts are all leased by running builders (the ghost is
   leased when a run starts, reserve_entity.lua), and each such offer holds the builder until ACE's 5 s realtime
   failsafe (:159-164).
   Build world (ace_asc_t1_a, 15 builders), three legs without and two with the rule: needed fixtures put down 26, 45,
   46 against 4, 6; pickups 112, 119, 120 against 105, 110; timed-out offers 63, 50, 84 against 9, 10; 0 error blocks.

   Rule, three parts on the action's own bodies:
   1. A claim per builder: set when the action starts (the entry it was offered), dropped when it stops, unless the
      builder still carries a fixture of that entry; then the claim stays as "held" for at most KEEP_S game seconds.
   2. _try_next_entry (pass-through, only the type cursor is moved before ACE's body runs): an entry whose waiting
      ghosts are all claimed by other builders is passed over, and a builder that carries a fixture of an entry with a
      ghost left is offered that entry first.
   3. The idle drop is held (V-839's seam on stock's DropCarryingWhenIdle, V839.add_hold) while the builder carries its
      held fixture and the entry still has a ghost left for it. Work that needs the hands still drops it as stock does.
   The ghost count is the town's own ledger (ace_town.lua:1118-1129), which V-449 keeps exact; without V-449 the counts
   only grow, no entry is ever passed over and the rule is stock. Requests, leases, ghosts and placement are ACE's.
   MP, an unknown shape of any of the three bodies, or a fault in the rule: ACE unchanged.
]]

local MPGate = require 'lib.mp_gate'

local V1108 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1108'))
local _installed = false
local _active = false
local _c = { steers = 0, carried_first = 0, carried_again = 0, skipped = 0, claims = 0, claims_kept = 0, claims_expired = 0, held = 0,
             hold_ended = 0, hold_no_place = 0, mp = 0, faults = 0, delivered = 0 }
V1108.counters = _c
V1108._cell_active = false
V1108.KEEP_S = 3600      -- a held fixture: at most one game hour
V1108.MAX_AGE_S = 7200   -- any claim: at most two game hours (a stop that never came)
V1108.MAX_SKIP = 64
V1108.MAX_RESTARTS = 3   -- started runs that may get the carried fixture first again without a change of state
local FILE = 'stonehearth_ace/ai/actions/build_item_type_on_structure'
local SPANS = { start = { 239, 242, 237, 240 }, stop = { 222, 237, 220, 235 } }   -- 3/4: ACE 0.9.6.23b, same text

local _claim = {}   -- builder id -> { key, at, running, entity, held_at, item_id }
V1108._claim = _claim

local function _now()
   local ok, t = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return ok and type(t) == 'number' and t or 0
end
V1108._now = _now

-- the town's list of requested building fixture types (the table ACE's body reads, :118-120)
function V1108._list(entity)
   local town = stonehearth.town:get_town(radiant.entities.get_work_player_id(entity))
   return town and town:get_requested_build_placement_tasks() or {}
end

-- ACE's own match of an item against an entry (_is_placeable_iconic, :13-44: uri or alternate, then quality)
function V1108._matches(entry, item)
   local uri = item:get_uri()
   if entry.iconic_uri ~= uri then
      if entry.require_exact then return false end
      local alt = radiant.entities.get_alternate_uris(entry.iconic_uri)
      if not (alt and alt[uri]) then return false end
   end
   if entry.quality ~= nil and entry.quality ~= -1 then
      local form = item:get_component('stonehearth:iconic_form')
      local root = form and form:get_root_entity() or item
      if radiant.entities.get_item_quality(root) ~= entry.quality then return false end
   end
   return true
end

function V1108._entry_for(list, item)
   for k, e in pairs(list) do
      if V1108._matches(e, item) then return k end
   end
   return nil
end

local function _claim_live(c, now)
   if now - c.at > V1108.MAX_AGE_S then return false end
   if not (c.entity and c.entity:is_valid()) then return false end
   if c.running then return true end
   local carried = radiant.entities.get_carrying(c.entity)
   return carried ~= nil and carried:is_valid() and carried:get_id() == c.item_id and now - c.held_at <= V1108.KEEP_S
end

-- other builders of the same town (G-1332: entry keys repeat between towns in multiplayer) that run for this entry or
-- hold a fixture for it
function V1108._claims(key, me, now, pid)
   local n = 0
   for id, c in pairs(_claim) do
      if id ~= me and c.key == key and c.pid == pid then
         if _claim_live(c, now) then
            n = n + 1
         else
            _claim[id] = nil
            _c.claims_expired = _c.claims_expired + 1
         end
      end
   end
   return n
end

-- waiting ghosts of the entry that no other builder of the town has claimed
function V1108._room(entry, key, me, now, pid)
   return (type(entry.count) == 'number' and entry.count or 0) - V1108._claims(key, me, now, pid)
end

-- G-1332: a carried fixture is offered first once per (item, entry, waiting ghosts); a run that did not place it (ACE
-- rejected the item or the placement failed) leaves the same state, and ACE's cursor then moves on as stock does
local _offered = {}   -- builder id -> { item, key, count }
V1108._offered = _offered

-- moves only the action's type cursor; ACE's body then takes the entry after it (next(list, cursor), :123-124)
function V1108._steer(self, entity)
   local list = V1108._list(entity)
   if next(list) == nil then return end
   _c.steers = _c.steers + 1
   local me, now = entity:get_id(), _now()
   local pid = radiant.entities.get_work_player_id(entity)
   local carried = radiant.entities.get_carrying(entity)
   if not (carried and carried:is_valid()) then
      _offered[me] = nil
   else
      local ck = V1108._entry_for(list, carried)
      local o = _offered[me]
      local item, count = carried:get_id(), ck ~= nil and list[ck].count or nil
      local same = o ~= nil and o.item == item and o.key == ck and o.count == count
      -- a run that started on the offer and was interrupted (a meal, sleep) earns it once more, at most MAX_RESTARTS
      -- times for the same state; an offer that never started (ACE turned it down) does not
      local again = same and not o.allow
      if again then _c.carried_again = _c.carried_again + 1 end
      if ck ~= nil and not again and V1108._room(list[ck], ck, me, now, pid) >= 1 then
         if same then
            o.allow = false
         else
            _offered[me] = { item = item, key = ck, count = count, restarts = 0, allow = false }
         end
         local prev = nil
         for k in pairs(list) do
            if k == ck then break end
            prev = k
         end
         self._item_type_cursor = prev
         _c.carried_first = _c.carried_first + 1
         return
      end
   end
   local cur = self._item_type_cursor
   if cur ~= nil and list[cur] == nil then cur = nil end
   local k, e = next(list, cur)
   local n = 0
   while k ~= nil and n < V1108.MAX_SKIP and V1108._room(e, k, me, now, pid) < 1 do
      cur, n = k, n + 1
      k, e = next(list, cur)
   end
   if n > 0 then
      _c.skipped = _c.skipped + n
      self._item_type_cursor = cur
   end
end

function V1108._wrap_try(old)
   return function(self, ai, entity, ...)
      if not _active or MPGate.latched() then
         if MPGate.latched() then _c.mp = _c.mp + 1 end
         return old(self, ai, entity, ...)
      end
      local before = self._item_type_cursor
      local ok = pcall(V1108._steer, self, entity)
      if not ok then
         _c.faults = _c.faults + 1
         self._item_type_cursor = before
      end
      return old(self, ai, entity, ...)
   end
end

function V1108._wrap_start(old)
   return function(self, ai, entity, ...)
      if _active and not MPGate.latched() then
         local ok = pcall(function()
            local key = self._item_type_cursor
            local o = _offered[entity:get_id()]
            if o and o.key == key and o.restarts < V1108.MAX_RESTARTS then
               o.restarts = o.restarts + 1
               o.allow = true
            end
            if key ~= nil then
               _claim[entity:get_id()] = { key = key, at = _now(), running = true, entity = entity,
                                           pid = radiant.entities.get_work_player_id(entity) }
               _c.claims = _c.claims + 1
            end
         end)
         if not ok then _c.faults = _c.faults + 1 end
      end
      return old(self, ai, entity, ...)
   end
end

function V1108._wrap_stop(old)
   return function(self, ai, entity, ...)
      if _active then
         local ok = pcall(function()
            local id = entity:get_id()
            local c = _claim[id]
            if not (c and c.running) then return end
            local carried = radiant.entities.get_carrying(entity)
            local e = (not MPGate.latched()) and V1108._list(entity)[c.key] or nil
            if e and carried and carried:is_valid() and V1108._matches(e, carried) then
               c.running, c.held_at, c.item_id = false, _now(), carried:get_id()
               _c.claims_kept = _c.claims_kept + 1
            else
               _claim[id] = nil
            end
         end)
         if not ok then
            _c.faults = _c.faults + 1
            pcall(function() _claim[entity:get_id()] = nil end)
         end
      end
      return old(self, ai, entity, ...)
   end
end

local function _receipt()
   if V1108._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1108 DELIVERED #1 a builder kept a building fixture it still had a place for') end)
end

-- V-839's hold predicate: true keeps what the builder carries through stock's idle drop
function V1108._hold(entity)
   if not _active or MPGate.latched() then return false end
   local id = entity:get_id()
   local c = _claim[id]
   if not c or c.running then return false end
   local now = _now()
   local carried = radiant.entities.get_carrying(entity)
   if not (carried and carried:is_valid() and carried:get_id() == c.item_id) or now - c.held_at > V1108.KEEP_S
      or now - c.at > V1108.MAX_AGE_S then
      _claim[id] = nil
      _c.hold_ended = _c.hold_ended + 1
      return false
   end
   local e = V1108._list(entity)[c.key]
   if not e or V1108._room(e, c.key, id, now, c.pid) < 1 then
      _claim[id] = nil
      _c.hold_no_place = _c.hold_no_place + 1
      return false
   end
   _c.held = _c.held + 1
   _receipt()
   return true
end

local function _span_ok(fn, span)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if src:find(FILE, 1, true) and ((d.linedefined == span[1] and d.lastlinedefined == span[2]) or (d.linedefined == span[3] and d.lastlinedefined == span[4])) then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

-- the bodies under _try_next_entry this rule may sit on: ACE's, V-450's post-call wrapper, V-933's timer pass-through
local function _try_shape(A, fn)
   local V933 = require 'patches.v933_shortfailsafe'
   local shape = V933._shape(A, fn)
   if shape then return shape end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if rawget(A, '_aoc_v933') == true and src:find('patches/v933_shortfailsafe', 1, true) and d.linedefined == 47 and d.lastlinedefined == 65 then
      return 'v933'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.build_item_type_on_structure')
   local A = type(factory) == 'table' and (factory._base_action or factory)
   assert(type(A) == 'table', 'BuildItemTypeOnStructure missing')
   assert(rawget(A, '_aoc_v1108') == nil, 'already patched')
   local old_try, old_start, old_stop = A._try_next_entry, A.start, A.stop
   assert(type(old_try) == 'function' and type(old_start) == 'function' and type(old_stop) == 'function', 'action bodies missing')
   local shape, where = _try_shape(A, old_try)
   assert(shape, '_try_next_entry is not ACE, V-450 or V-933 over ACE: ' .. tostring(where))
   for name, fn in pairs({ start = old_start, stop = old_stop }) do
      local ok, at = _span_ok(fn, SPANS[name])
      assert(ok, name .. ' is not the ACE body: ' .. tostring(at))
   end
   local V839 = require 'patches.v839_combatdrop'
   assert(type(V839) == 'table' and type(V839.add_hold) == 'function' and V839.is_active(),
      'needs v839_fix (V-839 owns the idle drop seam the hold uses)')
   V1108.over = shape
   V839.add_hold('v1108', function(entity)
      local ok, keep = pcall(V1108._hold, entity)
      if not ok then _c.faults = _c.faults + 1 end
      return ok and keep == true
   end)
   rawset(A, '_aoc_v1108', true)
   rawset(A, '_try_next_entry', V1108._wrap_try(old_try))
   rawset(A, 'start', V1108._wrap_start(old_start))
   rawset(A, 'stop', V1108._wrap_stop(old_stop))
end

function V1108.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1108_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1108_fix', true) == false then
      log:always('PATCH v1108_fix SKIPPED (kill switch mods.aoc.v1108_fix=false)')
      return
   end
   if MPGate.latched() then
      log:always('PATCH v1108_fix SKIPPED (multiplayer session: ACE placement)')
      return
   end
   local ok, err = pcall(_install)
   if ok then
      _active = true
      pcall(function() require('lib.perf_counters').register('v1108', _c) end)
      pcall(function() MPGate.subscribe('v1108', function() for id in pairs(_claim) do _claim[id] = nil end end) end)
   end
   log:always('PATCH v1108_fix %s', ok and ('INSTALLED (a builder keeps a building fixture it still has a place for and is not offered one whose places are all being served; over ' .. tostring(V1108.over) .. '; MP keeps ACE)')
      or ('SKIPPED err=' .. tostring(err)))
end

V1108._set_active = function(on) _active = on == true end

return V1108
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 72780c6a
