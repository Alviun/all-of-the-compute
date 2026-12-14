--[[
   V-595 (P9; blue verdict 2026-09-11, D/SRC+MODEL; default on since its fix/control cells (C720), kill switch v595_fix=false): ACE's
   DropCraftingIngredients:run (monkey_patches/ace_drop_crafting_ingredients.lua:9-90) starts num_dropped at 0 and
   switches to the instant dump only when num_dropped > max_to_drop (:74). With the recipe cap from
   AceCraftOrder:get_max_ingredients_to_animate_dropping (ace_craft_order.lua:611-613, constant 5) the crafter
   therefore plays cap + 1 pickup/putdown animations (six for the 5 stone + 1 clay blacksmith fuel oven), and a cap
   of 0 still plays one.

   Fix: a pinned replica of :9-90 on the live action class whose only change is the comparison at :74, which becomes
   num_dropped >= max_to_drop when the cap is a finite non-negative integer. Any other cap value keeps the shipped
   `>` comparison at the same place (its errors included); the original is never re-entered once side effects ran.
   Order, the 2-area adjacent centering, the crafting progress start with the crafter, the lease hand-over
   (stock start :22-49 creates them, CraftingProgress owns them from add_ingredient_leases), set_current_workshop,
   the invalid-item skip and its 'crafting' warning, drop_offset/facing and the recipe override are the shipped ones.
   The removed animation's yield window (drop_carrying_into_entity_adjacent_at.lua:53 before :57/:59) disappears on
   purpose; the instant branch already parents and offsets the item. No stop cleanup, nothing saved.
   MPGate.latched() first -> the captured ACE original.

   Receipt: one bounded `V595 DELIVERED #1` the first time a real (non-cell) run placed the boundary item instantly,
   i.e. the item the shipped body would have animated, after its add_child/move_to returned. A run that starts
   while V595._cell_active is set, or a boundary placed while it is set, books cell_saved and never the receipt.
]]

local MPGate = require 'lib.mp_gate'

local Point3 = _radiant.csg.Point3
-- the replica logs its invalid-item warning on the shipped body's own category
local crafting_log = require('lib.quiet_log').wrap(radiant.log.create_logger('crafting'))

local V595 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v595'))
local _installed = false
local _c = { runs = 0, delegated_mp = 0, no_crafter = 0, unknown_cap = 0, animated = 0, instant = 0, invalid = 0,
             saved = 0, cell_saved = 0, delivered = 0 }
V595.counters = _c
V595._cell_active = false
V595.orig = nil

local PINS = {
   ace_run = { 'monkey_patches/ace_drop_crafting_ingredients.lua', 9, 90, 'e71fe229:3324' },
   stock_start = { 'ai/actions/drop_crafting_ingredients.lua', 22, 49, 'eb3f83ae:1377' },
   ace_cap_getter = { 'monkey_patches/ace_craft_order.lua', 611, 613, '4b46bb0a:302' },
   add_ingredient_leases = { 'components/workshop/crafting_progress.lua', 69, 79, 'b5c445e2:580' },
   drop_at_run = { 'ai/actions/drop_carrying_into_entity_adjacent_at.lua', 41, 61, '948241b0:1163' },
}
V595.PINS = PINS

function V595.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V595.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- The corrected comparison applies only to a finite non-negative integer cap.
function V595.known_cap(v)
   return type(v) == 'number' and v == v and v >= 0 and v < math.huge and math.floor(v) == v
end

local function _saved(cell, entity, item, cap)
   if cell or V595._cell_active then
      _c.cell_saved = _c.cell_saved + 1
      return
   end
   _c.saved = _c.saved + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V595 DELIVERED #1 %s placed crafting ingredient %s on its workshop without an animation at the recipe cap %d (the shipped body animated cap + 1)', tostring(entity), tostring(item), cap)
   end
end

