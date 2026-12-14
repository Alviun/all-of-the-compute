--[[
   V-579 (gate v579_fix, default ON since batch164 (C-720 rule 1); R579 FIX G-925; kill switch
   mods.aoc.v579_fix=false; P4, Alviun's gameplay decision 2026-09-11: a partially delivered
   AUTOMATIC harvest counts as complete and the remainder may be lost; a total refusal stays a
   failure). ACE's ResourceNode automatic harvest (monkey_patches/ace_resource_node_component.lua
   auto_request_harvest :84-122) calls spawn_resource(nil, location, player_id, false) at :96 and
   treats a truthy return as success -- but spawn_resource (:147-220) returns nothing, so the
   automatic attempt always falls through to a manual request after it already consumed the
   durability (:210) and possibly killed the node (:216); with a nil harvester and a
   harvest_statistic_name the last durability indexes nil at :214. _place_spawned_items
   (:222-259) reads only the success map: item_io.try_output (:82-85) destroys refused items and
   clears `failed`, so an empty result cannot tell a refused output from a legitimate zero roll,
   and the node is consumed either way.

   Fix: a wrapper on the live class's spawn_resource that takes ONLY the automatic no-spill
   invocation (harvester nil, spill_items false); manual harvests, spilling calls and
   multiplayer run the shipped body. The replica keeps :147-220 line for line on that path with
   these ownership changes: the requested output is counted from the rolled URIs BEFORE the
   output call (no extra roll, no shared radiant.entities slot) and the delivered items from the
   helper's succeeded/spilled maps; a requested-but-undelivered attempt (total refusal) consumes
   nothing and returns nil (the shipped manual request follows); a partial or full delivery and
   an authored zero roll consume the durability once as shipped and return an explicit truthy
   result to the automatic caller (the delivered representative, or `true` for a zero roll); the
   nil harvester never indexes the statistic. A non-empty pile mutates in harvest_once before
   any output (:134), so until its receipt is bound the automatic path leaves the pile to the
   manual harvest (nil, nothing mutated). RNG, quality/owner, output order and radii, the
   loot table's spawns (ACE 0.9.6.22, :240-243: handed to the output call in its options, so a
   roll of spawns without items still makes that call), the spawn effect, kill and mark_changed
   are the shipped lines.

   One bounded `V579 DELIVERED #1` receipt the first time a natural automatic attempt is
   settled by the explicit result (partial or zero roll booked, or a refusal that left the
   durability intact); cell provenance (V579._cell_active or an instance marked
   _aoc_v579_cell) goes to cell_settled.
]]

local MPGate = require 'lib.mp_gate'

local V579 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v579'))
local _installed = false
local _c = { calls = 0, delegated_manual = 0, delegated_mp = 0, pile_deferred = 0, full = 0, partial = 0, zero_roll = 0,
             total_refusals = 0, killed = 0, settled = 0, cell_settled = 0, delivered = 0 }
V579.counters = _c
V579._cell_active = false
V579._last = nil   -- harness view of the last automatic result: { requested, delivered, status }

local SRC = 'ace_resource_node_component'
local LootTable, util

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == SRC and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- The rolled request, counted the way spawn_items interprets it (a number or a quality map).
local function _count_uris(uris)
   local n = 0
   for _, detail in pairs(uris or {}) do
      if type(detail) == 'number' then
         n = n + detail
      elseif type(detail) == 'table' then
         for _, quantity in pairs(detail) do n = n + (tonumber(quantity) or 0) end
      end
   end
   return n
end

local function _collect(out, into, what)
   assert(type(out) == 'table' and type(out.succeeded) == 'table' and type(out.spilled) == 'table',
      'V579: radiant.entities.output_items returned an unknown shape for the ' .. what .. ' output')
   local n = 0
   for id, item in pairs(out.succeeded) do into[id] = item; n = n + 1 end
   for id, item in pairs(out.spilled) do into[id] = item; n = n + 1 end
   return n
end

