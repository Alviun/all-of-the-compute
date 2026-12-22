--[[
   V-831 restock hold per item (gate v831_fix, kill switch false; SP only via lib.mp_gate). Alviun 2026-10-26: after 3
   failed errands the item waits 60 s, doubling with each further failure, at most 10 min, real time.

   ACE's RestockDirector requeues its failed items every FAILED_ITEM_REQUEUE_DELAY (10 game min, 5 with no errands),
   about 1.4 real s at speed 4. An item the native A* cannot reach within its cost bound, while ACE topology still calls
   it connected, is therefore taken by worker after worker: on Ottoman one copper ore was taken 35 times by 21 workers
   in 7 minutes and never hauled (CR-72).

   A failure counts against an errand's main item only when V-784's same-query memo (lib/path_memo.lua) holds an
   exhausted search of that errand's worker toward the item's pickup target; a solved search clears those records, and
   a worker interrupted by food, sleep or combat leaves none. Counted: give_up_on_errand (:191-198, the worker stopped
   thinking without starting) and mark_errand_failed (:200-204, e.g. the consider timeout) with the errand's executor.
   At the third counted failure the item is held for BASE_S real s, doubling per further counted failure, at most CAP_S,
   and a still-open errand for it is failed through the director's own mark_errand_failed (ACE moves the item to its
   failed list; nobody takes it again). While held and still on the grid cell it was counted at,
   _eval_item_for_restocking puts it in the caller's temp_failed table and returns nothing, the stock branch for an
   item no storage accepts, so ACE creates no errand for it. A moved or picked-up item drops its entry; an expired hold
   lets the next evaluation run stock (the count stays, so one more failure doubles the hold). Nothing is saved.
   Receipt: one bounded `V831 DELIVERED #1` the first time, outside a cell, a hold starts.

   V-833 (gate v833_fix, default off until its pair; Alviun 2026-10-26 "1 uttömning, för alla"; safe form after V-835):
   the hold starts once counted failures came from MIN_ORIGINS (2) different worker cells instead of at the third
   counted failure; the doubling (from the failure that started the hold) and the cap are V-831's. One worker failing
   again from the same cell, the far-away miner of CR-84, never starts a hold on its own. holds_near16/32 count holds
   whose target is that close to the town's landing location (the guard of the V-833 pair).

   V-835 (gate v835_fix, kill switch false; CR-84): a failure counts only when the memo holds an exhaustion of this
   worker from the cell it stands on toward the target at its cell, recorded within RECENT_S (the memo's cap plus 5 s,
   real time). V-831's first form counted any record of the pair from any position in the memo's ~2 min lifetime, and
   give_up_on_errand runs whenever a worker that considered the errand picks other work; Alviun's session held an apple
   basket 8 blocks from the town centre and items in crates. On the memo's game clock (the default since 0.92.0, V-840)
   the window is the memo cap plus ACE's 30 game s consider timeout.
]]

local MPGate = require 'lib.mp_gate'
local Memo = require 'lib.path_memo'
local RF = require 'lib.runtime_fault'

local V831 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v831'))
local _installed, _active = false, false
local _c = { counted = 0, uncounted = 0, holds = 0, failed_errands = 0, blocked_evals = 0, moved_clears = 0,
             entries = 0, faults = 0, delegated_mp = 0, delivered = 0, holds_near16 = 0, holds_near32 = 0, fast_evals = 0, area_off = 0,
             lean_evals = 0 }
V831.counters = _c
V831._cell_active = false
V831.THRESHOLD, V831.BASE_S, V831.CAP_S = 3, 60, 600
V831.MIN_ORIGINS = 1   -- V-833: distinct worker cells the counted failures must come from before a hold
V831.MAX_ENTRIES = 20000
V831.precise = false   -- V-835: count only this attempt's exhaustion from the worker's own cell
V831.RECENT_S = Memo.REAL.cap + 5
V831.area_hold = nil   -- V-870 (nil unless patches/v870_farhold installed it): (player_id, grid location) -> held far area
V831.area_any = nil    -- V-1143 (set with area_hold): () -> false when no far area can be held right now
V831.fast_eval = true  -- V-1143 (v1143_fix), read at install
V831.area_off = true   -- V-1143's area part off while V-870 holds no area (control bit v1143_area=false: the long way, as before)

