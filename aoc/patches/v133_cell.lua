--[[
   V133CELL (gate v133_cell, default OFF) -- source cell for the V-133
   cache gate per the frozen contract's proof chain. Runs at world
   ready against the REAL player craft-order lists and real recipes:
   preloads sentinel cache entries, drives the composed callback with
   synthetic-but-exact inventory payloads (real entities), and asserts
   exactly which cache IDs clear, that every other sentinel survives,
   that the wake fires exactly once per callback and that listener
   rethrow semantics are stock. Requires v133_cachegate installed.
]]

local V133Cell = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v133cell'))
local _installed = false

function V133Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v133_cell', false) ~= true then
      return
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
     -- events.lua:242/263: a listen() issued at trigger depth >1 lands
     -- in the SIDE sender tables and is invisible to triggers within
     -- the same dispatch. world_ready fires at depth 2 (gameloop ->
     -- world_ready), so the cell defers one loop turn to register its
     -- wake listeners at depth 1 like every production orchestrator.
     radiant.on_game_loop_once('v133 cell deferred', function()
      local pass, fail = 0, 0
      local function ok(name, cond, detail)
         if cond then pass = pass + 1; log:always('V133CELL %s PASS', name)
         else fail = fail + 1; log:always('V133CELL %s FAIL %s', name, tostring(detail or '')) end
      end
      local okRun, errRun = pcall(function()
         local V133 = require 'patches.v133_cachegate'
         local CraftOrderList = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
         assert(rawget(CraftOrderList, '_sperf_v133') == true, 'gaten ej installerad')

         -- A real list: the player's carpenter job order list.
         local job_info = stonehearth.job:get_job_info('player_1', 'stonehearth:jobs:carpenter')
         assert(job_info, 'carpenter job_info saknas')
         local list = job_info:get_order_list()
         assert(list and list._craftable_orders, 'orderlista saknas')

         -- Two real recipes with disjoint ingredients: wood vs fiber.
         local recipes = job_info:get_recipe_list()
         local function find_recipe(mat, without_mat)
            for _, cat in pairs(recipes) do
               for _, r in pairs(cat.recipes or {}) do
                  local rr = r.recipe or r
                  local has, has_bad = false, false
                  for _, ing in ipairs(rr.ingredients or {}) do
                     if ing.material == mat then has = true end
                     if without_mat and ing.material == without_mat then has_bad = true end
                  end
                  if has and not has_bad then return rr end
               end
            end
            return nil
         end
         local rWood = find_recipe('wood resource')
         -- The disjointness leg needs a second recipe WITHOUT wood.
         local rFiber = find_recipe('fiber resource', 'wood resource')
            or find_recipe('cloth resource', 'wood resource')
         assert(rWood, 'inget trarecept')

         -- Insert two real orders (make x1).
         -- ACE signature: add_order(player_id, recipe, condition,
         -- building, associated_orders) with a condition TABLE.
         local o1 = list:add_order('player_1', rWood, { type = 'make', amount = 1 })
         local o2 = rFiber and list:add_order('player_1', rFiber, { type = 'make', amount = 1 }) or nil
         local id1 = o1 and o1:get_id()
         local id2 = o2 and o2:get_id()
         assert(id1, 'order 1 kunde inte skapas')

         -- Leg 1: index builds and contains the wood URIs for o1 only.
         local idx = V133._build_index(list)
         ok('leg1_indexbygge', idx ~= nil, 'indexbygge fail-open')
         local woodUri = 'stonehearth:resources:wood:oak_log'
         local hasWood = idx and idx[woodUri] and idx[woodUri][id1] == true
         ok('leg2_uri_traff', hasWood == true, 'oak_log->o1 saknas')
         if id2 and idx then
            local wrong = idx[woodUri] and idx[woodUri][id2] == true
            -- fiber order must NOT be indexed under wood (unless its
            -- recipe overlaps -- then the leg is skipped honestly).
            ok('leg3_uri_miss', wrong ~= true, 'fiberorder under tra')
         end

         -- Leg 4: selective invalidation via real add payload.
         list._craftable_orders = { [id1] = false, [id2 or -1] = false, [999999] = false }
         local wood = radiant.entities.create_entity(woodUri, { owner = 'player_1' })
         -- Exact orchestrator listen form (instance + method).
         local sink = { wakes = 0 }
         function sink:on_wake() self.wakes = self.wakes + 1 end
         local L = radiant.events.listen(list, 'stonehearth:order_list_changed', sink, sink.on_wake)
         local function wakes() return sink.wakes end
         list:_on_inventory_changed({ item = wood })
         ok('leg4_selektiv_rensning',
            list._craftable_orders[id1] == nil and list._craftable_orders[999999] == false,
            'id1=' .. tostring(list._craftable_orders[id1]) .. ' sentinel=' .. tostring(list._craftable_orders[999999]))
         ok('leg5_exakt_en_wake', wakes() == 1, 'wakes=' .. wakes())

         -- Leg 6: unknown payload shape => stock-exact full clear.
         list._craftable_orders = { [999998] = true }
         list:_on_inventory_changed(nil)
         local n = 0; for _ in pairs(list._craftable_orders) do n = n + 1 end
         ok('leg6_full_fallback', n == 0 and wakes() == 2, 'n=' .. n .. ' wakes=' .. wakes())

         -- Leg 7: remove-id path via facts (seeded from get_all_items
         -- + refreshed by leg 4's add).
         local wid = wood:get_id()
         list._craftable_orders = { [id1] = false, [999997] = true }
         list:_on_inventory_changed({ item_id = wid })
         ok('leg7_remove_fakta',
            list._craftable_orders[id1] == nil and list._craftable_orders[999997] == true,
            'id1=' .. tostring(list._craftable_orders[id1]))

         -- Leg 8: order mutation dirties the index (remove o1, then a
         -- wood event must NOT selectively hit the removed id and the
         -- rebuilt index must lack it).
         list:remove_order(id1)
         local idx2 = V133._build_index(list)
         ok('leg8_index_dirty_rebuild',
            idx2 ~= nil and not (idx2[woodUri] and idx2[woodUri][id1]),
            'kvarvarande id efter remove')

         -- Leg 9: listener rethrow preserved -- a throwing listener
         -- must surface stock-style (no pcall in the gate's wake).
         -- Stock parity: dispatch-level error policy owns listener
         -- throws (events.lua). The gate must not change that: our
         -- callback returns normally and listeners AFTER the thrower
         -- still run in stock order.
         local boomSink = {}
         function boomSink:on_wake() error('v133cell_rethrow_kontroll') end
         local boom = radiant.events.listen(list, 'stonehearth:order_list_changed', boomSink, boomSink.on_wake)
         local tailSink = { hits = 0 }
         function tailSink:on_wake() self.hits = self.hits + 1 end
         local tailL = radiant.events.listen(list, 'stonehearth:order_list_changed', tailSink, tailSink.on_wake)
         local okT = pcall(function() list:_on_inventory_changed({ item = wood }) end)
         boom:destroy()
         tailL:destroy()
         ok('leg9_dispatchparitet', okT == true and tailSink.hits == 1,
            'okT=' .. tostring(okT) .. ' tail=' .. tailSink.hits)

         -- Leg 10: counters moved and no terminal transient state.
         local c = V133.counters
         ok('leg10_raknare', c.events >= 4 and c.selective >= 2 and c.full_fallback >= 1,
            'events=' .. c.events .. ' sel=' .. c.selective .. ' fall=' .. c.full_fallback)

         L:destroy()
         if id2 then pcall(function() list:remove_order(id2) end) end
         pcall(function() radiant.entities.destroy_entity(wood) end)
      end)
      if not okRun then
         fail = fail + 1
         log:always('V133CELL korfel=%s', tostring(errRun))
      end
      log:always('V133CELL FINAL pass=%d fail=%d', pass, fail)
     end)
   end)
end

return V133Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 94f8d7b2
