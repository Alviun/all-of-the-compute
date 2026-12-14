--[[
   V-837: take the restockable items lying next to a far work site to a storage before eating or sleeping
   (aoc/patches/v837_takehome.lua adds the step and owns the plan). Ready only when the patch's planner returns a plan:
   candidates (nearest first, all accepted by the chosen storage's filter), storage, filter_fn, owner_player_id.
   The body is ACE's own restock tail without the errand: fill_backpack_from_items (leases, storage space reservation,
   should_restock and filter checks) and fill_storage_from_backpack.
]]

local V837TakeMaterialHome = radiant.class()

V837TakeMaterialHome.name = 'aoc take material home'
V837TakeMaterialHome.does = 'aoc:v837:take_material_home'
V837TakeMaterialHome.args = {}
V837TakeMaterialHome.priority = 1
V837TakeMaterialHome.status_text_key = 'stonehearth:ai.actions.status_text.restock'

function V837TakeMaterialHome:start_thinking(ai, entity, args)
   local api = V837TakeMaterialHome._aoc_v837
   local ok, plan = pcall(function() return api and api.plan(ai, entity) end)
   if ok and plan then
      ai:set_think_output(plan)
   end
end

function V837TakeMaterialHome:start(ai, entity, args)
   local api = V837TakeMaterialHome._aoc_v837
   if api then pcall(api.on_start, entity) end
end

local ai = stonehearth.ai
return ai:create_compound_action(V837TakeMaterialHome)
         :execute('stonehearth:fill_backpack_from_items', {
            candidates = ai.PREV.candidates,
            range = 16,
            storage = ai.PREV.storage,
            owner_player_id = ai.PREV.owner_player_id,
            reserve_space = true,
            filter_fn = ai.PREV.filter_fn,
         })
         :execute('stonehearth:call_method', {
            obj = ai.BACK(2).counter,
            method = 'on_packed',
            args = { ai.ENTITY },
         })
         :execute('stonehearth:fill_storage_from_backpack', {
            filter_fn = ai.BACK(3).filter_fn,
            storage = ai.BACK(3).storage,
            owner_player_id = ai.BACK(3).owner_player_id,
            ignore_missing = true,
         })
         :execute('stonehearth:call_method', {
            obj = ai.BACK(4).counter,
            method = 'on_delivered',
            args = { ai.ENTITY },
         })
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 46e05766