local RD_FILE = 'stonehearth_ace/services/server/inventory/restock_director.lua'
-- item id -> { n = counted failures, pos = grid key, until_t = real s, t = last count, origins = worker grid keys,
-- k = distinct origins, n0 = n at the first hold }
local _items = {}
local _failing = false  -- set while this module fails an errand itself, so that failure is not counted again

local function _now() return radiant.get_realtime() end

local function _gkey(p)
   if p == nil then return 'nil' end
   return string.format('%d,%d,%d', math.floor(p.x + 0.5), math.floor(p.y + 0.5), math.floor(p.z + 0.5))
end

-- the entity a restock pickup paths to (as v784_admit): the item while in the world, else its container
local function _target(self, item)
   if radiant.entities.get_world_location(item) then return item end
   return self._inventory:container_for(item)
end

local function _drop(id)
   if _items[id] then _items[id] = nil; _c.entries = _c.entries - 1 end
end

function V831.hold_s(n)
   if n < V831.THRESHOLD then return 0 end
   return math.min(V831.CAP_S, V831.BASE_S * 2 ^ (n - V831.THRESHOLD))
end

-- books one counted failure of the item at grid key pos from the worker's grid key origin; returns the hold it starts
-- (0 below the threshold or before MIN_ORIGINS distinct origins)
function V831.count(item_id, pos, now, origin)
   local e = _items[item_id]
   if e and e.pos ~= pos then
      _drop(item_id)
      _c.moved_clears = _c.moved_clears + 1
      e = nil
   end
   if not e then
      if _c.entries >= V831.MAX_ENTRIES then return 0 end
      e = { n = 0, pos = pos, until_t = 0, origins = {}, k = 0 }
      _items[item_id] = e
      _c.entries = _c.entries + 1
   end
   e.n = e.n + 1
   e.t = now
   origin = origin or '?'
   if not e.origins[origin] then
      e.origins[origin] = true
      e.k = e.k + 1
   end
   if e.n < V831.THRESHOLD or e.k < V831.MIN_ORIGINS then return 0 end
   e.n0 = e.n0 or e.n
   local h = math.min(V831.CAP_S, V831.BASE_S * 2 ^ (e.n - e.n0))
   e.until_t = now + h
   return h
end

-- the guard of the V-833 pair: how close a newly held target lies to the town's landing location
local function _near_town(self, target)
   local town = stonehearth.town:get_town(self._player_id)
   local c = town and town:get_landing_location()
   local p = radiant.entities.get_world_grid_location(target)
   if not (c and p) then return end
   local dx, dz = p.x - c.x, p.z - c.z
   local d2 = dx * dx + dz * dz
   if d2 <= 16 * 16 then _c.holds_near16 = _c.holds_near16 + 1 end
   if d2 <= 32 * 32 then _c.holds_near32 = _c.holds_near32 + 1 end
end

-- real seconds the item at grid key pos is still held (0 when free); a moved item drops its entry
function V831.held(item_id, pos, now)
   local e = _items[item_id]
   if not e then return 0 end
   if e.pos ~= pos then
      _drop(item_id)
      _c.moved_clears = _c.moved_clears + 1
      return 0
   end
   local rem = e.until_t - now
   return rem > 0 and rem or 0
end

function V831.entry(item_id) return _items[item_id] end

function V831.sweep(now)
   for id, e in pairs(_items) do
      if now >= e.until_t and now - (e.t or 0) > 2 * V831.CAP_S then _drop(id) end
   end
end

function V831._reset() _items = {}; _c.entries = 0 end

local function _receipt(h)
   if V831._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V831 DELIVERED #1 a restock item whose path searches kept failing was held for %d real s instead of being offered to the next worker', math.floor(h))
   end)
