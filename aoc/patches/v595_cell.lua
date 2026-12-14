--[[
   V-595 real crafting-drop carrier (route aoc:drive_v595 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). A disposable citizen promoted to blacksmith (its AI parked in a cell-owned
   top-priority hold action, so nothing else moves or carries for it), a disposable real blacksmith workbench placed
   next to it, a disposable DISABLED order on the REAL blacksmith fuel oven recipe (5 stone + 1 clay) set as the
   crafter's current order, and real ingredient entities put into the crafter's real crafting pack through
   pickup_item + add_carrying_to_crafting_items. The cell runs the LIVE action class (V-595's wrapper in the fix leg,
   ACE's shipped run in the control) after the stock start, through a coroutine ai shell. The shell dispatches
   'stonehearth:drop_carrying_into_entity_adjacent' to the REAL table drop action (ACE start_thinking + stock run) and
   yields every run_effect to a later game loop, as a running action does; an interrupt is an error raised at a named
   yield before it yields.
     real_setup    { count?, cap?, invalid? }  carrier armed; cap sets a recipe override on this order only
     real_run      { interrupt_at?, hand? }    the stock start, then the live run; hand: the crafter holds a real log
                                               when the run starts (V-1131's cell, tools/cells/v1131.ps1), and the shell
                                               runs the REAL stonehearth:drop_carrying_now when the live body asks
     real_restart  {}                          after an interrupt: the carried item back into the pack, a new action
                                               instance (start + run) on the same order
     real_result   done/err, yields and effects, bench/pack/hand, offsets, controller leases, module counters
     real_cleanup  every fixture entity destroyed, crafting progress finished, order removed, hold released, the
                   crafter changed back to a worker before the citizen is destroyed
   Provenance: runs start under V595._cell_active (captured by the module at run start): cell_saved, never a receipt.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local PLAYER = 'player_1'
local JOB = 'stonehearth:jobs:blacksmith'
local PRODUCT = 'stonehearth_ace:blacksmith:fuel_oven'
local BENCH = 'stonehearth:blacksmith:workbench'
local STONE = 'stonehearth:resources:stone:hunk_of_stone'
local CLAY = 'stonehearth:resources:clay:clay_mound'
local DROP = 'stonehearth:drop_carrying_into_entity_adjacent'

local fx = {}
---@type table|nil
local st = nil

local Hold = radiant.class()
Hold.name = 'aoc v595 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args)
   ai:set_think_output()
end
function Hold:run(ai, entity, args)
   ai:suspend('aoc v595 cell hold')
end

local function _module()
   local V = require 'patches.v595_dropcap'
   return V
end

-- V-1131 shares this carrier: its cell puts a foreign item in the crafter's hands before the live run
local function _hands_module()
   local V = require 'patches.v1131_craftinghands'
   return V
end
local LOG_ITEM = 'stonehearth:resources:wood:oak_log'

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

local function _id(e)
   if e ~= nil and e:is_valid() then return e:get_id() end
   return nil
end

local function _recipe(job_info)
   local recipes = job_info._craftable_recipes and job_info._craftable_recipes[PRODUCT]
   local recipe = type(recipes) == 'table' and (recipes[1] or (recipes.produces and recipes)) or nil
   return recipe
end

-- the ingredient list of the real recipe, expanded per count (5 stone + 1 clay), extended with stone
local function _uris(recipe, n)
   local list = {}
   for _, spec in ipairs(recipe.ingredients or {}) do
      for _ = 1, (spec.count or 1) do
         list[#list + 1] = (spec.material == 'clay resource') and CLAY or STONE
      end
   end
   local out = {}
   for i = 1, n do out[i] = list[i] or STONE end
   return out
end

local function _shell(state)
   local DA = radiant.mods.require('stonehearth.ai.actions.drop_carrying_into_entity_adjacent_at')
   local DP = radiant.mods.require('stonehearth.ai.actions.drop_carrying_into_entity_adjacent')
   local ai = {}
   function ai:execute(name, args)
      if name == DROP then
         -- the AI runs the table drop action (priority 1) on a table target, the plain one otherwise
         local target = args.entity
         local cls = radiant.entities.get_entity_data(target, 'stonehearth:table') and DA or DP
         local inst = cls()
         local thought = false
         cls.start_thinking(inst, { set_think_output = function() thought = true end }, fx.crafter, args)
         assert(thought, 'drop action did not think')
         state.drops = state.drops + 1
         return cls.run(inst, ai, fx.crafter, args)
      end
      if name == 'stonehearth:run_effect' or name == 'stonehearth:run_putdown_effect' then
         state.yields = state.yields + 1
         state.effects[#state.effects + 1] = tostring(args and args.effect or 'putdown')
         if state.interrupt_at == state.yields then
            state.interrupted = true
            error('AOC_V595_CELL_INTERRUPT at yield ' .. state.yields, 0)
         end
         radiant.on_game_loop_once('v595 cell yield', function() state.step() end)
         coroutine.yield()
         return
      end
      if name == 'stonehearth:drop_carrying_now' then
         -- V-1131: the REAL stock activity; its own putdown effect is one more yield of this shell
         local N = radiant.mods.require('stonehearth.ai.actions.drop_carrying_now_action')
         state.drop_nows = (state.drop_nows or 0) + 1
         return N.run(N(), ai, fx.crafter, args or {})
      end
      error('v595 cell shell: unexpected execute ' .. tostring(name), 0)
   end
   function ai:abort(why) state.aborts = state.aborts + 1; error('ABORT:' .. tostring(why), 0) end
   function ai:set_status_text_key() end
   function ai:set_debug_progress() end
   return ai
end

local function _start_run(arg)
   assert(fx.order and fx.crafter and fx.bench, 'no carrier armed')
   assert(st == nil or st.done == 1, 'a run is still active')
   local A = radiant.mods.require('stonehearth.ai.actions.drop_crafting_ingredients')
   local V = _module()
   local state = { drops = 0, yields = 0, effects = {}, aborts = 0, done = 0, interrupt_at = tonumber(arg and arg.interrupt_at) }
   st = state
   -- the fixture crafter's own craft orchestrator may have claimed an enabled village order meanwhile
   local cc = fx.crafter:get_component('stonehearth:crafter')
   local cur = cc and cc:get_current_order()
   state.order_reset = not (cur and cur:get_id() == fx.order_id)
   if cur and cur:get_id() ~= fx.order_id then
      fx.claimed = fx.claimed or {}
      fx.claimed[#fx.claimed + 1] = cur
   end
   if state.order_reset and cc then cc:set_current_order(fx.order) end
   local a = A()
   fx.action = a
   local args = { target = fx.bench }
   A.start(a, nil, fx.crafter, args)
   local H = _hands_module()
   if arg and arg.hand then
      -- V-1131: the crafter arrives with a foreign item in its hands (a real log, picked up the stock way)
      local at = radiant.entities.get_world_grid_location(fx.crafter)
      local e = radiant.entities.create_entity(LOG_ITEM, { owner = PLAYER })
      fx.hand = e
      radiant.terrain.place_entity(e, _ground(at, 1, 1))
      assert(radiant.entities.pickup_item(fx.crafter, e) ~= false, 'pickup refused for the hand item')
      state.hand_at_start = radiant.entities.get_carrying(fx.crafter) and 1 or 0
   end
   V._cell_active = true
   H._cell_active = true
   state.co = coroutine.create(function() A.run(a, _shell(state), fx.crafter, args) end)
   function state.step()
      if st ~= state or not state.co or coroutine.status(state.co) ~= 'suspended' then return end
      local okr, errr = coroutine.resume(state.co)
      if not okr then state.err = tostring(errr) end
      if coroutine.status(state.co) == 'dead' then
         state.done = 1
         V._cell_active = false
         H._cell_active = false
      end
   end
   state.step()
end

function CELL.real_setup(arg)
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      assert(fx.order == nil and fx.crafter == nil, 'carrier already armed; real_cleanup first')
      -- every precondition before the first world mutation
      local A = radiant.mods.require('stonehearth.ai.actions.drop_crafting_ingredients')
      assert(type(A) == 'table' and A.does == 'stonehearth:drop_crafting_ingredients', 'live drop action missing')
      assert(type(radiant.mods.require('stonehearth.ai.actions.drop_carrying_into_entity_adjacent_at')) == 'table', 'table drop action missing')
      local job_info = stonehearth.job:get_job_info(PLAYER, JOB)
      assert(job_info, 'no blacksmith job info')
      local recipe = _recipe(job_info)
      assert(recipe, 'no blacksmith recipe for ' .. PRODUCT)
      local n = tonumber(arg and arg.count) or 6
      local o = _ground(_origin(), tonumber(arg and arg.dx) or -16, tonumber(arg and arg.dz) or 14)

      local c = stonehearth.population:get_population(PLAYER):create_new_citizen()
      fx.crafter = c
      radiant.terrain.place_entity(c, o)
      c:add_component('stonehearth:job'):promote_to(JOB)
      local aic = c:get_component('stonehearth:ai')
      if aic then aic:add_custom_action(Hold); fx.hold = true end
      local cc = c:get_component('stonehearth:crafter')
      out.crafter_n = cc and 1 or 0
      out.hold_n = fx.hold and 1 or 0
      assert(cc, 'promotion gave no crafter component')

      local bench_uri = type(recipe.workshop) == 'table' and recipe.workshop.uri or recipe.workshop or BENCH
      local bench = radiant.entities.create_entity(bench_uri, { owner = PLAYER })
      fx.bench = bench
      radiant.terrain.place_entity(bench, _ground(o, 3, 0), { force_iconic = false })
      out.bench_uri = tostring(bench_uri)
      out.workshop_n = bench:get_component('stonehearth:workshop') and 1 or 0
      local tdata = radiant.entities.get_entity_data(bench, 'stonehearth:table')
      out.table_n = tdata and 1 or 0
      out.drop_offset = tdata and tdata.drop_offset and string.format('%g,%g,%g', tdata.drop_offset.x, tdata.drop_offset.y, tdata.drop_offset.z) or ''
      out.bench_facing = tonumber(radiant.entities.get_facing(bench)) or -1

      -- stand the crafter in the bench's adjacent region (the table drop action aborts otherwise)
      local dst = bench:get_component('destination')
      local adj = dst and dst:get_adjacent()
      if adj then
         local wr = radiant.entities.local_to_world(adj:get(), bench)
         local p = wr:get_closest_point(radiant.entities.get_world_location(c))
         radiant.entities.move_to(c, p)
      end
      out.adjacent_n = radiant.entities.is_adjacent_to(c, bench) and 1 or 0

      fx.order_list = job_info:get_order_list()
      local orders = fx.order_list._sv.orders
      local before = #orders
      fx.order_list:add_order(PLAYER, recipe, { type = 'make', amount = 1 })
      assert(#orders == before + 1, 'add_order did not append an order')
      fx.order = orders[#orders]
      fx.order_id = fx.order:get_id()
      if fx.order:get_enabled() then fx.order:toggle_enabled() end
      out.recipe_key = tostring(recipe.recipe_key)
      if arg and arg.cap ~= nil then
         -- a recipe override on this order only; the job's shared recipe table is never written
         local copy = {}
         for k, v in pairs(recipe) do copy[k] = v end
         copy.max_ingredients_to_animate_dropping = tonumber(arg.cap)
         fx.recipe_override = true
         fx.order._recipe = copy
      end
      out.cap = tonumber(fx.order:get_max_ingredients_to_animate_dropping()) or -1
      -- the crafter's own craft orchestrator may already have claimed an enabled village order (released at cleanup)
      fx.claimed = {}
      local cur = cc:get_current_order()
      if cur and cur:get_id() ~= fx.order_id then fx.claimed[#fx.claimed + 1] = cur end
      out.claimed_n = #fx.claimed
      cc:set_current_order(fx.order)

      -- real ingredients on the ground, picked up and packed the way collect_ingredient ends
      fx.items = {}
      local uris = _uris(recipe, n)
      for i = 1, n do
         local e = radiant.entities.create_entity(uris[i], { owner = PLAYER })
         fx.items[i] = e
         radiant.terrain.place_entity(e, _ground(o, 1, 1))
         assert(radiant.entities.pickup_item(c, e) ~= false, 'pickup refused for ingredient ' .. i)
         cc:add_carrying_to_crafting_items()
      end
      for _, i in ipairs(arg and arg.invalid or {}) do
         local e = fx.items[tonumber(i)]
         if e and e:is_valid() then radiant.entities.destroy_entity(e) end
      end
      local pack = 0
      for _ in pairs(cc:get_crafting_ingredients()) do pack = pack + 1 end
      out.pack0 = pack
      out.count = n
      out.fix_live_n = rawget(A, '_aoc_v595') == true and 1 or 0
      out.cell_ok = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_run(arg)
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      _start_run(arg)
      out.done_at_start = st.done
      out.cell_ok = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_restart(arg)
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      assert(st and st.done == 1, 'no finished run to restart')
      local cc = fx.crafter:get_component('stonehearth:crafter')
      out.hand_back_n = radiant.entities.get_carrying(fx.crafter) and 1 or 0
      cc:add_carrying_to_crafting_items()
      _start_run(arg)
      out.done_at_start = st.done
      out.cell_ok = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function _near(a, b)
   return a ~= nil and b ~= nil and math.abs(a.x - b.x) < 1e-3 and math.abs(a.y - b.y) < 1e-3 and math.abs(a.z - b.z) < 1e-3
end

function CELL.real_result()
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      assert(st, 'no run')
      out.done = st.done
      out.run_err = st.err or ''
      out.interrupted_n = st.interrupted and 1 or 0
      out.yields = st.yields
      out.drops = st.drops
      out.effects = table.concat(st.effects, ',')
      local carried = radiant.entities.get_carrying(fx.crafter)
      out.hand = carried and carried:is_valid() and tostring(carried:get_uri()) or ''
      local cc = fx.crafter:get_component('stonehearth:crafter')
      local pack = 0
      for _, item in pairs(cc and cc:get_crafting_ingredients() or {}) do if item and item:is_valid() then pack = pack + 1 end end
      out.pack = pack
      local tdata = radiant.entities.get_entity_data(fx.bench, 'stonehearth:table')
      local want
      if tdata and tdata.drop_offset then
         local d = tdata.drop_offset
         want = Point3(d.x, d.y, d.z):rotated(math.floor(radiant.entities.get_facing(fx.bench) + 0.5))
      end
      local bench, at_offset, uris = 0, 0, {}
      local ec = fx.bench:get_component('entity_container')
      if ec then
         for _, child in ec:each_child() do
            bench = bench + 1
            uris[#uris + 1] = tostring(child:get_uri())
            local m = child:get_component('mob')
            if want and m and _near(m:get_location(), want) then at_offset = at_offset + 1 end
         end
      end
      table.sort(uris)
      out.bench = bench
      out.bench_uris = table.concat(uris, ',')
      out.at_offset = at_offset
      local ws = fx.bench:get_component('stonehearth:workshop')
      local cp = ws and ws:get_crafting_progress_controller()
      out.cp_n = cp and 1 or 0
      local leases = cp and cp._ingredient_leases
      local nl = 0
      for _ in pairs(leases or {}) do nl = nl + 1 end
      out.cp_leases = cp and nl or -1
      out.lease_identity_n = (cp and fx.action and rawequal(leases, fx.action._item_leases)) and 1 or 0
      local cid = _id(fx.crafter)
      local leased, valid = 0, 0
      for _, item in ipairs(fx.items or {}) do
         if item:is_valid() then
            valid = valid + 1
            if _id(stonehearth.ai:get_ai_lease_owner(item)) == cid then leased = leased + 1 end
         end
      end
      out.valid_items = valid
      out.leased_by_crafter = leased
      out.workshop_set_n = (cc and _id(cc:get_current_workshop()) == _id(fx.bench)) and 1 or 0
      local cur = cc and cc:get_current_order()
      out.order_is_fixture_n = (cur and cur:get_id() == fx.order_id) and 1 or 0
      out.order_reset_n = st.order_reset and 1 or 0
      out.cap = fx.order and tonumber(fx.order:get_max_ingredients_to_animate_dropping()) or -1
      local V = _module()
      for k, v in pairs(V.counters) do out['v595_' .. k] = v end
      out.cell_active_n = V._cell_active and 1 or 0
      -- V-1131: where the foreign item ended, and whether the guard is on the live class
      out.drop_nows = st.drop_nows or 0
      out.hand_at_start = st.hand_at_start or 0
      if fx.hand then
         local h = fx.hand
         out.hand_item_valid_n = h:is_valid() and 1 or 0
         out.hand_item_carried_n = (carried and h:is_valid() and carried:is_valid() and carried:get_id() == h:get_id()) and 1 or 0
         local parent = h:is_valid() and radiant.entities.get_parent(h) or nil
         out.hand_item_parent = parent and tostring(parent:get_id()) or ''
         out.hand_item_in_world_n = (parent ~= nil and parent:get_id() == radiant._root_entity_id) and 1 or 0
      end
      local H = _hands_module()
      for k, v in pairs(H.counters) do out['v1131_' .. k] = v end
      out.v1131_live_n = rawget(radiant.mods.require('stonehearth.ai.actions.drop_crafting_ingredients'), '_aoc_v1131') == true and 1 or 0
      out.cell_ok = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_cleanup()
   local out = { cell_ok = 0, destroyed = 0 }
   local errs = {}
   local function try(label, fn)
      local okd, ed = pcall(fn)
      if not okd then errs[#errs + 1] = label .. ': ' .. tostring(ed) end
   end
   st = nil   -- a pending game-loop step of an abandoned run finds st changed and does nothing
   local V = _module()
   V._cell_active = false
   try('hands_module', function() _hands_module()._cell_active = false end)
   local cc = fx.crafter and fx.crafter:is_valid() and fx.crafter:get_component('stonehearth:crafter')
   try('hand_item', function()
      -- the foreign item of a V-1131 pass, wherever it ended (ground or hand)
      local h = fx.hand
      if h and h:is_valid() then
         local held = fx.crafter and fx.crafter:is_valid() and radiant.entities.get_carrying(fx.crafter)
         if held and held:is_valid() and held:get_id() == h:get_id() then radiant.entities.remove_carrying(fx.crafter) end
         radiant.entities.destroy_entity(h)
         out.destroyed = out.destroyed + 1
      end
   end)
   try('hand', function()
      if fx.crafter and fx.crafter:is_valid() then
         local held = radiant.entities.remove_carrying(fx.crafter)
         if held and held:is_valid() then radiant.entities.destroy_entity(held); out.destroyed = out.destroyed + 1 end
      end
   end)
   try('pack', function()
      if cc then
         local ids = {}
         for id in pairs(cc:get_crafting_ingredients()) do ids[#ids + 1] = id end
         for _, id in ipairs(ids) do cc:remove_crafting_item(id) end
      end
   end)
   try('items', function()
      for _, e in ipairs(fx.items or {}) do
         if e:is_valid() then radiant.entities.destroy_entity(e); out.destroyed = out.destroyed + 1 end
      end
   end)
   try('progress', function()
      local ws = fx.bench and fx.bench:is_valid() and fx.bench:get_component('stonehearth:workshop')
      if ws then ws:finish_crafting_progress() end
   end)
   try('crafter_refs', function()
      if cc then
         cc:set_current_order(nil)
         cc:set_current_workshop(nil)
      end
   end)
   try('bench', function()
      if fx.bench and fx.bench:is_valid() then radiant.entities.destroy_entity(fx.bench); out.destroyed = out.destroyed + 1 end
   end)
   try('order', function()
      if fx.order and fx.recipe_override then fx.order._recipe = fx.order._sv.recipe end
      if fx.order_list and fx.order_id then
         fx.order_list:remove_order(fx.order_id)
         out.order_gone_n = (fx.order_list:find_index_of(fx.order_id) == nil) and 1 or 0
      end
   end)
   try('claimed', function()
      -- a village order the fixture crafter's orchestrator claimed must not keep the crafter as a current crafter
      for _, o in ipairs(fx.claimed or {}) do o:set_crafting_status(fx.crafter, false) end
      out.claimed_released = #(fx.claimed or {})
   end)
   try('crafter', function()
      if fx.crafter and fx.crafter:is_valid() then
         if fx.hold then fx.crafter:get_component('stonehearth:ai'):remove_custom_action(Hold) end
         -- a registered crafter is never destroyed directly (batch273): back to worker first
         local okd, ed = pcall(function() fx.crafter:get_component('stonehearth:job'):promote_to('stonehearth:jobs:worker') end)
         out.demoted_n = okd and 1 or 0
         if not okd then errs[#errs + 1] = 'demote: ' .. tostring(ed) end
         out.crafter_gone_n = fx.crafter:get_component('stonehearth:crafter') == nil and 1 or 0
         if okd then
            radiant.entities.destroy_entity(fx.crafter)
            out.destroyed = out.destroyed + 1
         end
      end
   end)
   out.cleanup_err = table.concat(errs, ' | ')
   fx = {}
   out.cell_ok = 1
   return out
end

-- ---- natural delivery (G-963/G-994 shape) ----------------------------------------------------------------------------
-- The blacksmith's own crafting path: a fixture citizen promoted to blacksmith and levelled to the fuel oven recipe's
-- requirement, a real blacksmith bench in the inventory, and the recipe's own ingredients (5 stone + 1 clay) in the
-- world and the inventory. The page adds the order with add_order_command; the blacksmith's AI collects, walks to the
-- bench and runs the live drop action itself, whose recipe cap places the sixth ingredient instantly (the product's
-- bounded `V595 DELIVERED #1`). The cell flag stays down and nothing calls the action. Cleanup removes the order,
-- destroys what it created plus any fuel oven crafted after the bench (exact accounting) and changes the crafter back to
-- a worker (a registered crafter is never destroyed, G-963).
local dv = {}

local function _dv_state(out)
   local V = require 'patches.v595_dropcap'
   local c = V.counters
   for _, k in ipairs({ 'runs', 'animated', 'instant', 'saved', 'cell_saved', 'no_crafter', 'unknown_cap', 'delegated_mp' }) do
      out['d_' .. k] = (c[k] or 0) - ((dv.c0 and dv.c0[k]) or 0)
   end
   out.delivered = c.delivered or 0
   out.cell_flag_n = V._cell_active and 1 or 0
   local orders = 0
   pcall(function()
      for _, o in ipairs(dv.order_list._sv.orders or {}) do
         local r = o:get_recipe()
         if r and r.recipe_key == dv.recipe_key then orders = orders + 1; out.order_enabled_n = o:get_enabled() and 1 or 0 end
      end
   end)
   out.orders = orders
   local job = dv.crafter and dv.crafter:is_valid() and dv.crafter:get_component('stonehearth:job')
   out.crafter_level = job and tonumber(job:get_current_job_level()) or -1
   out.crafter_job = job and tostring(job:get_job_uri()) or ''
   local left = 0
   for _, e in ipairs(dv.items or {}) do if e:is_valid() then left = left + 1 end end
   out.fixture_items_left = left
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dv.crafter == nil, 'a delivery fixture is armed; cleanup first')
      local V = require 'patches.v595_dropcap'
      assert(V._cell_active ~= true, 'the cell flag must be down for the delivery')
      dv.c0 = {}
      for k, v in pairs(V.counters) do dv.c0[k] = v end
      dv.items, dv.uris = {}, {}
      local town = stonehearth.town:get_town(PLAYER)
      local o = town and town:get_landing_location()
      assert(o, 'no landing location')
      local at = radiant.terrain.get_point_on_terrain(Point3(o.x - 12, 0, o.z + 10))
      local c = stonehearth.population:get_population(PLAYER):create_new_citizen()
      dv.crafter = c
      radiant.terrain.place_entity(c, at)
      local job = c:add_component('stonehearth:job')
      job:promote_to(JOB)
      local job_info = stonehearth.job:get_job_info(PLAYER, JOB)
      local recipe = _recipe(job_info)
      assert(recipe, 'fuel oven recipe not in the blacksmith craftable recipes')
      dv.recipe_key = recipe.recipe_key
      local need = tonumber(recipe.level_requirement) or 1
      for _ = 1, 8 do
         if (tonumber(job:get_current_job_level()) or 0) >= need then break end
         job:level_up(true)
      end
      out.level_requirement = need
      out.unlocked_n = (not recipe.manual_unlock or job_info:manually_unlock_recipe(recipe.recipe_key)) and 1 or 0
      local bench = radiant.entities.create_entity(BENCH, { owner = PLAYER })
      dv.bench = bench
      radiant.terrain.place_entity(bench, radiant.terrain.get_point_on_terrain(Point3(at.x + 3, 0, at.z)), { force_iconic = false })
      out.workshop_n = bench:get_component('stonehearth:workshop') and 1 or 0
      local inv = stonehearth.inventory:get_inventory(PLAYER)
      if inv and not inv:contains_item(bench) then inv:add_item(bench) end
      out.bench_in_inventory_n = (inv and inv:contains_item(bench)) and 1 or 0
      for i, uri in ipairs({ STONE, STONE, STONE, STONE, STONE, CLAY }) do
         local e = radiant.entities.create_entity(uri, { owner = PLAYER })
         radiant.terrain.place_entity(e, radiant.terrain.get_point_on_terrain(Point3(at.x + 5 + i, 0, at.z - 2)), { force_iconic = false })
         if inv and not inv:contains_item(e) then inv:add_item(e) end
         dv.items[#dv.items + 1] = e
         dv.uris[e] = uri .. '#' .. tostring(e:get_id())
      end
      dv.order_list = job_info:get_order_list()
      out.recipe = recipe
      out.order_list = dv.order_list
      out.recipe_key = tostring(recipe.recipe_key)
      _dv_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_state()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dv.c0, 'delivery fixture not armed')
      _dv_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_cleanup()
   local out = { ok_n = 0, created = #(dv.items or {}) + (dv.bench and 1 or 0), destroyed = 0, already_invalid = 0, still_valid = 0,
                 products_destroyed = 0 }
   local errs = {}
   local ok, err = pcall(function()
      out.order_gone_n = 1
      if dv.order_list and dv.recipe_key then
         local okd, ed = pcall(function()
            for _, o in ipairs(dv.order_list._sv.orders or {}) do
               local r = o:get_recipe()
               if r and r.recipe_key == dv.recipe_key then dv.order_list:remove_order(o:get_id()); break end
            end
         end)
         if not okd then errs[#errs + 1] = 'order: ' .. tostring(ed) end
         for _, o in ipairs(dv.order_list._sv.orders or {}) do
            local r = o:get_recipe()
            if r and r.recipe_key == dv.recipe_key then out.order_gone_n = 0 end
         end
      end
      if dv.crafter and dv.crafter:is_valid() then
         local okd, ed = pcall(function() dv.crafter:get_component('stonehearth:job'):promote_to('stonehearth:jobs:worker') end)
         out.demoted_n = okd and 1 or 0
         if not okd then errs[#errs + 1] = 'demote: ' .. tostring(ed) end
      end
      -- fuel ovens crafted during the delivery: inventory items of the product uri created after the bench
      local floor_id = dv.bench and dv.bench:get_id() or math.huge
      pcall(function()
         local inv = stonehearth.inventory:get_inventory(PLAYER)
         local t = inv and inv:get_items_of_type(PRODUCT)
         for id, e in pairs((t and t.items) or {}) do
            if tonumber(id) and tonumber(id) > floor_id and e:is_valid() then
               local okd = pcall(radiant.entities.destroy_entity, e)
               if okd and not e:is_valid() then out.products_destroyed = out.products_destroyed + 1 end
            end
         end
      end)
      local all = {}
      if dv.bench then all[#all + 1] = dv.bench end
      for _, e in ipairs(dv.items or {}) do all[#all + 1] = e end
      for _, e in ipairs(all) do
         if not e:is_valid() then
            out.already_invalid = out.already_invalid + 1
         else
            local okd, ed = pcall(radiant.entities.destroy_entity, e)
            if okd and not e:is_valid() then out.destroyed = out.destroyed + 1 else out.still_valid = out.still_valid + 1; errs[#errs + 1] = 'destroy: ' .. tostring(ed) end
         end
      end
   end)
   out.destroy_err = table.concat(errs, ' | ')
   if not ok then out.err = tostring(err) end
   if ok and #errs == 0 and out.still_valid == 0 and out.order_gone_n == 1 and out.demoted_n == 1 then out.ok_n = 1 end
   dv = {}
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v595_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 95b8a45c
