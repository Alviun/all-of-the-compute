--[[
   V-1214 (gate v1214_fix, default on; kill switch false; server): dead change traces on the town's entities are released.

   Every new trace on an object is appended to that object's list in the engine's store as a weak reference
   (stonehearthd Store::AddTrace 0x382fd0) and the list is only walked, and its dead references dropped, when the object
   itself is marked changed (MarkChanged -> 0x373ad0 family -> 0x3738e0 drops expired entries). A destroyed trace stays
   allocated (its make_shared block, 192 bytes for a record trace) for as long as that weak reference sits in the list.
   The AI protects and paths to the same citizens, storage and stored items all the time, and their entity records
   rarely change, so their lists grow by thousands of dead entries (CR-451: 692 000 dead entries, +38 000 per minute,
   on Cyber's town; half of the mapped ones on entity records).

   An entity's debug text is a field of its record, a label no game view shows (it is set on transient objects and a
   building's temporary blueprint). Setting it to another text and straight back marks the record changed twice in the
   same call: the store drops the record's dead trace references, live traces are told the record changed, and the
   text is the original again before anything is sent on (measured 2026-11-18: a list of 30 836 entries, 30 833 dead,
   went to 3). Each step takes a few entities from a queue of the human players' citizens, public storage and
   inventory items; the queue is refilled when empty. Multiplayer: nothing is done (MPGate first). Measured 2026-11-18 on
   Cyber's town: record trace blocks -9 300 a minute against +22 200 without; about 160 us of server time a second.

   V-1215 (gate v1215_fix, default off since 0.97.3; true enables it; same step and queue): the same rule holds for an entity's
   transform and its region boxes. For storage and items (not citizens, whose transforms change as they walk) the step
   sets the mob's transform to itself and runs an empty modify on the destination and collision regions; both mark the
   object changed without changing its value. Measured 2026-11-18 (cells_fix_20261118_075226): one pass over 129
   storage and 7 954 items took 39 ms and dropped dead transform entries 148 000 -> 34 000; 256 storage regions took
   10 ms and dropped dead region box entries by 40 000; the A* census showed no extra stopped or repeated searches.
   The outer box that holds a component's region pointer is not touched (re-setting it rebinds every tracker).

   0.97.2 shipped both parts on. V-1215's transform write fires the base game's location traces although nothing moved,
   and DropCarryingInStorage / PickupItemFromStorage abort on any fire: haulers dropped what they carried (V-1226), so
   0.97.3 switched both off. V-1214's write marks the entity record only. The server-side traces on an entity record
   (stock and ACE) are ObjectMonitor.protect_object and CarryBlock (on_destroyed only) and BuildUndoManager
   (trace_components: on_added / on_removed); none has an on_changed consumer. A carrier between two crates finishes
   with this write on both crates, the item and itself every game loop, and the transform write as the positive control
   aborts it (tools/cells/v1226.ps1). V-1214 is default on again from 0.97.6; V-1215 stays off.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1214'))

local _installed = false
local _c = { steps = 0, passes = 0, pruned = 0, invalid = 0, faults = 0, queued = 0, delivered = 0, step_us = 0, max_step_us = 0,
             motion_pruned = 0, motion_faults = 0, motion_delivered = 0 }
V.counters = _c
V._cell_active = false

V.SLICE = 40          -- entities per step
V.STEP_MS = 1000      -- real time between steps
V._record = true      -- v1214_fix
V._motion = true      -- v1215_fix
V.REGION_COMPONENTS = { 'destination', 'region_collision_shape' }

local _clock_us = nil   -- V-1391: bound at the first read
V._deps = {
   interval = function(reason, ms, fn) return radiant.set_realtime_interval(reason, ms, fn) end,
   populations = function() return stonehearth.population:get_all_populations() end,
   inventory = function(player_id) return stonehearth.inventory:get_inventory(player_id) end,
   now_us = function() _clock_us = _clock_us or require('lib.clock_us'); return _clock_us.now_us() end,
}

local _queue, _qi, _qn = {}, 1, 0   -- the queue, the next index and its length at fill (slots are cleared as used)
local _cit = {}                      -- queue index -> true for citizens

-- the human players' citizens, public storage and inventory items; the second result marks the citizens' indexes
function V.fill()
   local q, cit = {}, {}
   for _, pop in pairs(V._deps.populations() or {}) do
      if not pop:is_npc() then
         local citizens = pop:get_citizens()
         if citizens then
            for _, e in citizens:each() do q[#q + 1] = e; cit[#q] = true end
         end
         local inv = V._deps.inventory(pop:get_player_id())
         if inv then
            for _, e in pairs(inv:get_all_public_storage() or {}) do q[#q + 1] = e end
            for _, e in pairs(inv:get_all_items() or {}) do q[#q + 1] = e end
         end
      end
   end
   return q, cit
end

-- marks the record changed twice and leaves the original text in place
function V.prune(e)
   local t = e:get_debug_text() or ''
   e:set_debug_text(t .. '.')
   e:set_debug_text(t)
end

local function _noop() end

-- V-1215: marks the transform and the inner region boxes changed without changing them
function V.prune_motion(e)
   local mob = e:get_component('mob')
   if mob then mob:set_transform(mob:get_transform()) end
   local names = V.REGION_COMPONENTS
   for i = 1, #names do
      local c = e:get_component(names[i])
      local r = c and c:get_region()
      if r then r:modify(_noop) end
   end
end

function V.step()
   if MPGate.latched() then return end
   _c.steps = _c.steps + 1
   local t0 = V._deps.now_us()
   if _qi > _qn then
      _queue, _cit = V.fill()
      _qi, _qn = 1, #_queue
      _c.passes = _c.passes + 1
      _c.queued = _qn
   end
   local n = 0
   while n < V.SLICE and _qi <= _qn do
      local e, citizen = _queue[_qi], _cit[_qi]
      _queue[_qi], _cit[_qi] = nil, nil
      _qi = _qi + 1
      n = n + 1
      if e and e:is_valid() then
         if V._record then
            if pcall(V.prune, e) then
               _c.pruned = _c.pruned + 1
            else
               _c.faults = _c.faults + 1
            end
         end
         if V._motion and not citizen then
            if pcall(V.prune_motion, e) then
               _c.motion_pruned = _c.motion_pruned + 1
            else
               _c.motion_faults = _c.motion_faults + 1
            end
         end
      else
         _c.invalid = _c.invalid + 1
      end
   end
   local dt = V._deps.now_us() - t0   -- the step's own cost, refill included (counters only)
   _c.step_us = _c.step_us + dt
   if dt > _c.max_step_us then _c.max_step_us = dt end
   if _c.delivered == 0 and _c.pruned > 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1214 DELIVERED #1 dead change traces released on the town\'s entities') end)
   end
   if _c.motion_delivered == 0 and _c.motion_pruned > 0 and not V._cell_active then
      _c.motion_delivered = 1
      pcall(function() log:always('V1215 DELIVERED #1 dead transform and region traces released on the town\'s storage and items') end)
   end
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   _queue, _qi, _qn, _cit = {}, 1, 0, {}
   V._record, V._motion = true, true
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1214_fix SKIPPED (patches disabled -- baseline mode)')
      log:always('PATCH v1215_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- v1215_fix is off by default since 0.97.3: its transform write made haulers drop what they carried (V-1226)
   V._record = radiant.util.get_config('v1214_fix', true) ~= false
   V._motion = radiant.util.get_config('v1215_fix', false) == true
   if not V._record then log:always('PATCH v1214_fix SKIPPED (kill switch)') end
   if not V._motion then log:always('PATCH v1215_fix SKIPPED (default off since 0.97.3; mods.aoc.v1215_fix=true enables it)') end
   if not (V._record or V._motion) then return end
   local ok, err = pcall(function()
      V._deps.interval('aoc v1214 trace prune', V.STEP_MS, function() pcall(V.step) end)
   end)
   if ok then
      if V._record then
         log:always('PATCH v1214_fix INSTALLED (dead change traces on the town\'s entities are released, %d entities a second)', V.SLICE)
      end
      if V._motion then
         log:always('PATCH v1215_fix INSTALLED (dead transform and region traces on the town\'s storage and items are released in v1214\'s step)')
      end
   else
      if V._record then log:always('PATCH v1214_fix SKIPPED err=%s', tostring(err)) end
      if V._motion then log:always('PATCH v1215_fix SKIPPED err=%s', tostring(err)) end
   end
   pcall(function() require('lib.perf_counters').register('v1214', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f967a951
