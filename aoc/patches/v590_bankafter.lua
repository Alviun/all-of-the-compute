--[[
   V-590 (gate v590_fix, default ON since the fix + control cell pairs (C-720 rule 1); kill switch
   mods.aoc.v590_fix=false; P4): ACE's DropOffBuildingMaterial:run
   (ai/actions/fabrication/drop_off_building_material.lua:11-29) banks the carried material into the
   building (try_bank_resource :19 -> ace_building.lua:180-224 mutates _banked_resources,
   resource_cost, quality and marks/notifies) BEFORE the interruptible putdown effect (:26) and
   destroys the item only afterwards (:28). When the effect is interrupted (the compound aborts on
   stonehearth_ace:building_paused, collect_building_material.lua:81-84, or any other stop), the
   building has booked material it never received while the hearthling still carries the item:
   the retry banks the same item again (bank 20 / cost 80 for ten delivered).

   Fix: a wrapper on the live action class's run (MPGate.latched() first -> shipped) whose body is
   the shipped :11-29 with the commit moved behind the effect: before the yield the carried item
   and the still-required material are only CHECKED (the read the bank makes at :182-188, no
   mutation); the effect runs; afterwards the same living building, the same building component,
   the same delivery target, exactly the same carrying (valid) and the current material key are
   revalidated, then try_bank_resource and destroy_entity run without a yield between them. A
   refused bank leaves the item carried (abort, as shipped); a changed identity aborts without
   banking. No pcall spans the yield, no rollback, no replay. `stop` on an action that is still
   before its commit books the interruption as the outcome the shipped body would have banked.

   V-1266 (gate v1266_fix, default on, inside V-590): the shipped lines :23-25 read the building's delivery entity
   and ask for its location. ACE clears that entity when the building stops taking deliveries
   (ace_building.lua:63-66), and the location read then raises in radiant/modules/entities.lua:374 (player
   diagnostics 7cb91b40, 0.97.6), in the shipped body after the material was already banked. Here nothing is banked
   yet, so a missing or invalid delivery entity is a plain abort and the item stays carried.

   One bounded `V590 DELIVERED #1` receipt the first time a natural interruption stops the run
   before its commit (the shipped body had already banked the still-carried item); cell provenance
   (V590._cell_active or an instance marked _aoc_v590_cell) goes to cell_interrupted.
]]

local MPGate = require 'lib.mp_gate'

local V590 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v590'))
local _installed = false
local _c = { runs = 0, delegated_mp = 0, no_building = 0, not_required = 0, no_item = 0, effects = 0, revalidation_aborts = 0,
             bank_refused = 0, banked = 0, consumed = 0, interrupted_unbanked = 0, cell_interrupted = 0, delivered = 0, no_target = 0 }
