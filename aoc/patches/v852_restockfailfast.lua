--[[
   V-852 (gate v852_fix, default on, kill switch mods.aoc.v852_fix=false; SP only via lib.mp_gate). A restock errand
   whose pickup search has run out fails at once instead of at ACE's consider timeout.

   Cost. ACE offers a restock errand when its topology calls the main item reachable (restock_director.lua:153), but
   the native A* gives up at its cost bound max(1024, 20 x estimate) on items far away on a plateau. The worker's
   pickup FindPathToEntity is then asked again (stock backoff, V-784's memo on game time: about a real second at most
   at speed 4) until ACE's consider timeout fails the errand (execute_restock_errand_action.lua:106-110, 30 real s
   since V-275). On Ottoman (2026-10-28) 70 % of all native A* steps went to such searches: each plateau item was
   taken 14-71 times in 6 minutes, 4-20 exhausted searches per take, never hauled, while the worker held that errand
   instead of taking a reachable one.

   Fix. While its action considers the errand, a worker whose search toward the errand's main item (or the container
   holding it) has run out SAME_CELL times in a row from the grid cell it stands on, with the target at least FAR blocks
   away, fails the errand through the director's own mark_errand_failed (:200-204), the call the consider timeout
   makes: ACE moves the item to its failed list and cancels the errand, the action rejects (:94-98) and the worker takes
   other work; the item is offered again after ACE's requeue, and V-831 holds it after its third counted failure. The
   fail runs on the next real-time tick and only while the same action still considers the same errand unstarted.
   A first form failed at the first exhaustion of any target: on Ottoman it failed 941 of 1 411 takes in 2.5 minutes,
   finished restock errands fell from 38 to 8 at 24 samples and V-831 held items near the town, so a single exhaustion
   (often from a future position or a transient block) says nothing about a reachable item. The repeats this form
   removes: the same query from the same cell twice is deterministic; 78 % of Ottoman's A* steps were such repeats,
   nearly all toward items 300+ blocks away.

   Seam: pass-through wrappers on the live ExecuteRestockErrand _try_take_errand (ACE :79-142 or R275's replica),
   start (:144-154) and stop_thinking (:156-176), whichever owner is live, and an observer of lib/path_memo record
   (V-784's exhausted single-destination searches, booked before their callbacks run). Without V-784's memo there are
   no records and nothing changes.

   V-853 (gate v853_fix, default on, kill switch false): the same rule for a query booked from another cell, the
   position the worker will stand on when it thinks ahead while still doing something else (ai.CURRENT.location_changed):
   SAME_CELL exhaustions in a row of that exact query, with its own start at least FAR blocks from the target. On Ottoman
   after V-852 these future-cell records were 1 101 of 3 530 restock exhaustions; V-852 counted them as 'elsewhere'.
]]

local MPGate = require 'lib.mp_gate'
local Memo = require 'lib.path_memo'

local V852 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v852'))
local _installed = false
local _c = { takes = 0, exhausted = 0, fails = 0, stale = 0, started = 0, stopped = 0, faults = 0, mp = 0, delivered = 0,
             first = 0, elsewhere = 0, near = 0, future_fails = 0, future_near = 0, not_owner = 0 }
V852.counters = _c
V852.future = false   -- V-853 (v853_fix): repeats from a future cell count too
V852.SAME_CELL = 2   -- consecutive exhaustions of the same query from the worker's own cell before the errand fails
V852.FAR = 128       -- blocks (horizontal, Chebyshev) between the worker and the target; nearer targets never fail

-- worker id -> { [action] = { director, errand_id, targets = { [entity id] = true }, n, armed } }; one record per
-- considering action (a worker can consider errands of more than one director)
local _held = {}
V852._held = _held

V852._deps = {
   defer = function(fn) return radiant.set_realtime_timer('v852 restock fail fast', 0, fn) end,
   location = function(e) return e and e:is_valid() and radiant.entities.get_world_grid_location(e) or nil end,
   container_of = function(item)
      local inv = stonehearth.inventory:get_inventory(item)
      return inv and inv:container_for(item)
   end,
}

-- the action took an errand: remember what its pickup paths to (the item, and the container holding it)
local function _register(act, entity)
   local director, errand_id = rawget(act, '_restock_director'), rawget(act, '_errand_id')
   if not (director and errand_id) then return end
   local errand = director._errands and director._errands[errand_id]
   local item = errand and errand.main_item
   if not (item and item:is_valid()) then return end
   local targets = { [item:get_id()] = item }
   local box = V852._deps.container_of(item)
   if box and box:is_valid() then targets[box:get_id()] = box end
   local wid = entity:get_id()
   -- weak keys: an action destroyed without stop_thinking leaves no record behind
   _held[wid] = _held[wid] or setmetatable({}, { __mode = 'k' })
   _held[wid][act] = { director = director, errand_id = errand_id, targets = targets, worker = entity }
   _c.takes = _c.takes + 1
end

local function _release(act, entity, why)
   local per = _held[entity:get_id()]
   if per and per[act] then
      per[act] = nil
      if next(per) == nil then _held[entity:get_id()] = nil end
      _c[why] = _c[why] + 1
   end
end

-- the director still has this worker as the errand's executor (G-1333: after A's consider lease ran out another worker
-- can take the errand, and A's failed searches must not fail B's errand)
local function _owns(r)
   local errands = r.director and rawget(r.director, '_errands')
   local errand = errands and errands[r.errand_id]
   return errand ~= nil and errand.executor == r.worker
end
V852._owns = _owns

