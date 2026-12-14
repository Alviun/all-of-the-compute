--[[
   V-512 census fixture (route aoc:drive_v512 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, disposable worlds). One synchronous RPC with the sim paused, torn down before it returns:
     1. player_1's carpenter list and its crafter info (warmed through the list's own getter); every existing order id
        of every list the crafter info knows is recorded;
     2. a carpenter make recipe with material ingredients and four other carpenter recipes are chosen by key order;
        six maintain orders are inserted through ACE's insert_order (no smart-crafting recursion): the four recipes
        and two more copies of the first one (a recipe repeated inside one helper call);
     3. ONE real make add_order through the live class (the census wrappers in the census leg) with
        V512._cell_active raised only around that call;
     4. every order id that did not exist before is removed through its own list's remove_order; speed restored.
   The reply carries the cell bucket of the census (zero when the census is off) and the carrier's own facts.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v512_cell'))
local JOB = 'stonehearth:jobs:carpenter'
local KINDS = { 'orders', 'secondary_orders', 'auto_craft_orders' }

local function V()
   local m = require 'patches.v512_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function all_ids(ci)
   local ids, total = {}, 0
   for _, l in ipairs(ci:get_order_lists() or {}) do
      for _, key in ipairs(KINDS) do
         for _, o in ipairs((l._sv and l._sv[key]) or {}) do
            ids[o:get_id()] = l
            total = total + 1
         end
      end
   end
   return ids, total
end

