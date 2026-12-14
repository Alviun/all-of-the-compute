--[[
   V-844 (gate v844_fix, default on, kill switch mods.aoc.v844_fix=false; SP-only via lib.mp_gate). Alviun 2026-10-27:
   a herbalist stone comfy bed in his town was never placed. It sat in a small barrel on the herbalist house's upper
   floor, against the wall under the roof slope. The cells next to the barrel hold a 1-voxel probe but are too low for
   a hearthling, so topology.are_connected(citizen, barrel) is false while a walkable aisle runs two cells away. Nobody
   can take the bed out, the barrel's own move order hangs for the same reason, and the player cannot fix it in game.

   Fix: a placed public storage, and any placed item given a move order, that no sampled citizen can reach gets the
   cells two steps out added to its destination adjacency -- only cells a citizen can stand on and reach, whose middle
   cell toward the item is not blocked (no reaching through a wall). This is the reach-from-outside form stock gives
   landmarks (landmark_component.lua:73-82). The ACE interaction proxy, which a move order picks up, gets the same ring.
   A ring that leaves the item unreachable is reverted. entity_forms._sv._aoc_v844 records which destinations were
   changed; the item's next parent change (moved, picked up, undeployed) restores auto adjacency. Scans run after load
   and hourly. With the kill switch only the restore runs, so rings from an earlier session are released. MP keeps
   stock.

   G-1340 (2026-11-23): a ring was decided once and kept until the item moved, so a wall built later in a middle cell
   left a ring cell on its far side. The mark now records the ring's cells, and every pass looks at every ringed
   storage (and every item ringed in this session) again: when a cell is no longer standable or its middle cell is
   blocked, auto adjacency is put back and the item is decided again a moment later. A ring from an earlier version,
   which has no recorded cells, is given back and decided again once. An unchanged ring is not written again.
   Limit: an item that is not a public storage and was ringed in an earlier session is looked at again only when it
   moves.
]]

local MPGate = require 'lib.mp_gate'

local V844 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v844'))
local _installed = false
local _c = { scans = 0, checked = 0, trapped = 0, ringed = 0, no_ring = 0, verified = 0, reverted = 0, restored = 0,
             moves = 0, mp = 0, faults = 0, delivered = 0, rechecked = 0, dropped = 0 }
V844.counters = _c
V844.SAMPLE = 3          -- citizens whose reach decides "trapped"
V844.MAX_PER_SCAN = 400  -- storages evaluated per scan
V844.VERIFY_MS = 3000
V844.SCAN_INTERVAL = '1h'
V844.FIRST_SCAN_MS = 10000

local Point3 = _radiant.csg.Point3
local Region3 = _radiant.csg.Region3