V590.counters = _c
V590._cell_active = false
V590._abort_no_target = true   -- V-1266; install reads mods.aoc.v1266_fix

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, src, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == src and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- The read try_bank_resource makes before it mutates (:182-188): the material key (an entity id
-- resolves through the building's registration) and whether the building still requires it.
function V590._required(building_comp, material)
   if radiant.util.is_number(material) then
      material = building_comp._registered_materials_by_entity[material]
   end
   local cost = building_comp._sv and building_comp._sv.resource_cost
   return material ~= nil and cost ~= nil and cost[material] ~= nil, material
end

-- Replica of run (:11-29) with the commit behind the effect.
function V590._run(self, ai, entity, args)
   _c.runs = _c.runs + 1
   local building = args.building
   local building_comp = building:get_component('stonehearth:build2:building')
   if not building_comp then
      _c.no_building = _c.no_building + 1
      ai:abort('no building!')
   end

   -- verify that the carried item exists and has a material needed by the building (checked, not banked)
   local item = radiant.entities.get_carrying(entity)
   local required, key = V590._required(building_comp, args.material)
   if not item then
      _c.no_item = _c.no_item + 1
      ai:abort('no carried resource or can no longer be banked')
   end
   if not required then
      _c.not_required = _c.not_required + 1
      ai:abort('no carried resource or can no longer be banked')
   end

   local container = building_comp:get_resource_delivery_entity()
   -- V-1266: no delivery point any more. The shipped lines below would raise on it; nothing is banked yet.
   if V590._abort_no_target and (container == nil or not container:is_valid()) then
      _c.no_target = _c.no_target + 1
      ai:abort('the building has no delivery point any more')
   end
   radiant.entities.turn_to_face(entity, container)
   local container_location = radiant.entities.get_world_grid_location(container)
   self._aoc_v590_pending = { building = building, item = item }
   _c.effects = _c.effects + 1
   ai:execute('stonehearth:run_putdown_effect', { location = container_location })
   self._aoc_v590_pending = nil

   -- After the yield: the same living building and component, the same delivery target, exactly
   -- the same valid carrying and the current material key may commit.
   local same_component = building:is_valid() and building:get_component('stonehearth:build2:building') == building_comp
   if not same_component then
      _c.revalidation_aborts = _c.revalidation_aborts + 1
      ai:abort('building changed while dropping off')
   end
   if building_comp:get_resource_delivery_entity() ~= container then
      _c.revalidation_aborts = _c.revalidation_aborts + 1
      ai:abort('delivery target changed while dropping off')
   end
   local carried = radiant.entities.get_carrying(entity)
   if carried ~= item or not item:is_valid() then
      _c.revalidation_aborts = _c.revalidation_aborts + 1
      ai:abort('carrying changed while dropping off')
   end
   local still_required, key_now = V590._required(building_comp, args.material)
   if not still_required or key_now ~= key then
      _c.revalidation_aborts = _c.revalidation_aborts + 1
      ai:abort('material no longer required while dropping off')
   end

   -- bank and consume without a yield between them; a refused bank leaves the item carried
   if not building_comp:try_bank_resource(item, args.material) then
      _c.bank_refused = _c.bank_refused + 1
      ai:abort('no carried resource or can no longer be banked')
   end
   _c.banked = _c.banked + 1
   radiant.entities.destroy_entity(item)
   _c.consumed = _c.consumed + 1
end

-- stop before the commit: the interruption the shipped body would already have banked.
function V590._stop(self, ai, entity, args)
   local pending = self._aoc_v590_pending
   self._aoc_v590_pending = nil
   if pending then
      _c.interrupted_unbanked = _c.interrupted_unbanked + 1
      if V590._cell_active or self._aoc_v590_cell == true then
         _c.cell_interrupted = _c.cell_interrupted + 1
      elseif _c.delivered == 0 then
         _c.delivered = 1
         log:always('V590 DELIVERED #1 a building material drop-off was interrupted during its putdown effect; the item %s stays carried and unbanked for %s (the shipped body had already banked it)', tostring(pending.item), tostring(pending.building))
      end
   end
end

-- Wraps run/stop on the live action class; exposed for the offline test. `B` is the building
-- class whose bank the replica relies on.
function V590._wrap(C, B)
   assert(type(C) == 'table', 'DropOffBuildingMaterial missing')
   assert(rawget(C, '_aoc_v590') == nil, 'already patched')
   local old_run = _pin(C.run, 'run', 'drop_off_building_material', 11, 29)
   assert(rawget(C, 'stop') == nil, 'DropOffBuildingMaterial gained a stop; shape unknown')
   _pin(B.try_bank_resource, 'try_bank_resource', 'ace_building', 180, 224)
   assert(type(B.get_resource_delivery_entity) == 'function', 'get_resource_delivery_entity missing')
   assert(type(radiant.util.is_number) == 'function', 'radiant.util.is_number missing')
   C._aoc_v590 = true
   C._aoc_v590_old = { run = old_run }
   C.run = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_run(self, ai, entity, args)
      end
      return V590._run(self, ai, entity, args)
   end
   C.stop = function(self, ai, entity, args)
      V590._stop(self, ai, entity, args)
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth_ace.ai.actions.fabrication.drop_off_building_material')
   local B = radiant.mods.require('stonehearth.components.building2.building')
   V590._wrap(C, B)
end

function V590.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v590_fix', true) == false then
      log:always('PATCH v590_fix SKIPPED (kill switch mods.aoc.v590_fix=false)')
      log:always('PATCH v1266_fix SKIPPED (it runs inside v590_fix, which is off)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v590_fix %s', ok and 'INSTALLED (building material is banked and consumed after the putdown effect on the revalidated building/target/carrying; an interrupted effect leaves the item carried and unbanked; MP runs the shipped body)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v590', _c) end)
      V590._abort_no_target = radiant.util.get_config('v1266_fix', true) ~= false
      log:always('PATCH v1266_fix %s', V590._abort_no_target
         and 'INSTALLED (a material drop-off at a building whose delivery point is gone aborts instead of raising; nothing is banked)'
         or 'SKIPPED (kill switch mods.aoc.v1266_fix=false)')
   else
      log:always('PATCH v1266_fix SKIPPED (it runs inside v590_fix, which did not install)')
   end
end

return V590
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 75e4c411
