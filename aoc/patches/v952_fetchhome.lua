--[[
   V-952 (gate v952_fix, default off; mods.aoc.v952_fix=true turns it on; SP only: V-837's planner is MP-gated).
   Why off (2026-11-12, the Sumter save's own haulers made tired 6-8 blocks from their errand's item, c366-c374): the
   fix took the item in 2 of 9 attempts. It can only act when the sleep chain has planned before the hauler reaches
   the item; in the others the hauler picked the item up as its errand's own step, or stopped where it stood, before
   that. The control legs (c367, c369) show the tired hauler leaving the item. Its fix cell did not pass, so it is not
   eligible for default-on; the natural occasion is rare (1 of 44 given-up errands was followed by sleep, c357).
   Alviun 2026-11-03: a citizen walks far to fetch an item, gets tired just before it arrives and walks home empty-handed;
   if the item is only a few blocks away when the need hits, it should bring it home first.
   Cause: when sleep (or a meal) preempts ACE's execute_restock_errand, stop() gives the errand up
   (restock_director.lua:191-198: executor cleared) and the errand keeps covering its items. V-837's take-home step,
   which runs first in the meal and sleep chains, skips every covered item (v837_takehome.lua _decide), so the target
   the worker was walking to is never a candidate.
   Fix: V-837's planner first asks this module. While the planning worker is the executor of a restock errand whose
   main item lies on the ground within R blocks of where it stands, the plan is that errand: its main item and its
   extras on the ground within R, its storage and filter. When the take-home starts (the restock action has stopped by
   then), the abandoned errand is failed through the director's own mark_errand_failed, so its coverage and storage
   lease are released before the take-home leases the items and reserves space; no other worker is sent for them.
   Everything else (backpack, carrying, haul, cooldown, MP) is V-837's own check.
]]

local V952 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v952'))
local _installed = false
local _c = { plans = 0, taken = 0, gone = 0, far = 0, faults = 0, delivered = 0 }
V952.counters = _c
V952.R = 8
V952._cell_active = false
local _pending = {}   -- worker id -> { dir, errand_id, t } for a plan made at think time; consumed at start

local function _ground_pos(inv, item)
   if not (item and item:is_valid()) or inv:container_for(item) then return nil end
   if not radiant.entities.exists_in_world(item) then return nil end
   return radiant.entities.get_world_grid_location(item)
end

local function _within(p, loc, r)
   local dx, dy, dz = p.x - loc.x, p.y - loc.y, p.z - loc.z
   return dx * dx + dy * dy + dz * dz <= r * r
end

-- V837.own_errand: a plan for the worker's own restock errand, or nil
function V952.own_errand(entity, dir, inv, loc, player_id)
   local errands = rawget(dir, '_errands')
   if type(errands) ~= 'table' then return nil end
   for errand_id, e in pairs(errands) do
      if e.executor == entity then
         local p = _ground_pos(inv, e.main_item)
         if not p then return nil end
         if not _within(p, loc, V952.R) then
            _c.far = _c.far + 1
            return nil
         end
         if not (e.storage and e.storage:is_valid() and e.filter_fn) then return nil end
         local cands = { e.main_item }
         for _, x in ipairs(e.extra_items or {}) do
            local q = _ground_pos(inv, x)
            if q and _within(q, loc, V952.R) then cands[#cands + 1] = x end
         end
         local now = radiant.get_realtime()
         for id, row in pairs(_pending) do
            if now - row.t > 60 then _pending[id] = nil end
         end
         _pending[entity:get_id()] = { dir = dir, errand_id = errand_id, t = now }
         _c.plans = _c.plans + 1
         return { candidates = cands, storage = e.storage, filter_fn = e.filter_fn, owner_player_id = player_id, counter = V952.V837 }
      end
   end
   return nil
end

-- wraps V837.on_start: retire the abandoned errand before the take-home's own leases and reservation
function V952.on_start(entity)
   local row = _pending[entity:get_id()]
   _pending[entity:get_id()] = nil
   if not row then return end
   local e = rawget(row.dir, '_errands') and row.dir._errands[row.errand_id]
   if not e or (e.executor ~= nil and e.executor ~= entity) then
      _c.gone = _c.gone + 1
      return
   end
   local ok, err = pcall(row.dir.mark_errand_failed, row.dir, row.errand_id)
   if not ok then
      _c.faults = _c.faults + 1
      require('lib.runtime_fault').once('v952.retire', err)
      return
   end
   _c.taken = _c.taken + 1
   if not V952._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V952 DELIVERED #1 a worker leaving to sleep or eat took its restock target %s home instead of leaving it', tostring(row.errand_id))
   end
end

function V952._pending_rows()
   local n = 0
   for _ in pairs(_pending) do n = n + 1 end
   return n
end

function V952.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v952_fix', false) ~= true then
      log:always('PATCH v952_fix SKIPPED (kill switch: default off, it takes the item in about one of four cases; mods.aoc.v952_fix=true turns it on)')
      return
   end
   local ok, err = pcall(function()
      local V837 = require 'patches.v837_takehome'
      assert(type(V837.plan) == 'function' and type(V837.on_start) == 'function', 'V-837 planner missing')
      assert(V837.own_errand == nil, 'already patched')
      V952.V837 = V837
      local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
      assert(type(RD) == 'table' and type(RD.mark_errand_failed) == 'function', 'RestockDirector.mark_errand_failed missing')
      V837.own_errand = V952.own_errand
      local old_start = V837.on_start
      V837.on_start = function(entity)
         pcall(V952.on_start, entity)
         return old_start(entity)
      end
   end)
   if not ok then
      log:always('PATCH v952_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v952_fix INSTALLED (a worker leaving to sleep or eat within %d blocks of its restock target takes it home first)', V952.R)
end

return V952
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 80c96db7
