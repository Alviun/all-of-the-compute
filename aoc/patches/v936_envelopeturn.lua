--[[
   V-936 A turned item is checked against a building under construction in the shape it is placed in (gate v936_fix,
   default on; kill switch mods.aoc.v936_fix=false). Alviun 2026-11-01: picket fence gates he placed ended up lying on
   the ground as items.

   ACE's place_carrying_on_structure_adjacent run (ace_place_carrying_on_structure_adjacent_action.lua:5-108; stock
   :21-115 has the same lines) refuses to place an item whose collision shape overlaps a building envelope (the space a
   building under construction claims, building.lua:869-874): it destroys the ghost and aborts, and the carried item is
   then dropped where the hearthling stands. The shape it tests is the root's local region only translated to the
   target (:34-41) -- not turned. The client's placement filter tests the turned shape (ace_item_placer.lua:297-306), so
   a gate (5 wide, 1 deep) turned 90 degrees next to a building site is accepted by the cursor and refused by the
   worker. In Alviun's town a gate turned 90 degrees beside a pasture was refused (envelope=1) while the turned
   footprint touched nothing (cell gatediag, 2026-11-01).

   Fix: a replica of the run (MPGate.latched() first -> shipped) whose envelope test uses the region turned and placed
   exactly like the ghost the worker places into (radiant.entities.local_to_world on the ghost, which stands at the
   target with the target rotation: entity_forms_lib.lua:199-200) -- the same shape the client tested. Everything else
   is the shipped body line for line: the checks, the abort texts, the effect, remove_carrying, the root-in-world
   abort, parenting, position, rotation, gravity, the events and the ghost's destruction last. A ghost without a world
   position falls back to the shipped translated region.

   V-1128 A placement whose item or structure went away while the placement effect played ends in an abort (gate
   v1128_fix, default on; kill switch mods.aoc.v1128_fix=false; the guard sits in this replica, so it needs v936_fix).
   From the voluntary diagnostics, 2026-11-13 (0.96.8): "radiant/lib/check.lua:39: assertion failed!" with the stack
   check.lua:8 is_entity <- radiant/modules/entities.lua:180 add_child <- this file's add_child line.

   The run asserts that the item's root form is valid (:55) and that the structure it goes onto exists (:27-31; stock
   :43-47) before its two effects (:63-64) and never after them. add_child (:80; entities.lua:175-198) checks the
   parent at entities.lua:179 and the child at :180:
     - the root form destroyed during the effects (its iconic form goes with it, stonehearth_common.lua:38-59) fails
       the child check: the stack in the player's log. What destroyed the item is not known;
     - the structure destroyed during the effects fails the parent check after remove_carrying (:67) has emptied the
       hands: the item is neither carried nor placed. A structure taken out of the world raises at the position (:82).
       Not seen in a log; the same hole.

   Fix: after the effects and before remove_carrying the replica asks both questions again. Item gone: abort, the
   ghost stays for the next item. Structure gone: the run ends the way :27-31 do (unprotect and destroy the ghost,
   abort with the shipped text) and the item stays in the hands. Left to the shipped lines: an item that is parented
   to the terrain instead of the structure (:76-79), a root form that is already in the world (:69-73, its own abort)
   and a question that cannot be answered.
]]

local MPGate = require 'lib.mp_gate'

local V936 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v936'))
local _installed = false
local _guard = false   -- V-1128's check after the effects; armed at install
local _c = { runs = 0, delegated_mp = 0, turned_checks = 0, fallback = 0, refused = 0, shipped_would_refuse = 0, placed = 0,
             delivered = 0, gone_item = 0, gone_structure = 0, gone_faults = 0, gone_delivered = 0 }
V936.counters = _c
V936._cell_active = false
V936.PIN = { 'stonehearth_ace/monkey_patches/ace_place_carrying_on_structure_adjacent_action.lua', 5, 108, '7e26b0c2:4989' }

-- Seam for the offline test.
V936._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   envelopes = function(region_w)
      return radiant.terrain.get_entities_in_region(region_w, function(e)
         return e:get_uri() == 'stonehearth:build2:entities:envelope'
      end)
   end,
   -- the region as the ghost stands: turned and placed, or nil when the ghost has no world position
   on_ghost = function(region, ghost)
      if not radiant.entities.get_world_grid_location(ghost) then return nil end
      return radiant.entities.local_to_world(region, ghost)
   end,
}