-- Native reads and writes behind a seam so the offline test can drive the decisions.
V844._deps = {
   connected = function(a, b) return _radiant.sim.topology.are_connected(a, b) end,
   standable = function(h, p) return radiant.terrain.is_standable(h, p) end,
   blocked = function(p) return radiant.terrain.is_blocked(p) end,
   to_world = function(p, e) return radiant.entities.local_to_world(p, e) end,
   in_world = function(e) return radiant.entities.exists_in_world(e) end,
   citizens = function(player_id)
      local out = {}
      local pop = stonehearth.population:get_population(player_id)
      local cz = pop and pop:get_citizens()
      if cz then
         for _, c in cz:each() do
            if c:is_valid() and radiant.entities.get_world_grid_location(c) then
               out[#out + 1] = c
               if #out >= V844.SAMPLE then break end
            end
         end
      end
      return out
   end,
   set_ring = function(dst, cells)
      local r = Region3()
      r:add_region(dst:get_adjacent():get())
      for _, p in ipairs(cells) do r:add_point(p) end
      local boxed = _radiant.sim.alloc_region3()
      boxed:modify(function(cursor) cursor:copy_region(r) end)
      dst:set_auto_update_adjacent(false)
      dst:set_adjacent(boxed)
   end,
   restore = function(dst)
      dst:set_auto_update_adjacent(true)
      dst:get_region():modify(function() end)   -- a change notification recomputes the adjacency
   end,
   later = function(ms, fn) return radiant.set_realtime_timer('aoc v844 verify', ms, fn) end,
   reconsider = function(e) stonehearth.ai:reconsider_entity(e, 'aoc v844 reach ring') end,
}

-- For the local cell (x, z) and the footprint [x0,x1]x[z0,z1]: the cell one step toward the footprint on every axis
-- that is two away (the "middle" a reach passes over), and the cell's Chebyshev distance from the footprint.
local function _middle(x, z, x0, x1, z0, z1)
   local dx = x < x0 and x0 - x or (x > x1 and x - x1 or 0)
   local dz = z < z0 and z0 - z or (z > z1 and z - z1 or 0)
   local mx = dx == 2 and (x < x0 and x + 1 or x - 1) or x
   local mz = dz == 2 and (z < z0 and z + 1 or z - 1) or z
   return mx, mz, math.max(dx, dz)
end

-- Local cells at Chebyshev distance exactly 2 from the footprint [x0,x1]x[z0,z1] at the standing level y=0, each with
-- its middle cell.
function V844._ring(x0, x1, z0, z1)
   local out = {}
   for x = x0 - 2, x1 + 2 do
      for z = z0 - 2, z1 + 2 do
         local mx, mz, d = _middle(x, z, x0, x1, z0, z1)
         if d == 2 then
            out[#out + 1] = { x = x, z = z, mx = mx, mz = mz }
         end
      end
   end
   return out
end

local function _any_connected(citizens, target)
   local deps = V844._deps
   for _, c in ipairs(citizens) do
      if deps.connected(c, target) then return true end
   end
   return false
end

-- The ring cells (local Point3) a citizen can stand on and reach for one destination, or nil.
local function _cells_for(target, dst, citizens)
   local deps = V844._deps
   local region = dst:get_region() and dst:get_region():get()
   if not region or region:empty() then return nil end
   local b = region:get_bounds()
   local cells = {}
   for _, r in ipairs(V844._ring(b.min.x, b.max.x - 1, b.min.z, b.max.z - 1)) do
      local lp = Point3(r.x, 0, r.z)
      local wp = deps.to_world(lp, target)
      if deps.standable(citizens[1], wp) and not deps.blocked(deps.to_world(Point3(r.mx, 0, r.mz), target))
            and _any_connected(citizens, wp) then
         cells[#cells + 1] = lp
      end
   end
   return #cells > 0 and cells or nil
end

-- Whether every recorded cell of an assigned ring still holds: a citizen can stand on it and its middle cell is not
-- blocked. Reachability is not asked again: it changes with where the citizens are, and a ring is not to flap with it.
-- false for a ring without recorded cells (an earlier version's).
local function _ring_holds(entity, sv, mark, citizens)
   local deps = V844._deps
   local targets = { root = entity, proxy = sv._interaction_proxy }
   for _, key in ipairs({ 'root', 'proxy' }) do
      if mark[key] then
         local target, flat = targets[key], mark[key .. '_cells']
         if type(flat) ~= 'table' or not target or not target:is_valid() then return false end
         local dst = target:get_component('destination')
         local region = dst and dst:get_region() and dst:get_region():get()
         if not region or region:empty() then return false end
         local b = region:get_bounds()
         for i = 1, #flat, 2 do
            local x, z = flat[i], flat[i + 1]
            local mx, mz = _middle(x, z, b.min.x, b.max.x - 1, b.min.z, b.max.z - 1)
            if not deps.standable(citizens[1], deps.to_world(Point3(x, 0, z), target))
                  or deps.blocked(deps.to_world(Point3(mx, 0, mz), target)) then
               return false
            end
         end
      end
   end
   return true
end

-- every entity ringed in this session, by id: the scan looks at them again (public storages are found by the scan
-- itself, also after a load)
local _ringed = {}
V844._ringed = _ringed

local function _restore(ef)
   local sv = rawget(ef, '_sv')
   local mark = sv and sv._aoc_v844
   if not mark then return false end
   local deps = V844._deps
   local entity = ef._entity
   pcall(function()
      if mark.root and entity and entity:is_valid() then
         local dst = entity:get_component('destination')
         if dst then deps.restore(dst) end
      end
      local proxy = mark.proxy and sv._interaction_proxy
      if proxy and proxy:is_valid() then
         local dst = proxy:get_component('destination')
         if dst then deps.restore(dst) end
      end
   end)
   sv._aoc_v844 = nil
   pcall(function() ef.__saved_variables:mark_changed() end)
   _c.restored = _c.restored + 1
   return true
end
V844._restore = _restore

-- Ring one placed item (storage or a move-order item) when no sampled citizen can reach it.
local function _evaluate(entity)
   local deps = V844._deps
   if not entity or not entity:is_valid() or not deps.in_world(entity) then return 'gone' end
   local ef = entity:get_component('stonehearth:entity_forms')
   local sv = ef and rawget(ef, '_sv')
   if not sv then return 'no_forms' end
   if sv._aoc_v844 then
      local sample = deps.citizens(entity:get_player_id())
      if #sample == 0 or _ring_holds(entity, sv, sv._aoc_v844, sample) then return 'ringed' end
      -- a cell stopped holding: the game's own adjacency back now, and the item decided again once the topology has
      -- followed (a ring of the cells that still hold, or none)
      _restore(ef)
      _c.dropped = _c.dropped + 1
      deps.later(V844.VERIFY_MS, function()
         local ok = pcall(V844._evaluate, entity)
         if not ok then _c.faults = _c.faults + 1 end
      end)
      return 'dropped'
   end
   _c.checked = _c.checked + 1
   local citizens = deps.citizens(entity:get_player_id())
   if #citizens == 0 then return 'no_citizens' end
   if _any_connected(citizens, entity) then return 'reachable' end
   _c.trapped = _c.trapped + 1

   local targets = { { e = entity, key = 'root' } }
   local proxy = sv._interaction_proxy
   if proxy and proxy:is_valid() and deps.in_world(proxy) then targets[2] = { e = proxy, key = 'proxy' } end
   local mark, plan = {}, {}
   for _, t in ipairs(targets) do
      local dst = t.e:get_component('destination')
      -- an explicit (non-auto) adjacency belongs to its JSON or another owner: never touch it
      if dst and dst:get_auto_update_adjacent() then
         local cells = _cells_for(t.e, dst, citizens)
         if cells then plan[#plan + 1] = { dst = dst, cells = cells, key = t.key } end
      end
   end
   if #plan == 0 then
      _c.no_ring = _c.no_ring + 1
      return 'no_ring'
   end
   -- the marker exists before the first write, so a throw part-way still leaves every changed destination owned
   sv._aoc_v844 = mark
   for _, p in ipairs(plan) do
      local ok = pcall(deps.set_ring, p.dst, p.cells)
      if ok then
         mark[p.key] = true
         -- the cells as plain numbers (x, z pairs): what the later look compares the world with
         local flat = {}
         for _, lp in ipairs(p.cells) do
            flat[#flat + 1] = lp.x
            flat[#flat + 1] = lp.z
         end
         mark[p.key .. '_cells'] = flat
      else
         _c.faults = _c.faults + 1
      end
   end
   if not mark.root and not mark.proxy then
      sv._aoc_v844 = nil
      return 'fault'
   end
   _ringed[entity:get_id()] = entity
   pcall(function() ef.__saved_variables:mark_changed() end)
   _c.ringed = _c.ringed + 1
   deps.reconsider(entity)
   if mark.proxy then deps.reconsider(proxy) end

   deps.later(V844.VERIFY_MS, function()
      pcall(function()
         if rawget(ef, '_sv') ~= sv or sv._aoc_v844 ~= mark or not entity:is_valid() then return end
         if _any_connected(citizens, entity) then
            _c.verified = _c.verified + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V844 DELIVERED #1 %s no citizen could reach is reachable from two cells away',
                  tostring(entity:get_uri()))
            end
         else
            _restore(ef)
            _c.reverted = _c.reverted + 1
         end
      end)
   end)
   return 'ringed_now'
end
V844._evaluate = _evaluate

local function _each_storage(fn, cap)
   cap = cap or V844.MAX_PER_SCAN
   local n = 0
   for pid, pop in pairs(stonehearth.population:get_all_populations()) do
      if not pop:is_npc() then
         local inv = stonehearth.inventory:get_inventory(pid)
         local storages = inv and inv:get_all_public_storage()
         if type(storages) == 'table' then
            for _, s in pairs(storages) do
               if n >= cap then return end
               if s:is_valid() and not s:get_component('stonehearth:stockpile') then
                  n = n + 1
                  fn(s)
               end
            end
         end
      end
   end
end

-- V-851 (gate v851_fix, default on): a full pass over Ottoman's storages cost 15-26 ms every game hour (seven times a
-- real minute at speed 4). Each pass now evaluates at most PER_PASS storages in id order, continuing after the last id
-- it reached, so every storage is still visited (400 storages in 16 passes); v851_fix=false keeps the full pass.
V844.PER_PASS = 25
V844._cursor = nil
-- Codex G-1405 (addendum, rule 9): the id order of the last budgeted pass, reused while exactly the same storages are
-- listed (every id checked, not only the count); the entries come from this pass's listing. 501 unchanged storages:
-- one sort instead of one per pass (21 sorts, 141 855 comparisons in the test's enumeration).
local _order = nil   -- { ids = sorted ids, set = id -> true, n = count }
V844._sorts = 0
function V844._scan()
   if MPGate.latched() then return end
   _c.scans = _c.scans + 1
   local list = {}
   -- V-875: the budgeted rotation lists every storage (cheap ids) so storages past MAX_PER_SCAN are reached too; at most
   -- PER_PASS of them are evaluated per pass. The unbudgeted full pass keeps the MAX_PER_SCAN cap.
   _each_storage(function(s) list[#list + 1] = { id = s:get_id(), s = s } end, V844.budgeted and math.huge or nil)
   local n = #list
   if n == 0 then return end
   local budget = V844.budgeted and math.min(V844.PER_PASS, n) or n
   local start = 1
   if V844.budgeted then
      local same = _order ~= nil and _order.n == n
      if same then
         for i = 1, n do
            if not _order.set[list[i].id] then same = false; break end
         end
      end
      if same then
         local by = {}
         for i = 1, n do by[list[i].id] = list[i] end
         local ids = _order.ids
         for i = 1, n do list[i] = by[ids[i]] end
      else
         table.sort(list, function(a, b) return a.id < b.id end)
         V844._sorts = V844._sorts + 1
         local ids, set = {}, {}
         for i = 1, n do ids[i] = list[i].id; set[ids[i]] = true end
         _order = { ids = ids, set = set, n = n }
      end
      if V844._cursor then
         for i = 1, n do
            if list[i].id > V844._cursor then start = i; break end
            if i == n then start = 1 end
         end
      end
   end
   local done = {}
   for k = 0, budget - 1 do
      local e = list[((start - 1 + k) % n) + 1]
      V844._cursor = e.id
      done[e.id] = true
      local ok = pcall(_evaluate, e.s)
      if not ok then _c.faults = _c.faults + 1 end
   end
   V844._recheck(list, done)
end

-- Every ringed item is looked at in every pass, not only when the rotation reaches it: the ringed storages of the
-- listing the pass made anyway, and the items ringed in this session.
function V844._recheck(list, done)
   local function look(id, entity)
      if done[id] then return end
      done[id] = true
      local ef = entity:is_valid() and entity:get_component('stonehearth:entity_forms')
      local sv = ef and rawget(ef, '_sv')
      if not (sv and sv._aoc_v844) then
         _ringed[id] = nil
         return
      end
      _c.rechecked = _c.rechecked + 1
      local ok = pcall(_evaluate, entity)
      if not ok then _c.faults = _c.faults + 1 end
   end
   for i = 1, #list do
      local e = list[i]
      if not done[e.id] then
         local ef = e.s:is_valid() and e.s:get_component('stonehearth:entity_forms')
         local sv = ef and rawget(ef, '_sv')
         if sv and sv._aoc_v844 then look(e.id, e.s) end
      end
   end
   for id, entity in pairs(_ringed) do
      look(id, entity)
   end
end

function V844._release_all()
   _each_storage(function(s)
      local ef = s:get_component('stonehearth:entity_forms')
      if ef then pcall(_restore, ef) end
   end)
end

local function _install(fix_on)
   local EFC = radiant.mods.require('stonehearth.components.entity_forms.entity_forms_component')
   assert(type(EFC) == 'table', 'EntityFormsComponent missing')
   assert(rawget(EFC, '_aoc_v844') == nil, 'already patched')
   local opc = EFC._on_parent_changed
   assert(type(opc) == 'function', '_on_parent_changed missing')
   local d = debug.getinfo(opc, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find('components/entity_forms/entity_forms_component', 1, true)
      and d.linedefined == 583 and d.lastlinedefined == 632,
      '_on_parent_changed is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local pli = EFC._place_item
   if fix_on then
      assert(type(pli) == 'function', '_place_item missing')
      local d2 = debug.getinfo(pli, 'S')
      local ace = tostring(d2.source):find('ace_entity_forms_component', 1, true) and d2.linedefined == 122
         and d2.lastlinedefined == 166
      -- or a mod's own copy of the body that lib/reseat.lua lists (LostEms: stock's body plus the ghost's skin)
      local copy = nil
      if not ace then
         pcall(function()
            local RS = require('lib.reseat')
            copy = RS.known_copy(pli)
         end)
      end
      assert(ace or copy, '_place_item is not the ACE body: ' .. tostring(d2.short_src) .. ':' .. tostring(d2.linedefined))
   end
   -- the pinned bodies return nothing; the wrappers run them first and unchanged.
   -- The restore also runs in MP: it only hands an earlier session's ring back to stock adjacency.
   EFC._aoc_v844 = true
   EFC._on_parent_changed = function(self, ...)
      opc(self, ...)
      local sv = rawget(self, '_sv')
      if sv and sv._aoc_v844 then pcall(_restore, self) end
   end
   if fix_on then
      local function wrap_place(inner)
         return function(self, ...)
            inner(self, ...)
            if MPGate.latched() then
               _c.mp = _c.mp + 1
               return
            end
            _c.moves = _c.moves + 1
            local ok = pcall(_evaluate, self._entity)
            if not ok then _c.faults = _c.faults + 1 end
         end
      end
      EFC._place_item = wrap_place(pli)
      -- LostEms mixes its own copy of _place_item into the class, on many installs after this install (players'
      -- diagnostics 2026-11-22: 23 of 37 installs with LostEms): the wrapper then goes on top of that copy
      pcall(function()
         local RS = require('lib.reseat')
         RS.over('v844_fix', EFC, '_place_item', wrap_place, EFC._place_item, function(msg) log:always('%s', msg) end)
         RS.note('v844_fix', EFC, '_place_item', EFC._place_item)
      end)
   end
   local started = false
   local function start()
      if started then return end
      started = true
      radiant.set_realtime_timer('aoc v844 first scan', V844.FIRST_SCAN_MS, function()
         if not fix_on then
            pcall(V844._release_all)
            return
         end
         pcall(V844._scan)
         V844._interval = stonehearth.calendar:set_interval('aoc v844 reach scan', V844.SCAN_INTERVAL, function()
            pcall(V844._scan)
         end)
      end)
   end
   radiant.events.listen_once(radiant, 'radiant:game_loaded', start)
   radiant.events.listen_once(stonehearth, 'radiant:new_game', start)
end

function V844.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local fix_on = radiant.util.get_config('v844_fix', true) ~= false
   V844.budgeted = radiant.util.get_config('v851_fix', true) ~= false
   local ok, err = pcall(_install, fix_on)
   if not ok then
      log:always('PATCH v844_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v844', _c) end)
   if fix_on then
      log:always('PATCH v844_fix INSTALLED (a placed storage or moved item no citizen can reach gets the cells two steps out as adjacency; restored on its next parent change; MP keeps stock)')
      log:always('PATCH v851_fix %s', V844.budgeted and ('INSTALLED (reach scan visits at most ' .. V844.PER_PASS .. ' storages per pass, rotating)')
         or 'SKIPPED (kill switch mods.aoc.v851_fix=false; full pass)')
   else
      log:always('PATCH v844_fix SKIPPED (kill switch mods.aoc.v844_fix=false; restore-only for rings from an earlier session)')
   end
end

return V844
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ae42dd2c