-- Replica of _place_spawned_items (:222-259) that also returns the requested and delivered counts.
function V579._place(self, harvester, location, owner, spill_items)
   local json = radiant.entities.get_json(self)
   if not json then
      return {}, 0, 0
   end
   local quality = radiant.entities.get_item_quality(self._entity)
   local options = {
      owner = owner,
      inputs = harvester,
      output = self._entity,
      spill_fail_items = spill_items,
      add_spilled_to_inventory = not json.skip_owner_inventory,
   }
   local spawned_items, requested, delivered = {}, 0, 0
   if json.resource_loot_table then
      local filter_args = self._loot_table_filter_args or (self._loot_table_filter_script and util.get_current_conditions_loot_table_filter_args())
      local uris, spawns = LootTable(json.resource_loot_table, quality, self._loot_table_filter_script, filter_args):roll_loot()
      if spawns then
         options.spawns = spawns
      end
      requested = requested + _count_uris(uris)   -- read before the helper can destroy a refused item
      if next(uris) or (spawns and next(spawns)) then   -- the output call is also what spawns the roll's spawns
         delivered = delivered + _collect(radiant.entities.output_items(uris, location, 1, 3, options), spawned_items, 'loot')
      end
   end
   local resource = json.resource
   if resource then
      local uris = {[json.resource] = {[quality] = 1}}
      requested = requested + 1
      delivered = delivered + _collect(radiant.entities.output_items(uris, location, 0, 4, options), spawned_items, 'base')
   end
   return spawned_items, requested, delivered
end

local function _first(t)
   local k = next(t)
   return k ~= nil and t[k] or nil
end

-- Replica of spawn_resource (:147-220) for the automatic no-spill invocation.
function V579._spawn(self, harvester_entity, collect_location, owner_player_id, spill_items)
   _c.calls = _c.calls + 1
   local durability_to_consume = 1
   local player_id = owner_player_id or (harvester_entity and radiant.entities.get_player_id(harvester_entity))
   spill_items = spill_items ~= false

   local pile_comp = self._entity:get_component('stonehearth_ace:pile')
   if pile_comp and not pile_comp:is_empty() then
      -- V-579: harvest_once (:134) consumes the pile before any output can be refused; the
      -- automatic path leaves a stocked pile to the manual harvest until that receipt is bound.
      _c.pile_deferred = _c.pile_deferred + 1
      V579._last = { requested = 0, delivered = 0, status = 'pile_deferred' }
      return nil
   end
   -- if the pile comp was empty at the start of this, it's because it wasn't initialized properly
   -- so just use normal resource spawning, and don't consider whether the pile is empty for destroying
   if pile_comp then
      durability_to_consume = pile_comp:get_harvest_rate()
      pile_comp = nil
   end
   local spawned_resources, requested, delivered = {}, 0, 0
   for i = 1, durability_to_consume do
      local items, req, del = V579._place(self, harvester_entity, collect_location, player_id, spill_items)
      radiant.append_map(spawned_resources, items)
      requested = requested + req
      delivered = delivered + del
   end
   -- the vitality bonus (:168-187) and the gather event (:190-197) need a harvester: none on this path

   if requested > 0 and delivered == 0 then
      -- total refusal: nothing was delivered, nothing is consumed; the caller requests a manual harvest
      _c.total_refusals = _c.total_refusals + 1
      V579._last = { requested = requested, delivered = 0, status = 'refused' }
      V579._settle(self, 'refused', requested, delivered)
      return nil
   end

   local json = self._json
   if json.resource_spawn_effect then
      local proxy = radiant.entities.create_entity('stonehearth:object:transient', { debug_text = 'spawn effect effect anchor' })
      local location = radiant.entities.get_world_grid_location(self._entity)
      radiant.terrain.place_entity_at_exact_location(proxy, location)
      local effect = radiant.effects.run_effect(proxy, json.resource_spawn_effect)
      effect:set_finished_cb(function()
         radiant.entities.destroy_entity(proxy)
      end)
   end

   self._sv.durability = self._sv.durability - durability_to_consume

   if self._sv.durability <= 0 or (pile_comp and pile_comp:is_empty()) then
      if json.harvest_statistic_name and harvester_entity then   -- V-579: the automatic path has no worker to credit
         harvester_entity:add_component('stonehearth_ace:statistics'):increment_stat('resource_harvest', json.harvest_statistic_name)
      end
      _c.killed = _c.killed + 1
      radiant.entities.kill_entity(self._entity, {source_id = player_id})
   end

   self.__saved_variables:mark_changed()

   local status
   if requested == 0 then
      status = 'zero_roll'
      _c.zero_roll = _c.zero_roll + 1
   elseif delivered < requested then
      status = 'partial'
      _c.partial = _c.partial + 1
   else
      status = 'full'
      _c.full = _c.full + 1
   end
   V579._last = { requested = requested, delivered = delivered, status = status }
   if status ~= 'full' then
      V579._settle(self, status, requested, delivered)
   end
   -- the explicit result for the automatic caller (:96-100 tests truthiness): a delivered
   -- representative, or true for a legitimate zero roll
   return _first(spawned_resources) or true
