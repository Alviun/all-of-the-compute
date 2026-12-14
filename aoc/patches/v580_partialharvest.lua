--[[
   V-580 (gate v580_fix, default ON since batch164 (C-720 rule 1); R580 FIX G-925; kill switch
   mods.aoc.v580_fix=false; P4, Alviun's gameplay decision 2026-09-11: a partially delivered
   AUTOMATIC harvest counts as complete and the undelivered remainder may be lost; a total
   refusal stays a failure). ACE's RenewableResourceNode placement
   (monkey_patches/ace_renewable_resource_node_component.lua:475-534) sends the optional loot
   (:489-500) and the base resource (:508-525) through two separate output calls. Either
   refusal sets `failed`, and :514 overwrites the loot representative with the base result, so
   a mixed outcome (loot delivered, base refused -- or the reverse) returns nil at :528-533
   although items were delivered: _do_spawn_resource (:242-244) then skips the depletion, the
   renew timer restarts (:229) and the node stays harvestable with its yield already handed out
   -- the next attempt delivers the same yield again.

   Fix: a wrapper on the live class's _place_spawned_items that takes ONLY the automatic
   no-spill invocation (harvester nil, spill_items false: auto_request_harvest :187 ->
   spawn_resource :225 -> _do_spawn_resource :240); every other invocation and multiplayer run
   the shipped body. The replica is :475-534 line for line except that each output result is
   read locally: whether the loot and the base attempt delivered anything and an existing
   delivered representative. Mixed outcome: the accumulated map and that representative are
   returned instead of nil (a refused base never erases the loot representative); both
   refused: nil as shipped (no depletion, the manual request follows); full success, base-only
   and an authored zero roll keep the shipped values. Roll count, URI quality/owner, output
   order, radii 1-3 and 0-2, the loot table's spawns in the output options (ACE 0.9.6.22,
   :491-494), the statistic (only with a harvester) and the visible errors are the shipped
   lines; depletion and renew stay in _do_spawn_resource/spawn_resource.

   One bounded `V580 DELIVERED #1` receipt the first time a natural mixed outcome is booked as
   complete; cell provenance (V580._cell_active or an instance marked _aoc_v580_cell) goes to
   cell_partials.
]]

local MPGate = require 'lib.mp_gate'
local RS = require 'lib.reseat'

local V580 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v580'))
local _installed = false
local _c = { calls = 0, delegated_manual = 0, delegated_mp = 0, full = 0, base_only = 0, zero_roll = 0, partial_loot_only = 0,
             partial_base_only = 0, partials = 0, cell_partials = 0, total_refusals = 0, delivered = 0 }
V580.counters = _c
V580._RS = RS   -- lib/reseat.lua, replaceable by the offline test
V580._cell_active = false

local SRC = 'ace_renewable_resource_node_component'
local LootTable, util   -- bound at install from the modules the ACE file requires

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

-- A consumer read only to prove the automatic call chain. A listed wrapper (lib/reseat.lua: Autoharvest's spawn_resource
-- runs its own listeners around the backup it calls with the same arguments and returns its result) keeps the chain when
-- its backup field holds the pinned body; anything else refuses with the drift message as before.
local function _pin_chain(C, field, lo, hi)
   local fn = C[field]
   if pcall(_pin, fn, field, lo, hi) then return fn, nil end
   local f, base, via = V580._RS.resolve(C, field, function(g) return (pcall(_pin, g, field, lo, hi)) end)
   if f and via then return base, via end
   return _pin(fn, field, lo, hi)
end

V580._pin_chain = _pin_chain   -- the cell guardreach asks it about the live class

local function _first(t)
   local k = next(t)
   return k ~= nil and t[k] or nil
end

-- The output helper's result: the two tables the shipped body indexes.
local function _result_shape(out, what)
   assert(type(out) == 'table' and type(out.spilled) == 'table' and type(out.succeeded) == 'table',
      'V580: radiant.entities.output_items returned an unknown shape for the ' .. what .. ' output')
   return out