-- The shipped body: file, first and last line and a hash of its code.
local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V936._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- The envelope test (:33-52) with the shape the item takes at the target. Returns true when the item must be refused,
-- plus whether the shipped (untranslated-only) test would have refused it.
function V936.in_envelope(options, root_entity, ghost)
   if options.ignore_envelope then return false, false end
   local rcs = root_entity:get('region_collision_shape')
   local bregion = rcs and rcs:get_region()
   if not bregion then return false, false end
   local shipped = not radiant.empty(V936._deps.envelopes(bregion:get():translated(options.location)))
   local region_w = V936._deps.on_ghost(bregion:get(), ghost)
   if region_w then
      _c.turned_checks = _c.turned_checks + 1
   else
      _c.fallback = _c.fallback + 1
      return shipped, shipped
   end
   return not radiant.empty(V936._deps.envelopes(region_w)), shipped
end

-- V-1128: what the shipped lines after the effects would raise on. 'item': the root form is no longer valid (add_child's
-- child check). 'structure': the entity the item is parented to (:75-80) fails the check of :27; not for an item
-- parented to the terrain (:76-79) or a root form already in the world (:69-73 abort before the parenting). nil: neither.
function V936.gone_after_effects(options, root_entity)
   if not root_entity:is_valid() then return 'item' end
   local structure = options.structure
   if structure and structure:is_valid() and radiant.entities.get_world_location(structure) then return nil end
   local entity_forms = root_entity:get_component('stonehearth:entity_forms')
   if entity_forms and entity_forms:must_parent_to_terrain() then return nil end
   if radiant.entities.exists_in_world(root_entity) then return nil end
   return 'structure'
end