end

-- A settled automatic outcome the shipped body could not express (refusal kept the durability,
-- partial or zero roll booked as complete): receipt once, cell provenance separate.
function V579._settle(self, status, requested, delivered)
   if V579._cell_active or self._aoc_v579_cell == true then
      _c.cell_settled = _c.cell_settled + 1
      return
   end
   _c.settled = _c.settled + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V579 DELIVERED #1 automatic harvest of %s settled as %s (requested %d, delivered %d): the shipped path consumed the node without a result and requested a manual harvest anyway',
         tostring(self._entity), tostring(status), requested, delivered)
   end
end

-- Wraps spawn_resource on the live class; exposed for the offline test.
function V579._wrap(C, loot_table, ace_util)
   assert(type(C) == 'table', 'ResourceNodeComponent missing')
   assert(rawget(C, '_aoc_v579') == nil, 'already patched')
   assert(type(loot_table) == 'table' or type(loot_table) == 'function', 'LootTable dependency missing')
   assert(type(ace_util) == 'table' and type(ace_util.get_current_conditions_loot_table_filter_args) == 'function', 'ACE util dependency missing')
   local old = _pin(C.spawn_resource, 'spawn_resource', 147, 220)
   _pin(C._place_spawned_items, '_place_spawned_items', 222, 259)
   _pin(C.auto_request_harvest, 'auto_request_harvest', 84, 122)
   _pin(C._place_reclaimed_items, '_place_reclaimed_items', 133, 143)
   assert(type(radiant.entities.output_items) == 'function', 'radiant.entities.output_items missing')
   assert(type(radiant.append_map) == 'function', 'radiant.append_map missing')
   LootTable, util = loot_table, ace_util
   C._aoc_v579 = true
   C._aoc_v579_old = old
   C.spawn_resource = function(self, harvester_entity, collect_location, owner_player_id, spill_items)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, harvester_entity, collect_location, owner_player_id, spill_items)
      end
      if harvester_entity ~= nil or spill_items ~= false then
         _c.delegated_manual = _c.delegated_manual + 1
         return old(self, harvester_entity, collect_location, owner_player_id, spill_items)
      end
      return V579._spawn(self, harvester_entity, collect_location, owner_player_id, spill_items)
   end
end

local function _install()
   local C = require 'stonehearth.components.resource_node.resource_node_component'
   local loot_table = require 'stonehearth.lib.loot_table.loot_table'
   local ace_util = require 'stonehearth_ace.lib.util'
   V579._wrap(C, loot_table, ace_util)
   local d = debug.getinfo(radiant.entities.output_items, 'S')
   return _basename(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

function V579.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v579_fix', true) ~= true then
      log:always('PATCH v579_fix SKIPPED (kill switch mods.aoc.v579_fix=false)')
      return
   end
   local ok, res = pcall(_install)
   log:always('PATCH v579_fix %s', ok and ('INSTALLED (automatic resource-node harvest: explicit result to the caller, refusal leaves the durability, partial/zero roll booked as complete, stocked pile left to the manual harvest, nil worker never credited; manual/spilling calls and MP run the shipped body; output helper ' .. tostring(res) .. ')') or ('SKIPPED err=' .. tostring(res)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v579', _c) end)
   end
end

return V579
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b22856d1