end

-- Replica of _place_spawned_items (:475-534) for the automatic no-spill invocation. `self` is
-- the live component; the return contract is the shipped one (map + representative, or nil).
function V580._place(self, json, harvester, owner, location, will_destroy_entity, spill_items)
   _c.calls = _c.calls + 1
   local quality = radiant.entities.get_item_quality(self._entity)

   local spawned_items = {}
   local item
   local loot_attempted, loot_ok, base_attempted, base_ok = false, false, false, false
   local options = {
      owner = owner,
      inputs = harvester,
      output = self._entity,
      spill_fail_items = spill_items,
      add_spilled_to_inventory = not json.skip_owner_inventory,
   }

   if json.resource_loot_table then
      local filter_args = self._loot_table_filter_args or (self._loot_table_filter_script and util.get_current_conditions_loot_table_filter_args())
      local uris, spawns = LootTable(json.resource_loot_table, quality, self._loot_table_filter_script, filter_args):roll_loot()
      if spawns then
         options.spawns = spawns
      end
      if next(uris) then
         loot_attempted = true
         self:_modify_harvest_amounts(harvester, uris)
         local output_items = _result_shape(radiant.entities.output_items(uris, location, 1, 3, options), 'loot')
         spawned_items = output_items.spilled
         local rep = _first(spawned_items) or _first(output_items.succeeded)
         if rep then
            loot_ok = true
            item = rep
         end
      end
   end

   local resource = json.resource
   if resource then
      base_attempted = true
      local uris = {[json.resource] = {[quality] = 1}}
      self:_modify_harvest_amounts(harvester, uris)
      local items = _result_shape(radiant.entities.output_items(uris, location, 0, 2, options), 'base')
      local base = _first(items.spilled) or _first(items.succeeded)
      if base then
         -- only place it in a specific place if it wasn't pushed into an input
         if will_destroy_entity and radiant.entities.get_world_grid_location(base) then
            radiant.terrain.place_entity_at_exact_location(base, location)
         end
         spawned_items[base:get_id()] = base
         base_ok = true
         item = base   -- as shipped: a delivered base resource is the representative
      end
      -- V-580: a refused base leaves the loot representative in place (shipped :514 cleared it)
   end

   local attempted = loot_attempted or base_attempted
   if attempted and not loot_ok and not base_ok then
      _c.total_refusals = _c.total_refusals + 1
      return nil   -- total refusal: the shipped nil; nothing is depleted, the manual request follows
   end
   if not attempted then
      _c.zero_roll = _c.zero_roll + 1
   elseif loot_attempted and base_attempted and loot_ok and base_ok then
      _c.full = _c.full + 1
   elseif not loot_attempted and base_ok then
      _c.base_only = _c.base_only + 1
   else
      -- a mixed outcome: delivered items are booked as the harvest (Alviun 2026-09-11)
      if loot_ok and base_attempted and not base_ok then
         _c.partial_loot_only = _c.partial_loot_only + 1
      elseif base_ok and loot_attempted and not loot_ok then
         _c.partial_base_only = _c.partial_base_only + 1
      end
      if V580._cell_active or self._aoc_v580_cell == true then
         _c.cell_partials = _c.cell_partials + 1
      else
         _c.partials = _c.partials + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V580 DELIVERED #1 a partially delivered automatic harvest of %s is booked as complete (loot %s, base %s); the shipped body returned nil and left the node harvestable with its yield already out',
               tostring(self._entity), loot_ok and 'delivered' or (loot_attempted and 'refused' or 'none'), base_ok and 'delivered' or (base_attempted and 'refused' or 'none'))
         end
      end
   end

   if harvester and json.harvest_statistic_name then
      harvester:add_component('stonehearth_ace:statistics'):increment_stat('resource_harvest', json.harvest_statistic_name)
   end
   return spawned_items, item