-- ACE ace_drop_crafting_ingredients.lua:9-90; only the instant-dump comparison at :74 differs for a known cap.
function V595._run(self, ai, entity, args)
   local cell = V595._cell_active
   _c.runs = _c.runs + 1
   -- bump over so we're centered on the workbench.  teleport to the center of the cube
   -- in the adjacent that we're standing in.  this fixes the issues caused by misaligned
   -- crafters walking to 2x2 workshop.  just to be ultra paranoid, only do this if
   -- the area of the cube is 2.  (we don't want to jump to the very center of very long
   -- narrow adjacent cubes)
   local dst = args.target:get_component('destination')
   if dst then
      local adjacent = dst:get_adjacent()
      if adjacent then
         local offset = Point3(0.5, 0, 0.5)
         local entity_mob = entity:get_component('mob')
         local location = entity_mob:get_location()
                                       :translated(offset)

         local world_region = radiant.entities.local_to_world(adjacent:get(), args.target)
         for cube in world_region:each_cube() do
            if cube:get_area() == 2 and cube:contains(location) then
               local centroid = cube:get_centroid()
               local new_location = Point3(centroid.x, location.y, centroid.z)
                                          :translated(-offset)
               entity_mob:move_to(new_location)
            end
         end
      end
   end

   local crafter_component = entity:get_component('stonehearth:crafter')
   if crafter_component then
      -- Have to check for nil here because it's possible the crafter component is
      -- gone if we demote while this is running.
      local order = crafter_component:get_current_order()
      local workshop_component = args.target:get_component('stonehearth:workshop')
      local crafting_progress = workshop_component:start_crafting_progress(order, entity)
      if not crafting_progress then
         ai:abort('no crafting progress for order')
      end
      crafting_progress:add_ingredient_leases(self._item_leases)

      crafter_component:set_current_workshop(args.target)

      local drop_offset
      local container_entity_data = radiant.entities.get_entity_data(args.target, 'stonehearth:table')
      if container_entity_data then
         local offset = container_entity_data['drop_offset']
         if offset then
            local facing = math.floor(radiant.entities.get_facing(args.target) + 0.5)
            local offset = Point3(offset.x, offset.y, offset.z)
            drop_offset = offset:rotated(facing)
         end
      end

      local max_to_drop = order:get_max_ingredients_to_animate_dropping()
      local known = V595.known_cap(max_to_drop)
      if not known then
         _c.unknown_cap = _c.unknown_cap + 1
      end
      local num_dropped = 0
      local boundary_done = false
      while true do
         local item = crafter_component:remove_first_item()
         if not item then
            return
         end

         if item:is_valid() then
            assert(not radiant.entities.is_carrying(entity))

            -- if we've already dropped a lot of items, just instantly dump the rest so we're not here all day
            local dump
            if known then
               dump = num_dropped >= max_to_drop
            else
               dump = num_dropped > max_to_drop
            end
            if dump then
               radiant.entities.add_child(args.target, item)
               if drop_offset then
                  item:add_component('mob'):move_to(drop_offset)
               end
               _c.instant = _c.instant + 1
               if known and not boundary_done then
                  -- the first instant item of a known cap is the one the shipped body still animated
                  boundary_done = true
                  _saved(cell, entity, item, max_to_drop)
               end
            else
               radiant.entities.pickup_item(entity, item)
               ai:execute('stonehearth:drop_carrying_into_entity_adjacent', { entity = args.target })
               num_dropped = num_dropped + 1
               _c.animated = _c.animated + 1
            end
         else
            _c.invalid = _c.invalid + 1
            crafting_log:warning('Crafting ingredient destroyed before dropping onto workshop. Allowing craft to continue.')
         end
      end
   end
   _c.no_crafter = _c.no_crafter + 1
end

function V595._wrap(C)
   assert(type(C) == 'table', 'class missing')
   assert(rawget(C, '_aoc_v595') == nil, 'already patched')
   local old = rawget(C, 'run')
   assert(type(old) == 'function', 'run missing')
   V595.orig = old
   C._aoc_v595 = true
   C.run = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, args)
      end
      return V595._run(self, ai, entity, args)
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.ai.actions.drop_crafting_ingredients')
   local CO = radiant.mods.require('stonehearth.components.workshop.craft_order')
   local CP = radiant.mods.require('stonehearth.components.workshop.crafting_progress')
   local DA = radiant.mods.require('stonehearth.ai.actions.drop_carrying_into_entity_adjacent_at')
   assert(type(C) == 'table' and type(CO) == 'table' and type(CP) == 'table' and type(DA) == 'table', 'class missing')
   assert(C.does == 'stonehearth:drop_crafting_ingredients', 'unexpected action: ' .. tostring(C.does))
   assert(rawget(C, '_aoc_v595') == nil, 'already patched')
   assert(rawget(C, 'stop') == nil, 'DropCraftingIngredients gained a stop; shape unknown')
   _pin(rawget(C, 'run'), 'ace_run')
   _pin(rawget(C, 'start'), 'stock_start')
   _pin(rawget(CO, 'get_max_ingredients_to_animate_dropping'), 'ace_cap_getter')
   _pin(rawget(CP, 'add_ingredient_leases'), 'add_ingredient_leases')
   _pin(rawget(DA, 'run'), 'drop_at_run')
   V595._wrap(C)
end

function V595.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v595_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v595_fix', true) == false then
      log:always('PATCH v595_fix SKIPPED (kill switch mods.aoc.v595_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v595_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v595_fix %s', ok and 'INSTALLED (crafting ingredient drops animate at most the recipe cap; the rest are placed instantly; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v595', _c) end)
   end
end

return V595
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b3947774