function V852._fail(worker_id, act, r)
   local per = _held[worker_id]
   if not (per and per[act] == r) or rawget(act, '_errand_id') ~= r.errand_id or rawget(act, '_started')
      or rawget(act, '_restock_director') ~= r.director or not _owns(r) then
      _c.stale = _c.stale + 1
      return
   end
   per[act] = nil
   if next(per) == nil then _held[worker_id] = nil end
   _c.fails = _c.fails + 1
   r.director:mark_errand_failed(r.errand_id)   -- the consider timeout's call; its cancel event rejects the action
   if _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V852 DELIVERED #1 a restock errand whose pickup search ran out failed at once instead of at the consider timeout (errand %s)', tostring(r.errand_id)) end)
   end
end

local function _far(a, b) return math.max(math.abs(a.x - b.x), math.abs(a.z - b.z)) >= V852.FAR end

-- 'fail' when the booked query started at the worker's own cell toward the target's cell and the target is FAR away;
-- with V-853 also 'fail' when it started at another cell (a future position) that is itself FAR from the target;
-- otherwise the reason it does not count
local function _verdict(r, entity_id, dst_id, key, n, from, to)
   if (n or 0) < V852.SAME_CELL then return 'first' end
   local deps = V852._deps
   local here, there = deps.location(r.worker), deps.location(r.targets[dst_id])
   if not (here and there) or Memo.key(entity_id, here, dst_id, there) ~= key then
      if not (V852.future and from and there and Memo.key(entity_id, from, dst_id, there) == key) then return 'elsewhere' end
      if not _far(from, there) then return 'future_near' end
      return 'future'
   end
   if not _far(here, there) then return 'near' end
   return 'fail'
end
V852._verdict = _verdict

-- path memo observer: entity_id's single-destination search toward dst_id ran out; key is the booked query, n its
-- consecutive count, from/to the search's start and destination positions
function V852._on_record(entity_id, dst_id, key, n, from, to)
   local per = _held[entity_id]
   if not per then return end
   if MPGate.latched() then _c.mp = _c.mp + 1; return end
   for act, r in pairs(per) do
      if not r.armed and r.targets[dst_id] then
         _c.exhausted = _c.exhausted + 1
         local v = _verdict(r, entity_id, dst_id, key, n, from, to)
         if (v == 'fail' or v == 'future') and not _owns(r) then v = 'not_owner' end
         if v ~= 'fail' and v ~= 'future' then
            _c[v] = _c[v] + 1
         else
            if v == 'future' then _c.future_fails = _c.future_fails + 1 end
            r.armed = true
            V852._deps.defer(function()
               local ok = pcall(V852._fail, entity_id, act, r)
               if not ok then _c.faults = _c.faults + 1 end
            end)
         end
      end
   end
end

function V852._wrap(cls)
   local o_take, o_start, o_stop = rawget(cls, '_try_take_errand'), rawget(cls, 'start'), rawget(cls, 'stop_thinking')
   rawset(cls, '_try_take_errand', function(self, ai, entity, ...)
      if MPGate.latched() then return o_take(self, ai, entity, ...) end
      local took = o_take(self, ai, entity, ...)
      if took then
         local ok = pcall(_register, self, entity)
         if not ok then _c.faults = _c.faults + 1 end
      end
      return took
   end)
   rawset(cls, 'start', function(self, ai, entity, ...)
      if MPGate.latched() then return o_start(self, ai, entity, ...) end
      pcall(_release, self, entity, 'started')
      return o_start(self, ai, entity, ...)
   end)
   rawset(cls, 'stop_thinking', function(self, ai, entity, ...)
      if MPGate.latched() then return o_stop(self, ai, entity, ...) end
      pcall(_release, self, entity, 'stopped')
      return o_stop(self, ai, entity, ...)
   end)
end

local function _install()
   local factory = radiant.mods.require('stonehearth.ai.actions.execute_restock_errand_action')
   assert(type(factory) == 'table', 'errand factory missing')
   local cls = rawget(factory, '_base_action')
   assert(type(cls) == 'table', 'errand class missing (compound form changed)')
   assert(rawget(cls, '_aoc_v852') == nil, 'already patched')
   for _, k in ipairs({ '_try_take_errand', 'start', 'stop_thinking' }) do
      assert(type(rawget(cls, k)) == 'function', k .. ' missing')
   end
   assert(type(Memo.observe) == 'function', 'path memo has no record observer')
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table' and type(RD.mark_errand_failed) == 'function', 'RestockDirector.mark_errand_failed missing')
   rawset(cls, '_aoc_v852', true)
   V852._wrap(cls)
   Memo.observe(V852._on_record)
end

function V852.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v852_fix', true) == false then
      log:always('PATCH v852_fix SKIPPED (kill switch mods.aoc.v852_fix=false)')
      return
   end
   if radiant.util.get_config('v784_fix', true) == false or radiant.util.get_config('v784_memo', true) == false then
      log:always('PATCH v852_fix SKIPPED (needs V-784 path memo records: v784_fix / v784_memo off)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v852_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v852', _c) end)
   log:always('PATCH v852_fix INSTALLED (a restock errand fails once its pickup search ran out %d times in a row from the cell the worker stands on toward a target at least %d blocks away, instead of at the consider timeout; MP keeps stock)', V852.SAME_CELL, V852.FAR)
   if radiant.util.get_config('v853_fix', true) == false then
      log:always('PATCH v853_fix SKIPPED (kill switch mods.aoc.v853_fix=false)')
   else
      V852.future = true
      log:always('PATCH v853_fix INSTALLED (the same rule for a query booked from the cell a worker thinking ahead will stand on, itself at least %d blocks from the target)', V852.FAR)
   end
end

return V852
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bcba5ac4