-- Replica of ACE's run (:5-108); the envelope region differs and V-1128's check after the effects is added.
function V936._run(self, ai, entity, args)
   _c.runs = _c.runs + 1
   local ghost = args.ghost
   local ghost_comp = ghost:get_component('stonehearth:ghost_form')
   local options = ghost_comp:get_placement_info()
   if not options or not options.location or not radiant.util.is_a(options.location, _radiant.csg.Point3) then
      ai:abort('placement cancelled before arriving?')
   end

   local carrying = radiant.entities.get_carrying(entity)
   if not carrying then
      ai:abort('Not actually carrying anything.')  -- Observed in the wild, but no clear repro
   end
   if not ghost_comp:can_iconic_be_used(carrying:get_uri()) then
      -- check if it's an alternate (if that's allowed)
      ai:abort('carrying wrong item to place on structure adjacent.')
   end
   local iconic_component = carrying:get_component('stonehearth:iconic_form')
   local root_entity = iconic_component:get_root_entity()
   local requested_quality = ghost_comp:get_requested_quality()
   if requested_quality and radiant.entities.get_item_quality(root_entity) ~= requested_quality then
      ai:abort('carrying wrong item quality to place on structure adjacent.')
   end
   if not (options.structure and options.structure:is_valid() and radiant.entities.get_world_location(options.structure)) then
      ai:unprotect_argument(ghost)
      radiant.entities.destroy_entity(ghost)
      ai:abort('supporting structure no longer exists')
   end

   local refuse, shipped = V936.in_envelope(options, root_entity, ghost)
   if shipped and not refuse then
      _c.shipped_would_refuse = _c.shipped_would_refuse + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         log:always('V936 DELIVERED #1 %s turned %s at %s is placed: only its unturned shape touched a building site',
            tostring(root_entity:get_uri()), tostring(options.rotation), tostring(options.location))
      end
   end
   if refuse then
      _c.refused = _c.refused + 1
      local town = stonehearth.town:get_town(root_entity)
      town:remove_town_tasks_on_item(root_entity)
      town:remove_town_tasks_on_item(carrying)
      ai:unprotect_argument(ghost)
      radiant.entities.destroy_entity(ghost)
      ai:abort('tried placing an item in a building envelope')
   end

   assert(ghost:is_valid())
   assert(root_entity:is_valid())

   local placement_effect = 'work'
   local placement_data = radiant.entities.get_entity_data(root_entity, 'stonehearth:placement')
   if placement_data and placement_data.effect then
      placement_effect = placement_data.effect
   end

   ai:execute('stonehearth:turn_to_face_entity', { entity = ghost })
   ai:execute('stonehearth:run_effect', { effect = placement_effect })
   radiant.effects.run_effect(entity, 'stonehearth:effects:place_item')

   -- V-1128: the shipped body asked for the item and the structure before the effects only. The aborts are outside
   -- the pcall.
   if _guard then
      local asked, gone = pcall(V936.gone_after_effects, options, root_entity)
      if not asked then
         _c.gone_faults = _c.gone_faults + 1
      elseif gone then
         if not V936._cell_active and _c.gone_delivered == 0 then
            _c.gone_delivered = 1
            log:always('V1128 DELIVERED #1 %s was gone after the placement effect: the placement ended without the assertion error',
               gone == 'item' and 'the item being placed' or 'the structure under the item being placed')
         end
         if gone == 'item' then
            _c.gone_item = _c.gone_item + 1
            ai:abort('aoc v1128: the item to place no longer exists')
         else
            _c.gone_structure = _c.gone_structure + 1
            ai:unprotect_argument(ghost)
            radiant.entities.destroy_entity(ghost)
            ai:abort('supporting structure no longer exists')
         end
      end
   end

   radiant.entities.remove_carrying(entity)

   if radiant.entities.exists_in_world(root_entity) then
      -- We are trying to place an iconic, but its root form is already in the world. Something is terribly wrong.
      -- Fix the inconsistency by aborting now (AFTER we've removed the iconic from the world in remove_carrying()).
      ai:abort('root already in the world; removed iconic from world')  -- Observed in the wild, but no clear repro.
   end

   local structure = options.structure
   local entity_forms = root_entity:get_component('stonehearth:entity_forms')
   if entity_forms and entity_forms:must_parent_to_terrain() then
      structure = radiant._root_entity
   end
   radiant.entities.add_child(structure, root_entity)

   local position = options.location - radiant.entities.get_world_grid_location(structure)
   root_entity:add_component('mob')
                        :move_to_grid_aligned(position)
                        :turn_to(options.rotation)

   if options.ignore_gravity then
      root_entity:get_component('mob'):set_ignore_gravity(true)
   end

   radiant.verify(ghost:is_valid(), "Ghost is no longer valid after putting down the item")

   local event_args = {ghost_id = ghost:get_id(), placed_item = root_entity, structure = structure, options = options}
   radiant.events.trigger_async(entity, 'stonehearth:item_placed', event_args)
   radiant.events.trigger(ghost, 'stonehearth:item_placed_on_structure', event_args)
   _c.placed = _c.placed + 1
   -- now nuke the ghost!  this must be last, as it may terminate the task
   ai:unprotect_argument(ghost)
   radiant.entities.destroy_entity(ghost)
end

-- Wraps run on the live action class; exposed for the offline test.
function V936._wrap(C)
   assert(type(C) == 'table', 'PlaceItemOnStructureAdjacent missing')
   assert(rawget(C, '_aoc_v936') == nil, 'already patched')
   local old_run = C.run
   local pinned, why = _pinned(old_run, V936.PIN)
   assert(pinned, 'run is not the pinned ACE body: ' .. tostring(why))
   assert(type(radiant.util.is_a) == 'function' and type(radiant.empty) == 'function', 'radiant helpers missing')
   C._aoc_v936 = true
   C._aoc_v936_old = { run = old_run }
   C.run = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_run(self, ai, entity, args)
      end
      return V936._run(self, ai, entity, args)
   end
end

-- V-1128's guard is part of the replica: it is armed only when the replica runs.
function V936._arm_guard(replica_installed)
   if radiant.util.get_config('v1128_fix', true) == false then
      log:always('PATCH v1128_fix SKIPPED (kill switch mods.aoc.v1128_fix=false)')
      return
   end
   if not replica_installed then
      log:always('PATCH v1128_fix SKIPPED (its guard sits in the v936_fix replica, which is not installed)')
      return
   end
   _guard = true
   log:always('PATCH v1128_fix INSTALLED (a placement whose item or structure went away during the placement effect ends in an abort instead of an assertion error; MP runs the shipped body)')
end

function V936.state()
   return { guard = _guard and 1 or 0, gone_item = _c.gone_item, gone_structure = _c.gone_structure, gone_faults = _c.gone_faults,
            gone_delivered = _c.gone_delivered }
end

function V936.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v936_fix', true) == false then
      log:always('PATCH v936_fix SKIPPED (kill switch mods.aoc.v936_fix=false)')
      V936._arm_guard(false)
      return
   end
   local ok, err = pcall(function()
      V936._wrap(radiant.mods.require('stonehearth.ai.actions.place_carrying_on_structure_adjacent_action'))
   end)
   log:always('PATCH v936_fix %s', ok and 'INSTALLED (an item placed beside a building site is tested in its turned shape, as the cursor tested it; MP runs the shipped body)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v936', _c) end)
   end
   V936._arm_guard(ok)
end

return V936
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6791bd16
