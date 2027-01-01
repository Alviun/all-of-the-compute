--[[
   V-837 (core; gate mods.aoc.v837_fix, default on, kill switch mods.aoc.v837_fix=false; SP-only via lib.mp_gate).
   Alviun 2026-10-27: a miner who gets hungry walks home empty-handed, and the ore it mined is hauled separately later.
   In his town 45 of 98 need departures started at least 16 blocks from storage, 26 of them next to restockable material,
   and 57 of those 110 items still lay loose at the end (CR-91).

   A citizen that may haul and starts to plan a meal (ACE eat_action.lua) or a night's sleep (ACE goto_sleep_action.lua)
   at least FAR blocks from the nearest public storage first takes the restockable items lying within R blocks to a
   storage that accepts them, then eats or sleeps from there. Storage, storage filter, input-bin priority and
   reachability are the restock director's own choice (_eval_item_for_restocking, restock_director.lua:696-740); pickup,
   leases, storage space reservation and the put-away loop are ACE's fill_backpack_from_items and
   fill_storage_from_backpack.

   Mechanism: both compound factories keep their stock sequence. Their instantiate_action (compound_action_factory.lua:
   68-76) builds the node with one added step, aoc:v837:take_material_home, only for an entity whose AI holds both AOC
   step actions (mixed into stonehearth:ai_pack:backpack); animals, pets, travelers and MP get the stock node. The step
   has a no-op action that is always ready (priority 0) and the take-home action (priority 1) that is ready only with a
   plan. While a plan thinks the no-op waits up to WAIT_MS real time so the plan can win; a plan that cannot finish
   thinking never holds the meal or the bed. get_food reads the eat action's output through BACK(2) instead of PREV.
   A worker starts at most one take-home per COOLDOWN_S real seconds.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local V837 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v837'))
local _installed = false
local _c = { nodes_eat = 0, nodes_sleep = 0, nodes_stock = 0, mp = 0, plans = 0, waits = 0, starts = 0, packed = 0,
             items_packed = 0, delivered = 0, items_left = 0, err = 0,
             no_cooldown = 0, no_carrying = 0, no_backpack = 0, no_haul = 0, no_director = 0, no_near = 0,
             no_items = 0, no_storage = 0, no_asleep = 0, no_unlocated = 0 }
V837.counters = _c
V837.FAR = 48
V837.R = 8
V837.MAX_CANDIDATES = 12
V837.WAIT_MS = 3000
V837.COOLDOWN_S = 120
V837.TRIVIAL = 'aoc:actions:v837:take_material_home_trivial'
V837.TAKE = 'aoc:actions:v837:take_material_home'
V837.STEP = 'aoc:v837:take_material_home'
V837.EAT = 'stonehearth:actions:eat'
V837.SLEEP = 'stonehearth:actions:goto_sleep'
V837.PACK = 'stonehearth:ai_pack:backpack'

-- entity id -> { x, y, z, plan } for the two step actions of one think; only the current tick's table is kept, so a
-- worker that never plans again (dead, departed) does not keep its last plan's item and storage handles (V-874)
local _cache, _cache_t = {}, nil
local _cooldown = {}   -- entity id -> real time before which no new take-home starts; expired rows are pruned

-- the distance in blocks from loc to the player's nearest public storage (nil without one)
local function _storage_dist(inv, loc)
   local best = nil
   for _, s in pairs(inv:get_all_public_storage() or {}) do
      local p = s:is_valid() and radiant.entities.get_world_grid_location(s)
      if p then
         local dx, dy, dz = p.x - loc.x, p.y - loc.y, p.z - loc.z
         local d2 = dx * dx + dy * dy + dz * dz
         if not best or d2 < best then best = d2 end
      end
   end
   return best and math.sqrt(best)
end

-- whether a public storage stands within `far` blocks of loc; nil without any storage. It stops at the first one in reach:
-- the full walk asked every storage for its place for every citizen that got hungry or tired, and at a meal many do in
-- the same turn (Rhekholm, 16,300 stored items, 2026-12-24: a 170 ms server turn, almost all of it here)
local function _storage_within(inv, loc, far)
   local far2, any = far * far, nil
   for _, s in pairs(inv:get_all_public_storage() or {}) do
      local p = s:is_valid() and radiant.entities.get_world_grid_location(s)
      if p then
         local dx, dy, dz = p.x - loc.x, p.y - loc.y, p.z - loc.z
         if dx * dx + dy * dy + dz * dz < far2 then return true end
         any = false
      end
   end
   return any
end
V837._storage_dist, V837._storage_within = _storage_dist, _storage_within   -- test seam

local function _haul_enabled(entity)
   local wo = entity:get_component('stonehearth:work_order')
   local sv = wo and rawget(wo, '_sv')
   local refs = sv and sv.work_order_refs
   return refs ~= nil and (refs.haul or 0) > 0 and wo:is_work_order_enabled('haul')
end

-- V-964 census (v837_census only): what a refused departure carries, what its backpack holds, how far it is from storage
local _cc = { carry = 0, carry_restockable = 0, carry_covered = 0, carry_far = 0, bp = 0, bp_items = 0, bp_own = 0,
              near_lt16 = 0, near_16_31 = 0, near_32_47 = 0 }
local _carry_uris = {}
V837.census = false
V837.census_counters, V837.census_uris = _cc, _carry_uris

local function _restock_dir(entity)
   local player_id = radiant.entities.get_work_player_id(entity)
   local inv = player_id and stonehearth.inventory:get_inventory(player_id)
   local dir = inv and inv:get_restock_director(stonehearth.constants.inventory.restock_director.types.RESTOCK)
   return inv, dir
end

local function _census_carry(entity, item, loc)
   _cc.carry = _cc.carry + 1
   local uri = item:get_uri()
   _carry_uris[uri] = (_carry_uris[uri] or 0) + 1
   local inv, dir = _restock_dir(entity)
   local pred = dir and rawget(dir, '_is_restockable_predicate')
   if pred and stonehearth.ai:fast_call_filter_fn(pred, item) then _cc.carry_restockable = _cc.carry_restockable + 1 end
   local covered = dir and rawget(dir, '_covered_items')
   if covered and covered[item:get_id()] then _cc.carry_covered = _cc.carry_covered + 1 end
   local d = inv and _storage_dist(inv, loc)
   if d and d >= V837.FAR then _cc.carry_far = _cc.carry_far + 1 end
end

local function _census_backpack(entity, bp)
   _cc.bp = _cc.bp + 1
   for _ in pairs(bp.items or {}) do _cc.bp_items = _cc.bp_items + 1 end
   local _, dir = _restock_dir(entity)
   for _, e in pairs(dir and rawget(dir, '_errands') or {}) do
      if e.executor == entity then
         _cc.bp_own = _cc.bp_own + 1
         break
      end
   end
end

local function _census_near(d)
   if d < 16 then _cc.near_lt16 = _cc.near_lt16 + 1
   elseif d < 32 then _cc.near_16_31 = _cc.near_16_31 + 1
   else _cc.near_32_47 = _cc.near_32_47 + 1 end
end

local function _decide(ai, entity)
   local id = entity:get_id()
   local cd = _cooldown[id]
   if cd then
      if radiant.get_realtime() < cd then return nil, 'cooldown' end
      _cooldown[id] = nil
   end
   local cur = ai.CURRENT
   local loc = cur and cur.location
   if not loc then return nil, 'unlocated' end
   if cur.carrying then
      if V837.census then pcall(_census_carry, entity, cur.carrying, loc) end
      return nil, 'carrying'
   end
   local bp = cur.storage
   if not bp or bp.full or next(bp.items or {}) ~= nil then
      if V837.census and bp and next(bp.items or {}) ~= nil then pcall(_census_backpack, entity, bp) end
      return nil, 'backpack'
   end
   local obs = radiant.entities.get_observer(entity, 'stonehearth:observers:sleepiness')
   if obs and obs.is_asleep and obs:is_asleep() then return nil, 'asleep' end
   if not _haul_enabled(entity) then return nil, 'haul' end
   local player_id = radiant.entities.get_work_player_id(entity)
   local inv = player_id and stonehearth.inventory:get_inventory(player_id)
   local dir = inv and inv:get_restock_director(stonehearth.constants.inventory.restock_director.types.RESTOCK)
   local pred = dir and rawget(dir, '_is_restockable_predicate')
   if not pred then return nil, 'director' end
   -- V-952 (aoc/patches/v952_fetchhome.lua): the worker's own restock target within reach comes first, at any distance
   local own = V837.own_errand and V837.own_errand(entity, dir, inv, loc, player_id)
   if own then return own end
   if _storage_within(inv, loc, V837.FAR) ~= false then
      local d = V837.census and _storage_dist(inv, loc)
      if d then pcall(_census_near, d) end
      return nil, 'near'
   end
   local covered = rawget(dir, '_covered_items') or {}
   local R = V837.R
   local cube = Cube3(Point3(loc.x - R, loc.y - R, loc.z - R), Point3(loc.x + R + 1, loc.y + R + 1, loc.z + R + 1))
   local near = {}
   for iid, item in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if not covered[iid] and item:is_valid() and not inv:container_for(item)
            and stonehearth.ai:fast_call_filter_fn(pred, item)
            and stonehearth.ai:can_acquire_ai_lease(item, entity, player_id) then
         local p = radiant.entities.get_world_grid_location(item)
         if p then
            local dx, dy, dz = p.x - loc.x, p.y - loc.y, p.z - loc.z
            near[#near + 1] = { item = item, d2 = dx * dx + dy * dy + dz * dz, id = iid }
         end
      end
   end
   if #near == 0 then return nil, 'items' end
   table.sort(near, function(a, b) if a.d2 ~= b.d2 then return a.d2 < b.d2 end return a.id < b.id end)
   local storage, filter_fn
   for i = 1, math.min(#near, 4) do
      local tmp = {}
      storage, filter_fn = dir:_eval_item_for_restocking(near[i].item, true, tmp)
      if not storage then storage, filter_fn = dir:_eval_item_for_restocking(near[i].item, false, tmp) end
      if storage then break end
   end
   if not storage then return nil, 'storage' end
   local cands = {}
   for _, n in ipairs(near) do
      if #cands >= V837.MAX_CANDIDATES then break end
      if stonehearth.ai:fast_call_filter_fn(filter_fn, n.item) then cands[#cands + 1] = n.item end
   end
   if #cands == 0 then return nil, 'storage' end
   return { candidates = cands, storage = storage, filter_fn = filter_fn, owner_player_id = player_id, counter = V837 }
end

-- one decision per worker, think time and planned location: the no-op and the take-home action of the same step agree
function V837.plan(ai, entity)
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return nil
   end
   local loc = ai.CURRENT and ai.CURRENT.location
   local now = radiant.gamestate.now()
   if _cache_t ~= now then _cache, _cache_t = {}, now end
   local id = entity:get_id()
   local e = _cache[id]
   if e and loc and e.x == loc.x and e.y == loc.y and e.z == loc.z then return e.plan end
   local ok, plan, why = pcall(_decide, ai, entity)
   if not ok then
      _c.err = _c.err + 1
      plan = nil
   elseif plan then
      _c.plans = _c.plans + 1
   else
      local k = 'no_' .. tostring(why)
      if _c[k] then _c[k] = _c[k] + 1 end
   end
   _cache[id] = { x = loc and loc.x, y = loc and loc.y, z = loc and loc.z, plan = plan or false }
   return plan or nil
end

-- the no-op's wait in ms: WAIT_MS while the take-home action has a plan, else 0
function V837.trivial_wait_ms(ai, entity)
   if V837.plan(ai, entity) then
      _c.waits = _c.waits + 1
      return V837.WAIT_MS
   end
   return 0
end

function V837.on_start(entity)
   _c.starts = _c.starts + 1
   local now = radiant.get_realtime()
   -- expired rows go here, including those of workers that never plan again
   for id, t in pairs(_cooldown) do
      if t <= now then _cooldown[id] = nil end
   end
   _cooldown[entity:get_id()] = now + V837.COOLDOWN_S
end

-- test seam: the number of live cache and cooldown rows
function V837._rows()
   local a, b = 0, 0
   for _ in pairs(_cache) do a = a + 1 end
   for _ in pairs(_cooldown) do b = b + 1 end
   return a, b
end

local function _backpack_items(entity)
   local sc = entity and entity:is_valid() and entity:get_component('stonehearth:storage')
   return sc and sc:num_items() or 0
end

-- called through stonehearth:call_method (obj[method](obj, entity))
function V837:on_packed(entity)
   _c.packed = _c.packed + 1
   _c.items_packed = _c.items_packed + _backpack_items(entity)
end

function V837:on_delivered(entity)
   _c.delivered = _c.delivered + 1
   _c.items_left = _c.items_left + _backpack_items(entity)
end

local function _has_step(entity)
   local aic = entity and entity:get_component('stonehearth:ai')
   local rc = aic and rawget(aic, '_ref_counts')
   return rc ~= nil and rc:get_ref_count(V837.TRIVIAL) > 0 and rc:get_ref_count(V837.TAKE) > 0
end
V837._has_step = _has_step

local function _factory(alias, does)
   local f = radiant.mods.load_script(alias)
   assert(type(f) == 'table' and type(rawget(f, '_activity_sequence')) == 'table', alias .. ' is not a compound factory')
   local base = rawget(f, '_base_action')
   assert(type(base) == 'table' and base.does == does, alias .. ' does ' .. tostring(base and base.does))
   assert(rawget(f, 'instantiate_action') == nil and rawget(f, '_aoc_v837') == nil, alias .. ' already patched')
   local d = debug.getinfo(f.instantiate_action, 'S')
   assert(tostring(d.short_src):find('compound_action_factory', 1, true) and d.linedefined == 68 and d.lastlinedefined == 76,
      'instantiate_action is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   -- the full chunk name: short_src cuts long paths from the front
   local s = debug.getinfo(base.start_thinking, 'S')
   assert(tostring(s.source):find('stonehearth_ace', 1, true), alias .. ' is not the ACE action: ' .. tostring(s.source))
   return f, rawget(f, '_activity_sequence')
end

local function _keys(t)
   local k = {}
   for name in pairs(t or {}) do k[#k + 1] = name end
   table.sort(k)
   return table.concat(k, ',')
end

-- the exact ACE sequences (eat_action.lua:135-140, goto_sleep_action.lua:136-141)
local function _check_eat(seq)
   assert(#seq == 2 and seq[1].name == 'stonehearth:get_food' and seq[2].name == 'stonehearth:find_seat_and_eat',
      'eat sequence changed')
   assert(_keys(seq[1].args) == 'food_filter_fn,food_rating_fn', 'get_food arguments: ' .. _keys(seq[1].args))
   assert(_keys(seq[2].args) == '', 'find_seat_and_eat arguments: ' .. _keys(seq[2].args))
end

local function _check_sleep(seq)
   assert(#seq == 2 and seq[1].name == 'stonehearth:abort_on_event_triggered' and seq[2].name == 'stonehearth:sleep',
      'goto_sleep sequence changed')
   assert(_keys(seq[1].args) == 'event_name,source', 'abort step arguments: ' .. _keys(seq[1].args))
   assert(_keys(seq[2].args) == '', 'sleep arguments: ' .. _keys(seq[2].args))
end

local function _check_pack()
   local pack = radiant.resources.load_json(V837.PACK)
   local have = {}
   for _, a in ipairs(type(pack) == 'table' and pack.actions or {}) do have[a] = true end
   assert(have[V837.TRIVIAL] and have[V837.TAKE], 'step actions not in ' .. V837.PACK .. ' (mixinto missing)')
end

local function _wrap(f, seq2, counter)
   local orig = f.instantiate_action
   rawset(f, '_aoc_v837', true)
   rawset(f, 'instantiate_action', function(self, entity, debug_route, parent_node)
      if MPGate.latched() or not _has_step(entity) then
         _c.nodes_stock = _c.nodes_stock + 1
         return orig(self, entity, debug_route, parent_node)
      end
      _c[counter] = _c[counter] + 1
      return stonehearth.ai.create_compound_action_node(entity, debug_route, rawget(self, '_base_action'), seq2,
         rawget(self, '_think_output_placeholders'), parent_node, rawget(self, '_disable_preemption'))
   end)
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local svc = stonehearth.ai
   assert(type(svc) == 'table' and type(svc.create_activity) == 'function' and svc.BACK ~= nil
      and type(svc.create_compound_action_node) == 'function', 'AiService surface missing')
   local eat, eat_seq = _factory(V837.EAT, 'stonehearth:eat')
   local sleep, sleep_seq = _factory(V837.SLEEP, 'stonehearth:goto_sleep')
   _check_eat(eat_seq)
   _check_sleep(sleep_seq)
   _check_pack()
   local trivial = radiant.mods.load_script(V837.TRIVIAL)
   local take = radiant.mods.load_script(V837.TAKE)
   local take_base = type(take) == 'table' and rawget(take, '_base_action')
   assert(type(trivial) == 'table' and trivial.does == V837.STEP and type(take_base) == 'table' and take_base.does == V837.STEP,
      'step actions missing')
   local step = svc:create_activity(V837.STEP, {})
   local get_food = svc:create_activity('stonehearth:get_food', {
      food_filter_fn = svc.BACK(2).food_filter_fn,
      food_rating_fn = svc.BACK(2).food_rating_fn,
   })
   local eat2 = { step, get_food, eat_seq[2] }
   local sleep2 = { sleep_seq[1], step, sleep_seq[2] }
   rawset(trivial, '_aoc_v837', V837)
   rawset(take_base, '_aoc_v837', V837)
   _wrap(eat, eat2, 'nodes_eat')
   _wrap(sleep, sleep2, 'nodes_sleep')
end

function V837.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v837_fix', true) == false then
      log:always('PATCH v837_fix SKIPPED (kill switch mods.aoc.v837_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v837_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v837', _c) end)
   log:always('PATCH v837_fix INSTALLED (a hauling citizen leaving for food or sleep %d+ blocks from storage first takes restockable items within %d blocks to a storage that accepts them; MP keeps stock)',
      V837.FAR, V837.R)
   -- the summary row rides the census gate: normal play stays quiet
   if radiant.util.get_config('v837_census', false) ~= true then return end
   V837.census = true
   radiant.set_realtime_interval('v837 summary', 60000, function()
      pcall(function()
         if _c.plans + _c.starts + _c.no_carrying + _c.no_backpack + _c.no_near == 0 then return end
         log:always('V837FIX nodes_eat=%d nodes_sleep=%d nodes_stock=%d plans=%d waits=%d starts=%d packed=%d items_packed=%d delivered=%d items_left=%d no[cooldown=%d carrying=%d backpack=%d haul=%d near=%d items=%d storage=%d asleep=%d] mp=%d err=%d',
            _c.nodes_eat, _c.nodes_sleep, _c.nodes_stock, _c.plans, _c.waits, _c.starts, _c.packed, _c.items_packed,
            _c.delivered, _c.items_left, _c.no_cooldown, _c.no_carrying, _c.no_backpack, _c.no_haul, _c.no_near,
            _c.no_items, _c.no_storage, _c.no_asleep, _c.mp, _c.err)
         local top = {}
         for uri, n in pairs(_carry_uris) do top[#top + 1] = { uri = uri, n = n } end
         table.sort(top, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.uri < b.uri end)
         local parts = {}
         for i = 1, math.min(#top, 8) do parts[#parts + 1] = top[i].uri .. ':' .. top[i].n end
         -- V-964: carry = refused while carrying (restockable / covered by an errand / at least FAR from storage);
         -- backpack = refused with items in the backpack (own = executor of a restock errand); near = distance buckets
         log:always('V837CENSUS carry=%d restockable=%d covered=%d far=%d backpack=%d bp_items=%d bp_own=%d near[<16=%d 16-31=%d 32-47=%d] carried=[%s]',
            _cc.carry, _cc.carry_restockable, _cc.carry_covered, _cc.carry_far, _cc.bp, _cc.bp_items, _cc.bp_own,
            _cc.near_lt16, _cc.near_16_31, _cc.near_32_47, table.concat(parts, ' '))
      end)
   end)
end

return V837
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e1c9e65f
