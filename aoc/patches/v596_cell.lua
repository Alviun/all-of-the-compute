--[[
   V-596 real crafting/interrupt carrier on demand (route aoc:drive_v596 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only, G-959 "the bounded real crafting/interrupt leg"). A disposable citizen
   promoted to carpenter (its own ai parked inside a cell-owned top-priority hold action, so nothing else moves or
   carries for it), a disposable real carpenter workbench with one real ingredient on it, and a disposable disabled
   order on the REAL legendary bow recipe, whose product runs ACE's fancy + legendary scripts. The cell drives the LIVE
   produce class's run (V-596's wrapper in the fix leg, the shipped ACE body in the control) through a coroutine ai
   shell: every ai:execute records the commit state at that moment (order progress, ingredient still valid) and then
   yields to a later game loop, as a real action does; the two pickup actions end with the product in the hand through
   the real radiant.entities.pickup_item. An interrupt can be delivered at a named yield (the raise).
     real_setup    carpenter, hold, workbench + ingredient, order at CRAFTING
     real_run      starts the run ({ interrupt_at = 'fx:raise_item' } optional)
     real_result   done/err, the yield trace with commit states, where the product is (hand/pack/bench), order
                   progress, ingredient validity, the module counters
     real_cleanup  product, ingredient, bench, order and citizen removed; hold released; provenance off
   Provenance: the run happens under V596._in_cell, so the module books cell_runs/cell_drained and no receipt.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local PLAYER = 'player_1'
local JOB = 'stonehearth:jobs:carpenter'
local PRODUCT = 'stonehearth:weapons:legendary:bow'
local INGREDIENT = 'stonehearth:resources:wood:oak_log'
local PICKUPS = { ['stonehearth:pickup_item_on_table_adjacent'] = true, ['stonehearth:pickup_item_adjacent'] = true }

local fx = {}
---@type table|nil
local st = nil

local Hold = radiant.class()
Hold.name = 'aoc v596 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args)
   ai:set_think_output()
end
function Hold:run(ai, entity, args)
   ai:suspend('aoc v596 cell hold')
end

local function _module()
   local V = require 'patches.v596_craftvisuals'
   return V
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town(PLAYER)
      o = t and t:get_landing_location()
   end)
   assert(o, 'no landing location')
   return o
end

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

local function _progress()
   local ok, p = pcall(function() return fx.order:get_progress(fx.crafter) end)
   return ok and p or -1
end

local function _commit_state()
   local ing = (fx.ingredient and fx.ingredient:is_valid()) and 1 or 0
   return string.format('p%s_i%d', tostring(_progress()), ing)
end