end

-- Wraps _place_spawned_items on the live class; exposed for the offline test.
function V580._wrap(C, loot_table, ace_util)
   assert(type(C) == 'table', 'RenewableResourceNodeComponent missing')
   assert(rawget(C, '_aoc_v580') == nil, 'already patched')
   assert(type(loot_table) == 'table' or type(loot_table) == 'function', 'LootTable dependency missing')
   assert(type(ace_util) == 'table' and type(ace_util.get_current_conditions_loot_table_filter_args) == 'function', 'ACE util dependency missing')
   -- ACE 0.9.6.22, or 0.9.6.22b where set_custom_model_variant (Bluebell) came in at :295 and moved the two functions
   -- below it ten lines down with their text unchanged, or 0.9.6.22c where the attributes block left activate and moved
   -- every function from auto_request_harvest on seven lines up, text unchanged (research/ace22c_port_20261201); one
   -- version for all five spans, never a mix
   local d = debug.getinfo(C._place_spawned_items or function() end, 'S')
   local v
   if d.linedefined == 478 then
      v = { 478, 537, 539, 545, 218, 226, 228, 273, 171, 209 }
   elseif d.linedefined == 485 then
      v = { 485, 544, 546, 552, 225, 233, 235, 280, 178, 216 }
   else
      v = { 475, 534, 536, 542, 225, 233, 235, 280, 178, 216 }
   end
   local old = _pin(C._place_spawned_items, '_place_spawned_items', v[1], v[2])
   -- The consumers the replica relies on, in the shapes it was written against.
   local _, via = _pin_chain(C, 'spawn_resource', v[5], v[6])
   V580._via = via
   _pin(C._do_spawn_resource, '_do_spawn_resource', v[7], v[8])
   _pin(C._modify_harvest_amounts, '_modify_harvest_amounts', v[3], v[4])
   _pin(C.auto_request_harvest, 'auto_request_harvest', v[9], v[10])
   assert(type(radiant.entities.output_items) == 'function', 'radiant.entities.output_items missing')
   LootTable, util = loot_table, ace_util
   C._aoc_v580 = true
   C._aoc_v580_old = old
   C._place_spawned_items = function(self, json, harvester, owner, location, will_destroy_entity, spill_items)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, json, harvester, owner, location, will_destroy_entity, spill_items)
      end
      if harvester ~= nil or spill_items ~= false then
         -- a manual harvest, a seasonal drop or a spilling call: the shipped body
         _c.delegated_manual = _c.delegated_manual + 1
         return old(self, json, harvester, owner, location, will_destroy_entity, spill_items)
      end
      return V580._place(self, json, harvester, owner, location, will_destroy_entity, spill_items)
   end
end

local function _install()
   local C = require 'stonehearth.components.renewable_resource_node.renewable_resource_node_component'
   local loot_table = require 'stonehearth.lib.loot_table.loot_table'
   local ace_util = require 'stonehearth_ace.lib.util'
   V580._wrap(C, loot_table, ace_util)
   local d = debug.getinfo(radiant.entities.output_items, 'S')
   return _basename(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

function V580.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v580_fix', true) ~= true then
      log:always('PATCH v580_fix SKIPPED (kill switch mods.aoc.v580_fix=false)')
      return
   end
   local ok, res = pcall(_install)
   local under = ''
   if ok and V580._via then under = '; spawn_resource under ' .. tostring(V580._via.mod) .. '\'s wrapper, its backup the pinned body' end
   log:always('PATCH v580_fix %s', ok and ('INSTALLED (automatic renewable harvest: a mixed loot/base outcome is booked as complete with its delivered representative; total refusal stays nil; manual/spilling calls and MP run the shipped body; output helper ' .. tostring(res) .. under .. ')') or ('SKIPPED err=' .. tostring(res)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v580', _c) end)
   end
end

return V580
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 21d513ad
