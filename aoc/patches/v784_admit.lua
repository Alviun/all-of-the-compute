--[[
   V-784 worker-bound restock admission (default ON since 0.88.0 after its A/B/B/A pairs and correctness cells; kill switch
   mods.aoc.v784_admit=false; SP only via lib.mp_gate).

   Cause (A* census, Ottoman, peaceful, cells_fix_20261020_193435 / _200520 / _203546): two thirds of all native A*
   steps are restock pickups that the engine's A* gives up on -- items topology-connected, supported, standable, on a
   plateau ~300 blocks away and 20 blocks up. The native search stops with work left (live samples: 8438 of 8444 had
   open nodes "still work to do!"); raising max_steps changes nothing, so it is the native cost bound
   max(1024, 20 x estimate) (stonehearthd a_star_path_finder: "max cost to destination exceeded ... marking search as
   exhausted"), which Lua cannot raise. ACE's RestockDirector:take_errand_to_consider (:141-189) admits an errand per
   worker through _are_reachable(main_item, worker) (:153), a topology test that says yes, so every worker takes the
   same errand, exhausts, gives it back (give_up_on_errand :191-198) and takes it again.

   Fix. A worker that just failed to reach an errand's item is not handed that errand again while nothing changed:
     record  a pass-through wrapper on the live AStarSearch terminals (stock astar_search.lua or AOC's V-187 form)
             books an exhaustion (_on_exhausted, never a stop, abort or consider timeout) for every destination of the
             exhausted search, per worker and destination entity, with the destination's grid position and the search's
             start; a search shared by several destinations books them all (stock reports the exhaustion to each); a
             solved search clears that worker's entry for the destination
     admit   the live RestockDirector._are_reachable (AOC's V-206 form or ACE :1199-1225) answers false for exactly
             (this worker, this destination) while the entry is under TTL_S game seconds old, the destination is at
             the same grid position and the worker stands within NEAR blocks of the failed start (also in height); every other call --
             a storage argument, another worker, a moved item or worker, an interaction-proxy item, MP -- runs the
             original
   No other worker, no storage test and no item state is touched; the errand stays available. An entry expires on its
   own (TTL_S), so a missed change can never block for longer.
   Receipt: one bounded `V784 DELIVERED #1` the first time, outside a cell, a worker is spared a failed errand.

   V-1144 (gate v1144_fix, kill switch false): the recorder books only failures. _on_exhausted is not only the end of a
   search that ran out: the engine also calls it from inside the removal of a search's last destination (stock
   remove_destination :78, one line before the destination leaves _destinations at :79), which is how every solved or
   stopped search ends. The recorder found the destination still there and booked it, after a solve even right after
   _on_solved had cleared the entry: in a 23-citizen village 7386 "misses" were booked for 275 real ones in two
   minutes, and the worker was refused the errand it had just found a path to. A failure is an exhaustion somebody
   still listens for (the destination's exhausted_cbs is not empty; a stop takes its callback out first, :72-75) of a
   search that has not solved toward the destination since it was last asked for (V-1136's definition in v784).
]]

local MPGate = require 'lib.mp_gate'
local Memo = require 'lib.path_memo'

local VA = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v784admit'))
local _installed = false
local _active = false
local _c = { records = 0, clears = 0, checks = 0, skipped = 0, expired = 0, moved_item = 0, moved_worker = 0, proxy = 0,
             delegated_mp = 0, faults = 0, delivered = 0, entries = 0, memo_blocked = 0, fast = 0,
             callbacks = 0, echo = 0, after_solve = 0, not_booked = 0, lean = 0 }
VA.counters = _c
VA._cell_active = false
VA._failures_only = false   -- V-1144 (v1144_fix)
-- V-822 (v822_fix): also refuse while V-784's same-query memo (lib/path_memo.lua) would make this worker's pickup
-- search from where it stands wait; the memo outlives TTL_S (up to CAP_S), and an admitted errand would then sit in
-- that wait instead of the worker taking other work (G-1193). Lookup only: nothing is recorded or extended here.
VA._memo_gate = false

VA.TTL_S = 300      -- game seconds
VA.NEAR = 16        -- blocks (horizontal) from the failed search's start

local _fail = {}    -- worker id -> { [destination id] = { pos = 'x,y,z', from = Point3, t = game s } }

local function _key(p)
   if p == nil then return 'nil' end
   return string.format('%d,%d,%d', math.floor(p.x + 0.5), math.floor(p.y + 0.5), math.floor(p.z + 0.5))
end

local function _now()
   return stonehearth.calendar:get_elapsed_time()
end

function VA.record(worker_id, dst_id, dst_pos, from, now)
   local w = _fail[worker_id]
   if not w then w = {}; _fail[worker_id] = w end
   if not w[dst_id] then _c.entries = _c.entries + 1 end
   w[dst_id] = { pos = _key(dst_pos), from = from, t = now }
   _c.records = _c.records + 1
end

-- a worker's last entry leaves with its table: an empty table would keep the worker off V-1142's fast path (which asks
-- for no table) until the 60 s sweep (Codex G-1409)
local function _drop(worker_id, w, dst_id)
   w[dst_id] = nil
   _c.entries = _c.entries - 1
   if next(w) == nil then _fail[worker_id] = nil end
end

function VA.clear(worker_id, dst_id)
   local w = _fail[worker_id]
   if w and w[dst_id] then
      _drop(worker_id, w, dst_id)
      _c.clears = _c.clears + 1
   end
end

-- true when (worker, destination) failed recently from near here and the destination has not moved
function VA.blocked(worker_id, dst_id, dst_pos, worker_pos, now)
   local w = _fail[worker_id]
   local e = w and w[dst_id]
   if not e then return false end
   if now - e.t > VA.TTL_S then
      _drop(worker_id, w, dst_id); _c.expired = _c.expired + 1
      return false
   end
   if e.pos ~= _key(dst_pos) then
      _drop(worker_id, w, dst_id); _c.moved_item = _c.moved_item + 1
      return false
   end
   if worker_pos == nil or e.from == nil then return false end
   local dx, dz = worker_pos.x - e.from.x, worker_pos.z - e.from.z
   if dx * dx + dz * dz > VA.NEAR * VA.NEAR or math.abs(worker_pos.y - e.from.y) > VA.NEAR then
      _c.moved_worker = _c.moved_worker + 1
      return false
   end
   return true
end

function VA.sweep(now)
   for wid, w in pairs(_fail) do
      for did, e in pairs(w) do
         if now - e.t > VA.TTL_S then w[did] = nil; _c.entries = _c.entries - 1 end
      end
      if next(w) == nil then _fail[wid] = nil end
   end
end

function VA._reset() _fail = {}; _c.entries = 0 end

local function _book_skip()
   _c.skipped = _c.skipped + 1
   if VA._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V784 DELIVERED #1 a worker that had just failed to reach a restock item was not handed the same errand again')
   end)
end

-- a worker has an AI component (and usually a backpack, which is a storage component too); an errand's storage --
-- the other argument _are_reachable is called with (:730, :963) -- never has one
local function _is_executor(e)
   return e ~= nil and e:get_component('stonehearth:ai') ~= nil
end

-- the entity a restock pickup paths to: the item when it is in the world, else its container
local function _pickup_target(self, item)
   if radiant.entities.get_world_location(item) then return item end
   return self._inventory:container_for(item)
end

-- V-1305 (gate v1305_fix, default on): the guarded steps below run as fixed functions with explicit arguments instead
-- of a closure made on every call; the same reads, writes, counters and error handling.
VA.lean = false
local _lean_seen = false
local function _lean_receipt()
   if _lean_seen or VA._cell_active then return end
   _lean_seen = true
   pcall(log.always, log, 'V1305 DELIVERED #1 a path search recorded its destination without a new closure')
end

local function _forget_solved(self, dst)
   local s = rawget(self, '_aoc_v784a_solved')
   if s then s[dst:get_id()] = nil end
end

local function _note_dst(self, dst)
   local info = self._destinations[dst:get_id()]
   if info then info._aoc_v784a_dst = dst end
end

local function _book_exhausted(self)
   -- the clock and the worker are read only for a booking (Codex G-1408: most ends book nothing)
   local now, wid
   local done = rawget(self, '_aoc_v784a_solved')
   for id, info in pairs(self._destinations) do
      local dst = info._aoc_v784a_dst
      if dst and dst:is_valid() then
         local heard = type(info.exhausted_cbs) == 'table' and next(info.exhausted_cbs) ~= nil
         local failed = heard and not (done and done[id])
         _c.callbacks = _c.callbacks + 1
         if not heard then _c.echo = _c.echo + 1
         elseif not failed then _c.after_solve = _c.after_solve + 1 end
         if failed or not VA._failures_only then
            if wid == nil then now, wid = _now(), self._entity:get_id() end
            VA.record(wid, id, radiant.entities.get_world_grid_location(dst), self._start_location, now)
         else
            _c.not_booked = _c.not_booked + 1
         end
      end
   end
end

local function _book_solved(self, path)
   local id = path:get_destination():get_id()
   local done = rawget(self, '_aoc_v784a_solved')
   if done == nil then done = {}; rawset(self, '_aoc_v784a_solved', done) end
   done[id] = true
   VA.clear(self._entity:get_id(), id)
end

function VA._wrap_recorder(AS)
   local o_add, o_solved, o_ex = AS.add_destination, AS._on_solved, AS._on_exhausted
   AS._aoc_v784_admit = true
   AS.add_destination = function(self, dst, solved_cb, exhausted_cb)
      if VA.lean and _active and not MPGate.latched() then
         _c.lean = _c.lean + 1
         pcall(_forget_solved, self, dst)
         local r = o_add(self, dst, solved_cb, exhausted_cb)
         if _active and not MPGate.latched() then
            pcall(_note_dst, self, dst)
            _lean_receipt()
         end
         return r
      end
      if _active and not MPGate.latched() then
         -- V-1144: the destination is asked for (again); an earlier solve toward it no longer speaks for this query
         pcall(function()
            local s = rawget(self, '_aoc_v784a_solved')
            if s then s[dst:get_id()] = nil end
         end)
      end
      local r = o_add(self, dst, solved_cb, exhausted_cb)
      if _active and not MPGate.latched() then
         pcall(function()
            local info = self._destinations[dst:get_id()]
            if info then info._aoc_v784a_dst = dst end
         end)
      end
      return r
   end
   AS._on_exhausted = function(self, ...)
      if VA.lean and _active and not MPGate.latched() then
         if not pcall(_book_exhausted, self) then _c.faults = _c.faults + 1 end
         return o_ex(self, ...)
      end
      if _active and not MPGate.latched() then
         local ok = pcall(function()
            local now, wid
            local done = rawget(self, '_aoc_v784a_solved')
            for id, info in pairs(self._destinations) do
               local dst = info._aoc_v784a_dst
               if dst and dst:is_valid() then
                  -- V-1144: a failure is an exhaustion somebody still listens for, of a search that has not solved
                  -- toward this destination; the callback that ends a solved or stopped search is neither
                  local heard = type(info.exhausted_cbs) == 'table' and next(info.exhausted_cbs) ~= nil
                  local failed = heard and not (done and done[id])
                  _c.callbacks = _c.callbacks + 1
                  if not heard then _c.echo = _c.echo + 1
                  elseif not failed then _c.after_solve = _c.after_solve + 1 end
                  if failed or not VA._failures_only then
                     if wid == nil then now, wid = _now(), self._entity:get_id() end
                     VA.record(wid, id, radiant.entities.get_world_grid_location(dst), self._start_location, now)
                  else
                     _c.not_booked = _c.not_booked + 1
                  end
               end
            end
         end)
         if not ok then _c.faults = _c.faults + 1 end
      end
      return o_ex(self, ...)
   end
   AS._on_solved = function(self, path, ...)
      if VA.lean and _active and not MPGate.latched() then
         if not pcall(_book_solved, self, path) then _c.faults = _c.faults + 1 end
         return o_solved(self, path, ...)
      end
      if _active and not MPGate.latched() then
         local ok = pcall(function()
            local id = path:get_destination():get_id()
            -- V-1144: this search has solved toward the destination (until it is asked for again)
            local done = rawget(self, '_aoc_v784a_solved')
            if done == nil then done = {}; rawset(self, '_aoc_v784a_solved', done) end
            done[id] = true
            VA.clear(self._entity:get_id(), id)
         end)
         if not ok then _c.faults = _c.faults + 1 end
      end
      return o_solved(self, path, ...)
   end
end

-- V-1142: no closure for the id read
local function _id_of(e) return e:get_id() end

-- V-1305: the admission check of _are_reachable below as a fixed function; returns whether the errand is blocked
local function _admit_blocked(self, item, storage_or_executor)
   if not _is_executor(storage_or_executor) or not item:is_valid() then return false end
   _c.checks = _c.checks + 1
   local efc = item:get_component('stonehearth:entity_forms')
   if efc and efc:get_interaction_proxy() then _c.proxy = _c.proxy + 1; return false end
   local target = _pickup_target(self, item)
   if not target then return false end
   local wid, tid, now = storage_or_executor:get_id(), target:get_id(), _now()
   local tpos, wpos = radiant.entities.get_world_grid_location(target), radiant.entities.get_world_grid_location(storage_or_executor)
   local hit = VA.blocked(wid, tid, tpos, wpos, now)
   if not hit and VA._memo_gate and Memo.wait_s(Memo.key(wid, wpos, tid, tpos), Memo.now()) > 0 then
      hit = true
      _c.memo_blocked = _c.memo_blocked + 1
   end
   return hit
end

function VA._wrap_admission(RD)
   local o_reach = RD._are_reachable
   RD._aoc_v784_admit = true
   RD._are_reachable = function(self, item, storage_or_executor)
      if not _active then
         return o_reach(self, item, storage_or_executor)
      end
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return o_reach(self, item, storage_or_executor)
      end
      -- V-1142 (v1142_fix): nothing is on record for this worker, here or in the path memo: the answer below would
      -- be "not blocked" after reading both places, the item's forms and a memo key. A storage argument has no record
      -- either and goes the same way.
      if Memo.fast then
         local okf, wid = pcall(_id_of, storage_or_executor)
         if okf and wid ~= nil and _fail[wid] == nil and (not VA._memo_gate or Memo.none_for(wid)) then
            _c.fast = _c.fast + 1
            return o_reach(self, item, storage_or_executor)
         end
      end
      if VA.lean then
         _c.lean = _c.lean + 1
         local okb, blocked = pcall(_admit_blocked, self, item, storage_or_executor)
         if okb and blocked then
            _book_skip()
            return false
         end
         if not okb then _c.faults = _c.faults + 1 end
         return o_reach(self, item, storage_or_executor)
      end
      local hit = false
      local ok = pcall(function()
         if not _is_executor(storage_or_executor) or not item:is_valid() then return end
         _c.checks = _c.checks + 1
         local efc = item:get_component('stonehearth:entity_forms')
         if efc and efc:get_interaction_proxy() then _c.proxy = _c.proxy + 1; return end
         local target = _pickup_target(self, item)
         if not target then return end
         local wid, tid, now = storage_or_executor:get_id(), target:get_id(), _now()
         local tpos, wpos = radiant.entities.get_world_grid_location(target), radiant.entities.get_world_grid_location(storage_or_executor)
         hit = VA.blocked(wid, tid, tpos, wpos, now)
         if not hit and VA._memo_gate and Memo.wait_s(Memo.key(wid, wpos, tid, tpos), Memo.now()) > 0 then
            hit = true
            _c.memo_blocked = _c.memo_blocked + 1
         end
      end)
      if not ok then _c.faults = _c.faults + 1; hit = false end
      if hit then
         _book_skip()
         return false
      end
      return o_reach(self, item, storage_or_executor)
   end
end

local function _install()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector missing')
   assert(rawget(RD, '_aoc_v784_admit') == nil, 'already patched')
   local reach = RD._are_reachable
   assert(type(reach) == 'function', '_are_reachable missing')
   local d = debug.getinfo(reach, 'S')
   local src = tostring(d.source):gsub('\\', '/'):lower()
   local stock = src:find('stonehearth_ace/services/server/inventory/restock_director.lua', 1, true) and ((d.linedefined == 1199 and d.lastlinedefined == 1225) or (d.linedefined == 1219 and d.lastlinedefined == 1245))
   local v206 = rawget(RD, '_sperf_v206') == true and src:find('v206_restock', 1, true) ~= nil
   assert(stock or v206, '_are_reachable owner unknown: ' .. src .. ':' .. tostring(d.linedefined))
   VA.reach_owner = v206 and 'v206' or 'ace'
   local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   assert(type(AS) == 'table', 'AStarSearch missing')
   assert(rawget(AS, '_aoc_v784_admit') == nil, 'AStarSearch already patched')
   assert(type(AS.add_destination) == 'function' and type(AS._on_solved) == 'function' and type(AS._on_exhausted) == 'function', 'AStarSearch shape')
   assert(type(stonehearth.calendar) == 'table' and type(stonehearth.calendar.get_elapsed_time) == 'function', 'calendar missing')
   local sweeper = radiant.set_realtime_interval('v784 admit sweep', 60000, function()
      pcall(function() VA.sweep(_now()) end)
   end)
   VA._sweeper = sweeper
   VA._wrap_recorder(AS)
   VA._wrap_admission(RD)
end

function VA.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v784_admit SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v784_admit SKIPPED (ACE not present)')
      return
   end
   if radiant.util.get_config('v784_admit', true) == false then
      log:always('PATCH v784_admit SKIPPED (kill switch mods.aoc.v784_admit=false)')
      return
   end
   local ok, err = pcall(_install)
   if ok then _active = true end
   log:always('PATCH v784_admit %s', ok and ('INSTALLED (a worker that just failed to reach a restock item is not handed that errand again for ' .. VA.TTL_S .. ' game s; reachability owner ' .. tostring(VA.reach_owner) .. '; MP delegates to stock; kill switch mods.aoc.v784_admit=false)')
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v784a', _c) end)
      VA._memo_gate = radiant.util.get_config('v822_fix', true) ~= false
      log:always('PATCH v822_fix %s', VA._memo_gate and 'INSTALLED (restock admission also waits out the same-query path memo)'
         or 'SKIPPED (kill switch mods.aoc.v822_fix=false)')
      VA.lean = radiant.util.get_config('v1305_fix', true) ~= false
      log:always('PATCH v1305_admit %s', VA.lean and 'INSTALLED (the admission and path-search booking steps run as fixed functions, no closure per call)'
         or 'SKIPPED (kill switch mods.aoc.v1305_fix=false)')
      VA._failures_only = radiant.util.get_config('v1144_fix', true) ~= false
      log:always('PATCH v1144_fix %s', VA._failures_only
         and 'INSTALLED (inside v784_admit: a restock errand is held back from a worker only after a path search of theirs really ran out; the callback that ends every solved or stopped search is no longer booked as a miss)'
         or 'SKIPPED (kill switch mods.aoc.v1144_fix=false: every exhausted callback is booked as a miss, also after solved and stopped searches)')
      -- in both legs of a test pair: how many of the callbacks were failures, how many were booked, how many errands refused
      if radiant.util.get_config('benchmark', false) == true then
         radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
            pcall(function()
               log:always('V1144 SUMMARY callbacks=%d of_them_failures=%d removal_echoes=%d after_solve=%d booked=%d not_booked=%d refused=%d checks=%d fast=%d entries=%d faults=%d',
                  _c.callbacks, _c.callbacks - _c.echo - _c.after_solve, _c.echo, _c.after_solve, _c.callbacks - _c.not_booked, _c.not_booked,
                  _c.skipped, _c.checks, _c.fast, _c.entries, _c.faults)
            end)
         end)
      end
   end
end

VA._set_active = function(on) _active = on == true end

return VA
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 16f5b2c2