local function _shell(state)
   local ai = {}
   function ai:execute(name, args)
      local tag = (name == 'stonehearth:run_effect') and ('fx:' .. tostring(args and args.effect)) or tostring(name)
      state.trace[#state.trace + 1] = tag .. '@' .. _commit_state()
      if PICKUPS[name] and args and args.item then
         radiant.entities.pickup_item(fx.crafter, args.item)   -- the pickup action ends with the item in the hand
      end
      if state.interrupt_at == tag and not state.interrupted then
         state.interrupted = true
         error('AOC_V596_CELL_INTERRUPT at ' .. tag, 0)
      end
      radiant.on_game_loop_once('v596 cell yield', function() state.step() end)
      coroutine.yield()
   end
   function ai:abort(why) state.aborts = state.aborts + 1; error('ABORT:' .. tostring(why), 0) end
   function ai:set_status_text_key() end
   function ai:set_debug_progress() end
   return ai
end

function CELL.real_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.order == nil, 'carrier already armed; real_cleanup first')
      local pop = stonehearth.population:get_population(PLAYER)
      local o = _ground(_origin(), tonumber(arg and arg.dx) or -14, tonumber(arg and arg.dz) or 12)
      local c = pop:create_new_citizen()
      fx.crafter = c
      radiant.terrain.place_entity(c, o)
      c:add_component('stonehearth:job'):promote_to(JOB)
      local aic = c:get_component('stonehearth:ai')
      if aic then aic:add_custom_action(Hold); fx.hold = true end
      out.crafter_n = c:get_component('stonehearth:crafter') and 1 or 0
      out.hold_n = fx.hold and 1 or 0
      local job_info = stonehearth.job:get_job_info(PLAYER, JOB)
      local recipes = job_info._craftable_recipes and job_info._craftable_recipes[PRODUCT]
      local recipe = type(recipes) == 'table' and (recipes[1] or (recipes.produces and recipes)) or nil
      assert(recipe, 'no carpenter recipe for ' .. PRODUCT)
      out.recipe_key = tostring(recipe.recipe_key)
      local scripts = recipe.produces[1] and recipe.produces[1].produce_scripts or {}
      out.scripts = table.concat(scripts, ',')
      local bench_uri = type(recipe.workshop) == 'table' and recipe.workshop.uri or recipe.workshop or 'stonehearth:carpenter:workbench'
      local bench = radiant.entities.create_entity(bench_uri, { owner = PLAYER })
      fx.bench = bench
      radiant.terrain.place_entity(bench, _ground(o, 2, 0))
      out.bench_uri = tostring(bench_uri)
      out.workshop_n = bench:get_component('stonehearth:workshop') and 1 or 0
      local ing = radiant.entities.create_entity(INGREDIENT, { owner = PLAYER })
      fx.ingredient = ing
      bench:add_component('entity_container'):add_child(ing)
      fx.order_list = job_info:get_order_list()
      local orders = fx.order_list._sv.orders
      local before = #orders
      fx.order_list:add_order(PLAYER, recipe, { type = 'make', amount = 1 })
      assert(#orders == before + 1, 'add_order did not append an order')
      fx.order = orders[#orders]
      fx.order_id = fx.order:get_id()
      if fx.order:get_enabled() then fx.order:toggle_enabled() end
      local crafting = stonehearth.constants.crafting_status.CRAFTING
      for _ = 1, 6 do
         if fx.order:get_progress(c) == crafting then break end
         fx.order:progress_to_next_stage(c)
      end
      out.progress0 = _progress()
      out.crafting_const = crafting
      out.wrapped_n = rawget(radiant.mods.require('stonehearth.ai.actions.produce_crafted_items'), '_aoc_v596_old_run') ~= nil and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_run(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.order and fx.crafter and fx.bench, 'no carrier armed')
      st = { trace = {}, aborts = 0, done = 0, interrupt_at = arg and arg.interrupt_at or nil }
      local A = radiant.mods.require('stonehearth.ai.actions.produce_crafted_items')
      local a = A()
      local ai = _shell(st)
      local V = _module()
      V._in_cell = true
      local args = { order = fx.order, workshop = fx.bench }
      st.co = coroutine.create(function() A.run(a, ai, fx.crafter, args) end)
      function st.step()
         if not st.co or coroutine.status(st.co) ~= 'suspended' then return end
         local okr, errr = coroutine.resume(st.co)
         if not okr then st.err = tostring(errr) end
         if coroutine.status(st.co) == 'dead' then
            st.done = 1
            V._in_cell = false
         end
      end
      st.step()
      out.started_n = 1
      out.done_at_start = st.done
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_result()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(st, 'no run')
      out.done = st.done
      out.run_err = st.err or ''
      out.interrupted_n = st.interrupted and 1 or 0
      out.trace = table.concat(st.trace, ' ')
      out.progress = _progress()
      out.ingredient_valid_n = (fx.ingredient and fx.ingredient:is_valid()) and 1 or 0
      local carried = radiant.entities.get_carrying(fx.crafter)
      out.hand = carried and carried:is_valid() and tostring(carried:get_uri()) or ''
      local pack = {}
      local cc = fx.crafter:get_component('stonehearth:crafter')
      for id, item in pairs(cc and cc:get_crafting_ingredients() or {}) do
         if item and item:is_valid() then pack[#pack + 1] = tostring(item:get_uri()); fx.packed = fx.packed or {}; fx.packed[#fx.packed + 1] = id end
      end
      out.pack = table.concat(pack, ',')
      local bench_items = {}
      local ec = fx.bench:get_component('entity_container')
      if ec then for _, child in ec:each_child() do bench_items[#bench_items + 1] = tostring(child:get_uri()) end end
      out.bench = table.concat(bench_items, ',')
      local c = _module().counters
      for k, v in pairs(c) do out['v596_' .. k] = v end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_cleanup()
   local out = { ok_n = 0, destroyed = 0 }
   pcall(function()
      local V = _module()
      V._in_cell = false
      if fx.crafter and fx.crafter:is_valid() then
         local held = radiant.entities.remove_carrying(fx.crafter)
         if held and held:is_valid() then radiant.entities.destroy_entity(held); out.destroyed = out.destroyed + 1 end
         local cc = fx.crafter:get_component('stonehearth:crafter')
         for id, item in pairs(cc and cc:get_crafting_ingredients() or {}) do
            pcall(function() cc:remove_crafting_item(id) end)
            if item and item:is_valid() then radiant.entities.destroy_entity(item); out.destroyed = out.destroyed + 1 end
         end
         if fx.hold then
            pcall(function() fx.crafter:get_component('stonehearth:ai'):remove_custom_action(Hold) end)
         end
      end
      if fx.bench and fx.bench:is_valid() then
         local ec = fx.bench:get_component('entity_container')
         local kids = {}
         if ec then for _, child in ec:each_child() do kids[#kids + 1] = child end end
         for _, k in ipairs(kids) do if k:is_valid() then radiant.entities.destroy_entity(k); out.destroyed = out.destroyed + 1 end end
         radiant.entities.destroy_entity(fx.bench)
         out.destroyed = out.destroyed + 1
      end
      if fx.ingredient and fx.ingredient:is_valid() then radiant.entities.destroy_entity(fx.ingredient); out.destroyed = out.destroyed + 1 end
      if fx.order_list and fx.order_id then
         pcall(function() fx.order_list:remove_order(fx.order_id) end)
         out.order_gone_n = (fx.order_list:find_index_of(fx.order_id) == nil) and 1 or 0
      end
      if fx.crafter and fx.crafter:is_valid() then radiant.entities.destroy_entity(fx.crafter); out.destroyed = out.destroyed + 1 end
   end)
   fx = {}
   st = nil
   out.ok_n = 1
   return out
end

-- ---- delivery (G-962) ------------------------------------------------------------------------------------------------
-- The normal crafting path: a fixture carpenter levelled to the recipe's requirement, the manually unlocked legendary
-- face recipe (ACE's celebrate script), a real bench of the recipe's workshop and the recipe's real ingredients on the
-- ground next to it. The reply carries the recipe exactly as the job info holds it and the job's order list, so the
-- page can add the order with add_order_command (what the workshop's craft button sends). The carpenter's own AI then
-- fetches the ingredients and crafts. No hold, no shell, no cell flag: the first run whose visuals moved after the
-- commit books the product receipt. The harness village's own carpenter orders (beds, swords) come first in the list,
-- so the page moves the order to the top with change_order_position_command, the workshop's own move-to-top.
-- Teardown removes the bench first and changes the carpenter back to a worker, the
-- player's own job change, instead of destroying a registered crafter (batch273 v273a: ACE's workshop then read a dead
-- crafter reference).
local DPRODUCT = 'stonehearth:refined:legendary:face'
local DINGREDIENTS = { { 'stonehearth:resources:wood:oak_log', 3 }, { 'stonehearth:refined:steel_ingot', 2 }, { 'stonehearth:refined:leather_bolt', 2 } }
local dv = {}

local function _dv_products()
   local n = 0
   pcall(function()
      local inv = stonehearth.inventory:get_inventory(PLAYER)
      local items = inv and inv:get_items_of_type(DPRODUCT)
      for _ in pairs(items and items.items or {}) do n = n + 1 end
   end)
   return n
end

local function _dv_state(out)
   local V = _module()
   for _, k in ipairs({ 'runs', 'cell_runs', 'drained_emotes', 'cell_drained', 'queued_emotes', 'discarded_runs', 'delivered' }) do
      out['d_' .. k] = (V.counters[k] or 0) - ((dv.c0 and dv.c0[k]) or 0)
   end
   out.in_cell_n = V._in_cell and 1 or 0
   out.products = _dv_products()
   local left = 0
   for _, e in ipairs(dv.ingredients or {}) do if e:is_valid() then left = left + 1 end end
   out.ingredients_left = left
   local orders, prog = 0, ''
   pcall(function()
      for i, o in ipairs(dv.order_list._sv.orders or {}) do
         local r = o:get_recipe()
         if r and r.recipe_key == dv.recipe_key then
            orders = orders + 1
            prog = tostring(o:get_progress(dv.crafter))
            out.order_id = o:get_id()
            out.order_index = i
         end
      end
   end)
   out.orders = orders
   out.order_progress = prog
   local job = dv.crafter and dv.crafter:is_valid() and dv.crafter:get_component('stonehearth:job')
   out.crafter_level = job and tonumber(job:get_current_job_level()) or -1
   out.speed = stonehearth.game_speed:get_game_speed()
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dv.crafter == nil and fx.order == nil, 'a fixture is armed; cleanup first')
      local V = _module()
      assert(V._in_cell == false, 'the cell flag must be down for the delivery')
      dv.c0 = {}
      for k, v in pairs(V.counters) do dv.c0[k] = v end
      out.products0 = _dv_products()
      local pop = stonehearth.population:get_population(PLAYER)
      local o = _ground(_origin(), tonumber(arg and arg.dx) or -14, tonumber(arg and arg.dz) or 12)
      local c = pop:create_new_citizen()
      dv.crafter = c
      radiant.terrain.place_entity(c, o)
      local job = c:add_component('stonehearth:job')
      job:promote_to(JOB)
      local job_info = stonehearth.job:get_job_info(PLAYER, JOB)
      local recipes = job_info._craftable_recipes and job_info._craftable_recipes[DPRODUCT]
      local recipe = type(recipes) == 'table' and (recipes[1] or (recipes.produces and recipes)) or nil
      assert(recipe, 'no carpenter recipe for ' .. DPRODUCT)
      dv.recipe_key = recipe.recipe_key
      local need = tonumber(recipe.level_requirement) or 1
      for _ = 1, 6 do
         if (tonumber(job:get_current_job_level()) or 0) >= need then break end
         job:level_up(true)
      end
      out.level_requirement = need
      out.unlocked_n = (not recipe.manual_unlock or job_info:manually_unlock_recipe(recipe.recipe_key)) and 1 or 0
      out.scripts = table.concat(recipe.produces[1] and recipe.produces[1].produce_scripts or {}, ',')
      local bench_uri = type(recipe.workshop) == 'table' and recipe.workshop.uri or recipe.workshop
      local bench = radiant.entities.create_entity(bench_uri, { owner = PLAYER })
      dv.bench = bench
      radiant.terrain.place_entity(bench, _ground(o, 3, 0), { force_iconic = false })
      out.bench_uri = tostring(bench_uri)
      out.workshop_n = bench:get_component('stonehearth:workshop') and 1 or 0
      local inv = stonehearth.inventory:get_inventory(PLAYER)
      -- ACE's should_execute_order finds the workshop through the inventory (ace_craft_order.lua:530-548)
      if inv and not inv:contains_item(bench) then inv:add_item(bench) end
      out.bench_in_inventory_n = (inv and inv:contains_item(bench)) and 1 or 0
      dv.ingredients = {}
      local dx = 0
      for _, spec in ipairs(DINGREDIENTS) do
         for _ = 1, spec[2] do
            local e = radiant.entities.create_entity(spec[1], { owner = PLAYER })
            radiant.terrain.place_entity(e, _ground(o, 5 + dx % 4, -2 - math.floor(dx / 4)))
            dx = dx + 1
            if inv and not inv:contains_item(e) then inv:add_item(e) end
            dv.ingredients[#dv.ingredients + 1] = e
         end
      end
      local inv_n = 0
      for _, e in ipairs(dv.ingredients) do if inv and inv:contains_item(e) then inv_n = inv_n + 1 end end
      out.ingredients_in_inventory = inv_n
      dv.order_list = job_info:get_order_list()
      -- for the page: the recipe as the job info holds it (the UI's recipe data comes from the same table) and the list
      out.recipe = recipe
      out.order_list = dv.order_list
      out.recipe_key = tostring(recipe.recipe_key)
      _dv_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dv.c0, 'delivery fixture not armed')
      _dv_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_cleanup(arg)
   local out = { ok_n = 0, destroyed = 0 }
   local errs = {}
   local ok, err = pcall(function()
      local okd, ed = pcall(function()
         for _, o in ipairs(dv.order_list and dv.order_list._sv.orders or {}) do
            local r = o:get_recipe()
            if r and r.recipe_key == dv.recipe_key then dv.order_list:remove_order(o:get_id()); break end
         end
      end)
      if not okd then errs[#errs + 1] = 'order: ' .. tostring(ed) end
      if dv.bench and dv.bench:is_valid() then
         okd, ed = pcall(radiant.entities.destroy_entity, dv.bench)
         if okd then out.destroyed = out.destroyed + 1 else errs[#errs + 1] = 'bench: ' .. tostring(ed) end
      end
      for _, e in ipairs(dv.ingredients or {}) do
         if e:is_valid() then
            okd, ed = pcall(radiant.entities.destroy_entity, e)
            if okd then out.destroyed = out.destroyed + 1 else errs[#errs + 1] = 'ingredient: ' .. tostring(ed) end
         end
      end
      if dv.crafter and dv.crafter:is_valid() then
         okd, ed = pcall(function() dv.crafter:get_component('stonehearth:job'):promote_to('stonehearth:jobs:worker') end)
         out.demoted_n = okd and 1 or 0
         if not okd then errs[#errs + 1] = 'demote: ' .. tostring(ed) end
      end
      out.ok_n = 1
   end)
   out.destroy_err = table.concat(errs, ' | ')
   dv = {}
   if not ok then out.err = tostring(err); out.ok_n = 0 end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v596_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 97ff31db