end

-- counts a failure of errand_id's main item for worker when the memo holds that worker's exhaustion toward it; returns
-- the hold it starts (0 when not counted or below the threshold)
local function _count_failure(self, errand_id, worker, where)
   local hold = 0
   local ok, err = pcall(function()
      local errand = self._errands[errand_id]
      if not (errand and worker and worker:is_valid()) then return end
      local item = errand.main_item
      if not (item and item:is_valid()) then return end
      local target = _target(self, item)
      if not target then return end
      local exhausted
      if V831.precise then
         local key = Memo.key(worker:get_id(), radiant.entities.get_world_grid_location(worker), target:get_id(),
            radiant.entities.get_world_grid_location(target))
         exhausted = Memo.recent(key, Memo.now(), V831.RECENT_S)
      else
         exhausted = Memo.pair_stats(worker:get_id(), target:get_id()) ~= 0
      end
      if not exhausted then
         _c.uncounted = _c.uncounted + 1
         return
      end
      _c.counted = _c.counted + 1
      hold = V831.count(item:get_id(), _gkey(radiant.entities.get_world_grid_location(target)), _now(),
         _gkey(radiant.entities.get_world_grid_location(worker)))
      if hold > 0 then pcall(_near_town, self, target) end
   end)
   if not ok then
      _c.faults = _c.faults + 1
      RF.once('v831.' .. where, err)
      return 0
   end
   if hold > 0 then
      _c.holds = _c.holds + 1
      _receipt(hold)
   end
   return hold
end

-- V-1305 (gate v1305_fix, default on): the hold check of _eval_item_for_restocking below as a fixed function with
-- explicit arguments instead of a closure per evaluation; returns whether the item is held, the same reads and order
V831.lean = false
local function _eval_held(self, item, area)
   if not (item and item:is_valid()) then return false end
   local id = item:get_id()
   if not (_items[id] or area) then return false end
   -- the stock body returns before any storage work for these; leave them to it
   if self._failed_items[id] or self._reconsidering_items[id] or self._covered_items[id] then return false end
   local target = _target(self, item)
   local loc = target and radiant.entities.get_world_grid_location(target)
   local blocked = false
   if _items[id] then blocked = V831.held(id, _gkey(loc), _now()) > 0 end
   -- V-870: an item in a far area that far searches keep failing toward
   if not blocked and area and loc then blocked = area(self._player_id, loc) == true end
   return blocked
end