local function sorted_keys(t)
   local keys = {}
   for k in pairs(t or {}) do keys[#keys + 1] = k end
   table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
   return keys
end

local function material_recipe(r)
   if type(r) ~= 'table' or r.is_auto_craft or type(r.ingredients) ~= 'table' or #r.ingredients == 0 then return false end
   local mats = 0
   for _, ing in ipairs(r.ingredients) do
      if type(ing.material) == 'string' then mats = mats + 1 elseif type(ing.uri) ~= 'string' then return false end
   end
   return mats > 0
end

function CELL.run()
   local out = { ok_n = 0 }
   local Vm = V()
   local COL = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
   out.census_live_n = rawget(COL, '_aoc_v512c') == true and 1 or 0
   out.wrapped_n = (Vm.helper_wrapper ~= nil and rawget(COL, '_get_ingredient_amount_in_order_list') == Vm.helper_wrapper) and 1 or 0
   local nat0 = Vm.stats('natural').calls
   local speed
   pcall(function() speed = stonehearth.game_speed:get_game_speed() end)
   pcall(function() stonehearth.game_speed:set_game_speed(0, true) end)
   local ci, before, reserved0 = nil, nil, {}
   local recipe
   local ok, err = pcall(function()
      local ji = stonehearth.job:get_jobs_controller('player_1'):get_job(JOB)
      assert(ji, 'carpenter job_info missing')
      local ol = ji:get_order_list()
      assert(ol, 'carpenter order list missing')
      ci = ol:_get_crafter_info()
      assert(ci, 'crafter info missing')
      local total
      before, total = all_ids(ci)
      out.orders_before = total
      out.lists = #(ci:get_order_lists() or {})
      -- the carrier and the maintain recipes, by key order
      local keys = sorted_keys(ji._all_recipes)
      local maint = {}
      for _, k in ipairs(keys) do
         local r = ji._all_recipes[k]
         if not recipe and material_recipe(r) and r.recipe_name then
            recipe = r
            out.recipe = tostring(k)
         elseif type(r) == 'table' and r.recipe_name and not r.is_auto_craft and #maint < 4 then
            maint[#maint + 1] = r
         end
      end
      assert(recipe, 'no carpenter recipe with material ingredients')
      assert(#maint == 4, 'fewer than four other carpenter recipes')
      out.ingredients = #recipe.ingredients
      local mats = 0
      for _, ing in ipairs(recipe.ingredients) do
         if ing.material then mats = mats + 1 end
         local id = ing.uri or ing.material
         reserved0[id] = ci:get_reserved_ingredients(id)
      end
      out.material_ingredients = mats
      for i, r in ipairs({ maint[1], maint[2], maint[3], maint[4], maint[1], maint[1] }) do
         ol:insert_order('player_1', r, { type = 'maintain', at_least = 1 })
         out.maint_inserted = i
      end
      Vm.reset_cell()
      -- the carrier needs ACE's per-player 'auto_craft_recipe_dependencies' (ace_craft_order_list add_order :252, otherwise
      -- insert_order without the ingredient loop); the cell turns it on for its own add_order and restores the exact
      -- previous raw value (unset stays unset)
      local cs = stonehearth.client_state
      local had, prev = false, nil
      pcall(function()
         local t = cs:get_client_gameplay_settings('player_1', 'stonehearth_ace')
         if type(t) == 'table' and t.auto_craft_recipe_dependencies ~= nil then had, prev = true, t.auto_craft_recipe_dependencies end
      end)
      out.autoqueue_before = had and tostring(prev) or 'unset'
      local okS = pcall(function() cs:set_client_gameplay_setting('player_1', 'stonehearth_ace', 'auto_craft_recipe_dependencies', true) end)
      out.autoqueue_set_n = okS and 1 or 0
      Vm._cell_active = true
      local okA, res = pcall(function() return ol:add_order('player_1', recipe, { type = 'make', amount = 1 }) end)
      Vm._cell_active = false
      local okR = pcall(function() cs:set_client_gameplay_setting('player_1', 'stonehearth_ace', 'auto_craft_recipe_dependencies', prev) end)
      local after
      pcall(function()
         local t = cs:get_client_gameplay_settings('player_1', 'stonehearth_ace')
         after = type(t) == 'table' and t.auto_craft_recipe_dependencies or nil
      end)
      out.autoqueue_restored_n = (okR and after == prev) and 1 or 0
      out.carrier_ok_n = okA and 1 or 0
      if not okA then out.carrier_err = tostring(res) end
      out.order_created_n = (okA and type(res) == 'table' and res ~= true and res.get_id ~= nil) and 1 or 0
   end)
   Vm._cell_active = false
   if ok then out.ok_n = 1 else out.err = tostring(err) end

   -- the census's cell bucket
   local st = Vm.stats('cell')
   out.calls, out.consumer, out.other = st.calls, st.consumer, st.other
   out.gate_pass, out.gate_fail, out.parity_ok, out.parity_bad, out.cand_err = st.gate_pass, st.gate_fail, st.parity_ok, st.parity_bad, st.cand_err
   out.maint_orders, out.maint_unique, out.repeat_calls, out.make_orders = st.maint_orders, st.maint_unique, st.maint_repeat_calls, st.make_orders
   out.outer_normal, out.recursive, out.max_depth = st.outer_normal, st.recursive, st.max_depth
   out.orig_us, out.cand_us = math.floor(st.orig_us + 0.5), math.floor(st.gate_us + 0.5)
   local parts = {}
   for k, v in pairs(st.reasons) do if v > 0 then parts[#parts + 1] = k .. '=' .. v end end
   table.sort(parts)
   out.reasons = table.concat(parts, ',')
   out.first_bad = st.first_bad
   out.natural_delta = Vm.stats('natural').calls - nat0

   -- teardown: every order id that did not exist before, removed through its own list
   out.teardown_ok_n, out.removed, out.left = 0, 0, -1
   local okT, errT = pcall(function()
      if ci and before then
         -- up to three passes: removing a recursive parent can leave or re-add its child orders
         local left, kept = 0, {}
         for pass = 1, 3 do
            local now = all_ids(ci)
            local any = false
            for id, l in pairs(now) do
               if before[id] == nil then
                  any = true
                  local okr, r = pcall(function() return l:remove_order(id) end)
                  if okr and r then out.removed = out.removed + 1 end
               end
            end
            out.teardown_passes = pass
            if not any then break end
         end
         for id, l in pairs(all_ids(ci)) do
            if before[id] == nil then
               left = left + 1
               local name = '?'
               pcall(function()
                  for _, key in ipairs(KINDS) do
                     for _, o in ipairs((l._sv and l._sv[key]) or {}) do
                        if o:get_id() == id then name = tostring(o:get_recipe() and o:get_recipe().recipe_name) .. '/' .. key end
                     end
                  end
               end)
               kept[#kept + 1] = tostring(id) .. ':' .. name
            end
         end
         out.left = left
         out.left_orders = table.concat(kept, ',')
         local same = 1
         for id, v in pairs(reserved0) do if ci:get_reserved_ingredients(id) ~= v then same = 0 end end
         out.reserved_restored_n = same
      end
   end)
   out.teardown_ok_n = okT and 1 or 0
   if not okT then out.teardown_err = tostring(errT) end
   if speed then pcall(function() stonehearth.game_speed:set_game_speed(speed, true) end) end
   log:always('V512CELL run ok=%d census=%d recipe=%s ingredients=%s lists=%s consumer=%d gate=%d/%d parity_bad=%d maint=%d unique=%d repeat=%d removed=%d left=%d err=%s',
      out.ok_n, out.census_live_n, tostring(out.recipe), tostring(out.ingredients), tostring(out.lists), out.consumer, out.gate_pass,
      out.gate_fail, out.parity_bad, out.maint_orders, out.maint_unique, out.repeat_calls, out.removed, out.left, tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v512_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 095cb12b
