--[[
   V-643 real carrier on demand (route aoc:drive_v643 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Real items on the ground near the village origin (the usable item tracker
   admits ground items: useable_item_tracker.lua:37-42) -- one ogre bone (material tags bone+resource+strong), one oak
   log and one gold flakes -- registered in player_1's inventory, and a disposable DISABLED request order on the real
   mason giant_bone_short_sword recipe (its job info is created lazily; the village has no mason, and a disabled
   order is never collected). The order's live has_ingredients() is asked: the shipped body says true with a single
   ogre bone (positive control), the fix says false; a plain bone added makes both true. The module's pure snapshot +
   matching is also computed in both legs as the oracle. Cleanup destroys the items and removes the order.
     real_setup             items + order
     real_check             one live has_ingredients (cell provenance) + the pure oracle
     real_add{uri}          one more real item on the ground
     real_cleanup           destroy items, remove the order, provenance off
     single_check           V-988: a one-ingredient order asked with the fast path as installed and flipped
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local PLAYER = 'player_1'
local JOB = 'stonehearth:jobs:mason'
local PRODUCT = 'stonehearth_ace:weapons:giant_bone_short_sword'
local ITEMS = { 'stonehearth:resources:ogre_bone', 'stonehearth:resources:wood:oak_log', 'stonehearth:refined:gold_flakes' }
-- ACE's alias (stock has no plain bone resource): tags bone + resource
local PLAIN_BONE = 'stonehearth_ace:resources:bone:bone_material'

local fx = { items = {} }

local function _module()
   local V = require 'patches.v643_feasibility'
   assert(type(V) == 'table', 'v643 module missing')
   return V
end

local function _counters(out)
   local V = _module()
   local c = V.counters
   out.v643_module_n = c and 1 or 0
   if c then for k, v in pairs(c) do out['v643_' .. k] = v end end
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town(PLAYER)
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population(PLAYER):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin (landing location or citizen)')
   return o
end

local function _tracking()
   local inv = stonehearth.inventory:get_inventory(PLAYER)
   local tracker = inv and inv:get_item_tracker('stonehearth:usable_item_tracker')
   return inv, tracker and tracker:get_tracking_data()
end

local function _place(uri, dx, dz)
   local o = _origin()
   local at
   pcall(function() at = radiant.terrain.get_point_on_terrain(Point3(o.x + dx, 0, o.z + dz)) end)
   assert(at, 'no terrain point for ' .. uri)
   local e = radiant.entities.create_entity(uri, { owner = PLAYER })
   radiant.terrain.place_entity(e, at, { force_iconic = false })
   local inv = _tracking()
   inv:add_item(e)
   fx.items[#fx.items + 1] = e
   fx.uris = fx.uris or {}
   fx.uris[e] = uri .. '#' .. tostring(e:get_id())
   return e
end

local function _usable_n(uri)
   local _, td = _tracking()
   if not td or not td:contains(uri) then return 0 end
   local d = td:get(uri)
   local n = 0
   for _ in pairs(d and d.items or {}) do n = n + 1 end
   return n
end

function CELL.real_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.order == nil, 'carrier already armed; real_cleanup first')
      local dx = 6
      for i, uri in ipairs(ITEMS) do
         _place(uri, dx + i * 2, 4)
      end
      out.items = #fx.items
      out.usable_ogre = _usable_n(ITEMS[1])
      out.usable_log = _usable_n(ITEMS[2])
      out.usable_gold = _usable_n(ITEMS[3])
      out.usable_bone = _usable_n(PLAIN_BONE)
      local job_info = stonehearth.job:get_job_info(PLAYER, JOB)
      assert(job_info, 'no mason job info for player_1')
      fx.order_list = job_info:get_order_list()
      -- ACE keeps an ARRAY of recipes per product uri in _craftable_recipes (ace_job_info_controller.lua:1-2, 334);
      -- batch213 read the array as a recipe. Take the first entry (a bare recipe table is accepted too).
      local recipes = job_info._craftable_recipes and job_info._craftable_recipes[PRODUCT]
      local recipe = type(recipes) == 'table' and (recipes[1] or (recipes.ingredients and recipes)) or nil
      assert(recipe, 'giant bone short sword recipe not in the mason craftable recipes')
      out.recipe_key = tostring(recipe.recipe_key)
      out.ingredients = #recipe.ingredients
      local orders = fx.order_list._sv.orders
      local before = #orders
      fx.order_list:add_order(PLAYER, recipe, { type = 'make', amount = 1 })
      assert(#orders == before + 1, 'add_order did not append')
      fx.order = orders[#orders]
      fx.order_id = fx.order:get_id()
      if fx.order:get_enabled() then fx.order:toggle_enabled() end
      out.order_id = fx.order_id
      out.enabled_n = fx.order:get_enabled() and 1 or 0
      out.tracking_bound_n = fx.order._usable_item_tracking_data and 1 or 0
      local C = radiant.mods.require('stonehearth.components.workshop.craft_order')
      out.wrapped_n = rawget(C, '_aoc_v643') and 1 or 0
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_check(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.order, 'no carrier armed')
      local V = _module()
      local c = V.counters
      local before = { vetoed = c.vetoed, cell_vetoed = c.cell_vetoed, matched = c.matched, disjoint_fast = c.disjoint_fast, not_admitted = c.not_admitted, calls = c.calls, delivered = c.delivered }
      out.usable_ogre = _usable_n(ITEMS[1])
      out.usable_bone = _usable_n(PLAIN_BONE)
      V._cell_active = true
      local okr, ready = pcall(function() return fx.order:has_ingredients() end)
      V._cell_active = false
      assert(okr, 'has_ingredients threw: ' .. tostring(ready))
      out.ready_n = ready and 1 or 0
      -- the pure oracle on the same order, both legs
      local reqs, why = V._snapshot(fx.order)
      if reqs then
         local feasible, how = V._feasible(reqs)
         out.oracle_feasible_n = feasible and 1 or 0
         out.oracle_how = tostring(how)
         local sizes = {}
         for i, r in ipairs(reqs) do sizes[i] = tostring(#r.ids) end
         out.oracle_candidates = table.concat(sizes, ',')
      else
         out.oracle_feasible_n = -1
         out.oracle_how = 'not_admitted:' .. tostring(why)
      end
      for k, v in pairs(before) do out['d_' .. k] = c[k] - v end
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_add(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.order, 'no carrier armed')
      local uri = tostring(arg and arg.uri or PLAIN_BONE)
      _place(uri, 6 + #fx.items * 2, 6)
      out.uri = uri
      out.usable_after = _usable_n(uri)
      out.items = #fx.items
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- V-988: a real one-ingredient mason recipe (stock bird bath: 1 stone resource) with one real stone on the ground. The
-- disposable disabled order is asked twice: once with the fast path as the leg installed it, once with it flipped by the
-- cell, so both legs compare the snapshot path with the fast path on the same live order. real_cleanup tears it down.
local SINGLE_PRODUCT = 'stonehearth:decoration:bird_bath'
local STONE = 'stonehearth:resources:stone:hunk_of_stone'
function CELL.single_check(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.order == nil, 'carrier already armed; real_cleanup first')
      _place(STONE, 8, -4)
      out.items = #fx.items
      out.usable_stone = _usable_n(STONE)
      local job_info = stonehearth.job:get_job_info(PLAYER, JOB)
      assert(job_info, 'no mason job info for player_1')
      fx.order_list = job_info:get_order_list()
      local recipes = job_info._craftable_recipes and job_info._craftable_recipes[SINGLE_PRODUCT]
      local recipe = type(recipes) == 'table' and (recipes[1] or (recipes.ingredients and recipes)) or nil
      assert(recipe, 'bird bath recipe not in the mason craftable recipes')
      out.recipe_key = tostring(recipe.recipe_key)
      out.ingredients = #recipe.ingredients
      local orders = fx.order_list._sv.orders
      local before = #orders
      fx.order_list:add_order(PLAYER, recipe, { type = 'make', amount = 1 })
      assert(#orders == before + 1, 'add_order did not append')
      fx.order = orders[#orders]
      fx.order_id = fx.order:get_id()
      if fx.order:get_enabled() then fx.order:toggle_enabled() end
      out.enabled_n = fx.order:get_enabled() and 1 or 0
      out.tracking_bound_n = fx.order._usable_item_tracking_data and 1 or 0
      local V = _module()
      local c = V.counters
      out.installed_fast_n = V.single_fast and 1 or 0
      local keys = { 'calls', 'single_fast', 'disjoint_fast', 'not_admitted', 'matched', 'vetoed', 'cell_vetoed' }
      local function ask(prefix)
         local b = {}
         for _, k in ipairs(keys) do b[k] = c[k] or 0 end
         V._cell_active = true
         local okr, ready = pcall(function() return fx.order:has_ingredients() end)
         V._cell_active = false
         assert(okr, 'has_ingredients threw: ' .. tostring(ready))
         out[prefix .. 'ready'] = (ready == true) and 1 or 0
         for _, k in ipairs(keys) do out[prefix .. k] = (c[k] or 0) - b[k] end
      end
      ask('a_')
      local saved = V.single_fast
      V.single_fast = not saved
      local okf, ferr = pcall(ask, 'b_')
      V.single_fast = saved
      assert(okf, ferr)
      out.restored_fast_n = (V.single_fast == saved) and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- G-994: every created object is classified (already invalid / destroyed / still valid) and the order's removal is
-- read back; a failed cleanup never reports ok.
function CELL.real_cleanup()
   local out = { ok_n = 0, created = #fx.items, destroyed = 0, already_invalid = 0, still_valid = 0, gone_uris = '' }
   local ok, err = pcall(function()
      local gone = {}
      for _, e in ipairs(fx.items) do
         local uri = fx.uris and fx.uris[e] or '?'
         if not e:is_valid() then
            out.already_invalid = out.already_invalid + 1
            gone[#gone + 1] = uri
         else
            local okd = pcall(radiant.entities.destroy_entity, e)
            if okd and not e:is_valid() then out.destroyed = out.destroyed + 1 else out.still_valid = out.still_valid + 1 end
         end
      end
      out.gone_uris = table.concat(gone, ',')
      out.order_gone_n = 1
      if fx.order_list and fx.order_id then
         pcall(function() fx.order_list:remove_order(fx.order_id) end)
         out.order_gone_n = (fx.order_list:find_index_of(fx.order_id) == nil) and 1 or 0
      end
      local okm, V = pcall(_module)
      if okm and V then V._cell_active = false end
      _counters(out)
   end)
   if not ok then out.err = tostring(err) end
   if ok and out.still_valid == 0 and out.order_gone_n == 1 then out.ok_n = 1 end
   fx = { items = {} }
   return out
end

-- ---- natural delivery (G-994) -----------------------------------------------------------------------------------------
-- The mason's own readiness path: a fixture citizen promoted to mason and levelled to the recipe's requirement, the
-- recipe unlocked with the job info's own manually_unlock_recipe (the route V-596's delivery used; the harness world is
-- never saved), a real bench of the recipe's workshop in the inventory, and the three fixture items (one ogre bone, one
-- oak log, one gold flakes) in the usable tracker. The page adds the order with add_order_command; the mason's AI then
-- reaches ace_craft_order_list _get_next_order -> has_ingredients by itself. The cell flag stays down and nothing calls
-- readiness. Cleanup removes the order, destroys what it created (exact accounting) and changes the mason back to a
-- worker (a registered crafter is never destroyed, G-963).
local dv = {}

local function _dv_state(out)
   local V = _module()
   local c = V.counters
   for _, k in ipairs({ 'calls', 'vetoed', 'cell_vetoed', 'matched', 'disjoint_fast', 'not_admitted', 'stock_false', 'delivered' }) do
      out['d_' .. k] = (c[k] or 0) - ((dv.c0 and dv.c0[k]) or 0)
   end
   out.delivered = c.delivered or 0
   out.cell_flag_n = V._cell_active and 1 or 0
   out.usable_ogre = _usable_n(ITEMS[1])
   out.usable_bone = _usable_n(PLAIN_BONE)
   local orders, craftable = 0, 'none'
   pcall(function()
      for i, o in ipairs(dv.order_list._sv.orders or {}) do
         local r = o:get_recipe()
         if r and r.recipe_key == dv.recipe_key then
            orders = orders + 1
            out.order_id = o:get_id()
            out.order_index = i
            out.order_enabled_n = o:get_enabled() and 1 or 0
            local cf = dv.order_list._craftable_orders and dv.order_list._craftable_orders[o:get_id()]
            craftable = (cf == nil) and 'nil' or tostring(cf)
         end
      end
      out.list_paused_n = (dv.order_list.is_paused and dv.order_list:is_paused()) and 1 or 0
   end)
   out.orders = orders
   out.craftable_cache = craftable
   local job = dv.crafter and dv.crafter:is_valid() and dv.crafter:get_component('stonehearth:job')
   out.crafter_level = job and tonumber(job:get_current_job_level()) or -1
   out.crafter_job = job and tostring(job:get_job_uri()) or ''
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dv.crafter == nil and fx.order == nil, 'a fixture is armed; cleanup first')
      local V = _module()
      assert(V._cell_active ~= true, 'the cell flag must be down for the delivery')
      dv.c0 = {}
      for k, v in pairs(V.counters) do dv.c0[k] = v end
      dv.items, dv.uris = {}, {}
      local pop = stonehearth.population:get_population(PLAYER)
      local o = _origin()
      local at = radiant.terrain.get_point_on_terrain(Point3(o.x + (tonumber(arg and arg.dx) or -14), 0, o.z + (tonumber(arg and arg.dz) or -12)))
      local c = pop:create_new_citizen()
      dv.crafter = c
      radiant.terrain.place_entity(c, at)
      local job = c:add_component('stonehearth:job')
      job:promote_to(JOB)
      local job_info = stonehearth.job:get_job_info(PLAYER, JOB)
      local recipes = job_info._craftable_recipes and job_info._craftable_recipes[PRODUCT]
      local recipe = type(recipes) == 'table' and (recipes[1] or (recipes.ingredients and recipes)) or nil
      assert(recipe, 'giant bone short sword recipe not in the mason craftable recipes')
      dv.recipe_key = recipe.recipe_key
      local need = tonumber(recipe.level_requirement) or 1
      for _ = 1, 8 do
         if (tonumber(job:get_current_job_level()) or 0) >= need then break end
         job:level_up(true)
      end
      out.level_requirement = need
      out.manual_unlock_n = recipe.manual_unlock and 1 or 0
      out.unlocked_n = (not recipe.manual_unlock or job_info:manually_unlock_recipe(recipe.recipe_key)) and 1 or 0
      local bench_uri = type(recipe.workshop) == 'table' and recipe.workshop.uri or recipe.workshop
      local bench = radiant.entities.create_entity(bench_uri, { owner = PLAYER })
      dv.bench = bench
      radiant.terrain.place_entity(bench, radiant.terrain.get_point_on_terrain(Point3(at.x + 3, 0, at.z)), { force_iconic = false })
      out.bench_uri = tostring(bench_uri)
      out.workshop_n = bench:get_component('stonehearth:workshop') and 1 or 0
      local inv = stonehearth.inventory:get_inventory(PLAYER)
      if inv and not inv:contains_item(bench) then inv:add_item(bench) end
      out.bench_in_inventory_n = (inv and inv:contains_item(bench)) and 1 or 0
      for i, uri in ipairs(ITEMS) do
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
   local out = { ok_n = 0, created = #(dv.items or {}) + (dv.bench and 1 or 0), destroyed = 0, already_invalid = 0, still_valid = 0, gone_uris = '' }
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
      local gone = {}
      local all = {}
      if dv.bench then all[#all + 1] = dv.bench end
      for _, e in ipairs(dv.items or {}) do all[#all + 1] = e end
      for _, e in ipairs(all) do
         if not e:is_valid() then
            out.already_invalid = out.already_invalid + 1
            gone[#gone + 1] = (dv.uris and dv.uris[e]) or 'bench'
         else
            local okd, ed = pcall(radiant.entities.destroy_entity, e)
            if okd and not e:is_valid() then out.destroyed = out.destroyed + 1 else out.still_valid = out.still_valid + 1; errs[#errs + 1] = 'destroy: ' .. tostring(ed) end
         end
      end
      out.gone_uris = table.concat(gone, ',')
      if dv.crafter and dv.crafter:is_valid() then
         local okd, ed = pcall(function() dv.crafter:get_component('stonehearth:job'):promote_to('stonehearth:jobs:worker') end)
         out.demoted_n = okd and 1 or 0
         if not okd then errs[#errs + 1] = 'demote: ' .. tostring(ed) end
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
   assert(type(f) == 'function' and cmd ~= 'drive', 'v643_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e2fc3707