function V831._wrap(RD)
   local o_give, o_fail, o_eval = RD.give_up_on_errand, RD.mark_errand_failed, RD._eval_item_for_restocking
   RD._aoc_v831 = true

   RD.give_up_on_errand = function(self, entity, errand_id, ...)
      if not _active or MPGate.latched() then
         if _active then _c.delegated_mp = _c.delegated_mp + 1 end
         return o_give(self, entity, errand_id, ...)
      end
      local errand = self._errands[errand_id]
      local hold = 0
      if errand and errand.executor == entity then
         hold = _count_failure(self, errand_id, entity, 'give_up')
      end
      local r = o_give(self, entity, errand_id, ...)
      if hold > 0 and self._errands[errand_id] then
         -- stop offering the errand: ACE's own failure path moves the item to its failed list
         _failing = true
         local okf, ferr = pcall(o_fail, self, errand_id)
         _failing = false
         if okf then
            _c.failed_errands = _c.failed_errands + 1
         else
            _c.faults = _c.faults + 1
            RF.once('v831.fail_errand', ferr)
         end
      end
      return r
   end

   RD.mark_errand_failed = function(self, errand_id, ...)
      if not _active or _failing or MPGate.latched() then
         if _active and not _failing and MPGate.latched() then _c.delegated_mp = _c.delegated_mp + 1 end
         return o_fail(self, errand_id, ...)
      end
      local errand = self._errands[errand_id]
      if errand and errand.executor then
         _count_failure(self, errand_id, errand.executor, 'mark_failed')
      end
      return o_fail(self, errand_id, ...)
   end

   RD._eval_item_for_restocking = function(self, item, is_primary, temp_failed, ...)
      local area = V831.area_hold
      if not _active or (next(_items) == nil and area == nil) or MPGate.latched() then
         return o_eval(self, item, is_primary, temp_failed, ...)
      end
      -- V-1143 (v1143_fix): V-870's own pair of hooks says no area can be held (it knows the time its last hold runs
      -- to): with no item held either there is nothing to look up for this item; with items held only the item's own
      -- entry is looked up, the area part is off for this call (Codex G-1515: two entries kept every item on the long
      -- branch, 93 807 evaluations in 140 s with no area held in a 40-hearthling town)
      if V831.fast_eval and area ~= nil and rawequal(area, V831.area_pair) then
         local any = V831.area_any
         if any ~= nil then
            local okh, held = pcall(any)
            if okh and held == false then
               if next(_items) == nil then
                  _c.fast_evals = _c.fast_evals + 1
                  return o_eval(self, item, is_primary, temp_failed, ...)
               end
               if V831.area_off then
                  _c.area_off = _c.area_off + 1
                  area = nil
               end
            end
         end
      end
      local blocked, ok, err = false, nil, nil
      if V831.lean then
         _c.lean_evals = _c.lean_evals + 1
         ok, err = pcall(_eval_held, self, item, area)
         if ok then blocked, err = err, nil end
      else
         ok, err = pcall(function()
            if not (item and item:is_valid()) then return end
            local id = item:get_id()
            if not (_items[id] or area) then return end
            -- the stock body returns before any storage work for these; leave them to it
            if self._failed_items[id] or self._reconsidering_items[id] or self._covered_items[id] then return end
            local target = _target(self, item)
            local loc = target and radiant.entities.get_world_grid_location(target)
            if _items[id] then blocked = V831.held(id, _gkey(loc), _now()) > 0 end
            -- V-870: an item in a far area that far searches keep failing toward
            if not blocked and area and loc then blocked = area(self._player_id, loc) == true end
         end)
      end
      if not ok then
         _c.faults = _c.faults + 1
         RF.once('v831.eval', err)
         blocked = false
      end
      if blocked and type(temp_failed) == 'table' then
         _c.blocked_evals = _c.blocked_evals + 1
         temp_failed[item:get_id()] = item
         return nil
      end
      return o_eval(self, item, is_primary, temp_failed, ...)
   end
end

-- 'ace' for the stock body at its span, the AOC file name for a known wrapper, nil otherwise
local function _owner(fn, span, aoc)
   if type(fn) ~= 'function' then return nil end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/'):lower()
   if src:find(RD_FILE, 1, true) then
      return ((d.linedefined == span[1] and d.lastlinedefined == span[2]) or (d.linedefined == span[3] and d.lastlinedefined == span[4])) and 'ace' or nil
   end
   for i = 1, #aoc do
      if src:find('/patches/' .. aoc[i], 1, true) then return aoc[i] end
   end
   return nil
end
V831._owner = _owner

local function _install()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector missing')
   assert(rawget(RD, '_aoc_v831') == nil, 'already patched')
   V831.give_owner = _owner(RD.give_up_on_errand, { 191, 198, 201, 208 }, { 'astar_census.lua', 'v778_errand_trace.lua' })
   assert(V831.give_owner, 'give_up_on_errand has an unknown owner')
   V831.fail_owner = _owner(RD.mark_errand_failed, { 200, 204, 210, 214 }, {})
   assert(V831.fail_owner, 'mark_errand_failed has an unknown owner')
   V831.eval_owner = _owner(RD._eval_item_for_restocking, { 706, 750, 723, 767 }, { 'v206_restock.lua', 'k043_census.lua', 'v165_profile.lua', 'v1546_restockfull.lua' })
   assert(V831.eval_owner, '_eval_item_for_restocking has an unknown owner')
   assert(type(Memo.pair_stats) == 'function', 'path memo missing')
   assert(type(radiant.get_realtime) == 'function' and type(radiant.set_realtime_interval) == 'function', 'realtime clock missing')
   V831._wrap(RD)
   V831._sweeper = radiant.set_realtime_interval('v831 restock hold sweep', 60000, function()
      pcall(function() V831.sweep(_now()) end)
   end)
