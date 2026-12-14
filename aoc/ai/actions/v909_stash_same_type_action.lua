--[[
   V-909: the step AOC puts after the pickup in ACE's build_item_type_on_structure (aoc/patches/v909_fixturebatch.lua).
   Ready at once and changes nothing in the plan the chain thinks: it ends with the same fixture in the builder's hands
   on the same spot. At run time, when more of that fixture is wanted and lies right next to the builder, it puts the
   carried fixture into the backpack, picks the adjacent extras into the backpack and takes the first fixture back. The
   next placements find the extras in the backpack (ACE's find_reachable_entity_type_anywhere, :127-142); the patch's
   backpack hold keeps them from stock's idle drop until then.

   A sub-action executed from a run thinks on the PLANNED state at this point of the chain (carrying the fixture) and
   stays dead (c152/c153), and ai.CURRENT does not exist in a run (c155: 64 of 64), so only the stock RUN bodies are
   used, on the live entity: put_carrying_in_backpack:run = remove_carrying + storage add_item;
   pickup_item_adjacent:run = face, stonehearth.ai:pickup_item, run_pickup_effect (no think on state);
   pickup_item_type_from_backpack:run = storage remove_item + stonehearth.ai:pickup_item. c154/c155: 6, 10 and 9
   extras, 0 timeouts. _aoc_v909 is set by the patch at install.
]]

local V909StashSameType = radiant.class()

V909StashSameType.name = 'aoc take more of the same fixture along'
V909StashSameType.does = 'aoc:v909:stash_same_type'
V909StashSameType.args = {
   filter_fn = 'function',
   owner_player_id = {
      type = 'string',
      default = stonehearth.ai.NIL,
   },
}
V909StashSameType.priority = 0

function V909StashSameType:start_thinking(ai, entity, args)
   ai:set_think_output()
end

function V909StashSameType:run(ai, entity, args)
   local api = V909StashSameType._aoc_v909
   if not api then return end
   local ok, plan = pcall(api.plan, entity, args.filter_fn)
   if not ok then
      api.counters.faults = api.counters.faults + 1
      return
   end
   if not plan then return end
   local owner = args.owner_player_id
   local sc = entity:get_component('stonehearth:storage')
   local carried = radiant.entities.get_carrying(entity)
   if not sc or sc:is_full() or not carried or carried:get_id() ~= plan.carried_id then return end
   -- the carried fixture into the backpack (stock put_carrying_in_backpack:run)
   local first = radiant.entities.remove_carrying(entity)
   if not first then return end
   sc:add_item(first, nil, owner)
   for _, item in ipairs(plan.extras) do
      if sc:is_full() then break end
      if api.still_free(entity, item, args.filter_fn) then
         -- the adjacent pickup (stock pickup_item_adjacent:run), then into the backpack
         local at = radiant.entities.get_world_grid_location(item)
         radiant.entities.turn_to_face(entity, item, true)
         stonehearth.ai:pickup_item(ai, entity, item, nil, owner)
         ai:execute('stonehearth:run_pickup_effect', { location = at })
         local held = radiant.entities.remove_carrying(entity)
         if held then
            sc:add_item(held, nil, owner)
            api.mark(entity, held)
            api.picked(entity)
         end
      end
   end
   -- the first fixture back in hand (stock pickup_item_type_from_backpack:run)
   if not first:is_valid() or not sc:remove_item(plan.carried_id, nil, owner) then
      ai:abort('v909: the first fixture is no longer in the backpack')
      return
   end
   stonehearth.ai:pickup_item(ai, entity, first, nil, owner)
   api.done(entity, plan)
end

return V909StashSameType
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 44a8c436