end

function V831.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v831_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v831_fix SKIPPED (ACE not present)')
      return
   end
   if radiant.util.get_config('v831_fix', true) == false then
      log:always('PATCH v831_fix SKIPPED (kill switch mods.aoc.v831_fix=false)')
      log:always('PATCH v833_fix SKIPPED (v831_fix is off: no restock hold to start earlier)')
      log:always('PATCH v835_fix SKIPPED (v831_fix is off: no restock failures to count)')
      return
   end
   local v833 = radiant.util.get_config('v833_fix', false) == true
   V831.THRESHOLD = v833 and 2 or 3
   V831.MIN_ORIGINS = v833 and 2 or 1
   local v835 = radiant.util.get_config('v835_fix', true) ~= false
   -- the window is on the memo's own clock: its cap plus 5 real s, or plus ACE's 30 game s consider timeout
   V831.precise = v835
   V831.RECENT_S = Memo.CAP_S + (Memo.real_time() and 5 or 30)
   local ok, err = pcall(_install)
   if ok then _active = true end
   log:always('PATCH v831_fix %s', ok and string.format('INSTALLED (restock item hold: after %d failed errand%s %d s doubling to %d s, real time; owners %s/%s/%s; MP delegates to stock)',
         V831.THRESHOLD, V831.THRESHOLD == 1 and '' or 's', V831.BASE_S, V831.CAP_S, tostring(V831.give_owner), tostring(V831.fail_owner), tostring(V831.eval_owner))
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then
      log:always('PATCH v833_fix SKIPPED (v831_fix did not install)')
      log:always('PATCH v835_fix SKIPPED (v831_fix did not install)')
   else
      if v833 then
         log:always('PATCH v833_fix INSTALLED (restock hold starts once counted failures came from two different worker cells; V-831 doubling and cap)')
      else
         log:always('PATCH v833_fix SKIPPED (default off: the hold starts at the third counted failure)')
      end
      if V831.precise then
         log:always('PATCH v835_fix INSTALLED (a failure counts only for an exhaustion from the worker\'s own cell within %d %s s)',
            V831.RECENT_S, Memo.real_time() and 'real' or 'game')
      else
         log:always('PATCH v835_fix SKIPPED (kill switch mods.aoc.v835_fix=false: any recent record of the pair counts)')
      end
   end
   if ok then
      pcall(function() require('lib.perf_counters').register('v831', _c) end)
      V831.fast_eval = radiant.util.get_config('v1143_fix', true) ~= false
      V831.area_off = radiant.util.get_config('v1143_area', true) ~= false
      log:always('PATCH v1143_fix %s', V831.fast_eval
         and 'INSTALLED (inside v831: a restock item is handed straight to the game\'s own evaluation while no item is held and no far area can be)'
         or 'SKIPPED (kill switch mods.aoc.v1143_fix=false: every evaluated item is looked up)')
      V831.lean = radiant.util.get_config('v1305_fix', true) ~= false
      log:always('PATCH v1305_hold %s', V831.lean
         and 'INSTALLED (inside v831: the restock hold check runs as a fixed function, no closure per evaluation)'
         or 'SKIPPED (kill switch mods.aoc.v1305_fix=false)')
      -- in both legs of a test pair: how many evaluations went straight to the game's own
      if radiant.util.get_config('benchmark', false) == true then
         radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
            pcall(function()
               log:always('V1143 SUMMARY fast_evals=%d blocked_evals=%d entries=%d faults=%d', _c.fast_evals, _c.blocked_evals, _c.entries, _c.faults)
            end)
         end)
      end
   end
end

V831._set_active = function(on) _active = on == true end

return V831
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 05ff8c8e
