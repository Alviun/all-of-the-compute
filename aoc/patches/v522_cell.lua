--[[
   V-522 fixture (route aoc:drive_v522 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only, disposable worlds).

   Real orders on player_1's carpenter list through ACE's own add_order /
   toggle_order_priority: A and B bound to a building id (B moved to Secondary the
   way the UI's priority toggle does), C unrelated (no building). The sim is paused
   so no crafter starts on them. `demolish` then runs the real demolition chain
   from the player's jobs controller (AcePlayerJobsController:237-241 ->
   AceJobInfoController:120-124 -> AceCraftOrderList:847-857, replica or stock)
   for that building id; `state` reads both lists, the caches and the counters.
     setup     pause, create A/B/C, toggle B to Secondary
     demolish  jobs_controller:remove_craft_orders_for_building(BID) (V522._cell_active)
     state     per order: present, list; primary/secondary counts; caches; counters
     teardown  remove leftovers through remove_order, restore speed
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v522cell'))
local JOB = 'stonehearth:jobs:carpenter'
local BID = 900000522

local fx = { list = nil, job_info = nil, a = nil, b = nil, c = nil, speed = nil, recipe = '' }

local function _v522()
   local m = require 'patches.v522_demolition'
   return m
end

local function _jobs()
   return stonehearth.job:get_jobs_controller('player_1')
end

local function _order_list()
   local jc = _jobs()
   local ji = jc and jc:get_job(JOB)
   assert(ji, 'carpenter job_info missing')
   local ol = ji:get_order_list()
   assert(ol, 'carpenter order list missing')
   return ol, ji
end

local function _pick_recipe(ji)
   local best
   for key, recipe in pairs(ji._all_recipes or {}) do
      if type(recipe) == 'table' and not recipe.is_auto_craft and recipe.recipe_name then
         if not best or tostring(key) < tostring(best.key) then best = { key = key, recipe = recipe } end
      end
   end
   assert(best, 'no non-auto-craft carpenter recipe')
   return best.recipe, best.key
end

local function _set_speed(speed)
   pcall(function() stonehearth.game_speed:set_game_speed(speed, true) end)
end

local function _where(ol, id)
   if not id then return 'none' end
   local i, list = ol:find_index_of(id)
   if not i then return 'absent' end
   if list == ol._sv.orders then return 'primary' end
   if list == ol._sv.secondary_orders then return 'secondary' end
   return 'other'
end

function CELL.setup()
   local ol, ji = _order_list()
   fx.list, fx.job_info = ol, ji
   pcall(function() fx.speed = stonehearth.game_speed:get_game_speed() end)
   _set_speed(0)
   local recipe, key = _pick_recipe(ji)
   fx.recipe = tostring(key)
   local n0 = #ol._sv.orders
   -- ACE add_order returns the created order (:358); 'make' orders land in _sv.orders.
   local a = ol:add_order('player_1', recipe, { type = 'make', amount = 1 }, BID)
   local b = ol:add_order('player_1', recipe, { type = 'make', amount = 1 }, BID)
   local c = ol:add_order('player_1', recipe, { type = 'make', amount = 1 })
   assert(type(a) == 'table' and type(b) == 'table' and type(c) == 'table' and a ~= b and b ~= c, 'add_order did not return three distinct orders')
   fx.a, fx.b, fx.c = a:get_id(), b:get_id(), c:get_id()
   -- The UI's priority toggle path: B goes to the top of the Secondary list, building_id intact.
   ol:toggle_order_priority(fx.b)
   log:always('V522FIX setup recipe=%s a=%d b=%d c=%d primary_before=%d where a=%s b=%s c=%s bid_b=%s',
      fx.recipe, fx.a, fx.b, fx.c, n0, _where(ol, fx.a), _where(ol, fx.b), _where(ol, fx.c), tostring(b:get_building_id()))
   return { ok = true, ok_n = 1, recipe = fx.recipe, a = fx.a, b = fx.b, c = fx.c,
            where_a = _where(ol, fx.a), where_b = _where(ol, fx.b), where_c = _where(ol, fx.c),
            b_building_id = b:get_building_id() or -1, bid = BID }
end

function CELL.demolish()
   local V522 = _v522()
   V522._cell_active = true
   local ok, err = pcall(function() _jobs():remove_craft_orders_for_building(BID) end)
   V522._cell_active = false
   log:always('V522FIX demolish ok=%s err=%s', tostring(ok), ok and '' or tostring(err))
   return { ok = ok, ok_n = ok and 1 or 0, err = ok and '' or tostring(err) }
end

function CELL.state()
   local ol = fx.list or (_order_list())
   local V522 = _v522()
   local c = V522.counters or {}
   local COL = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
   local out = { ok = true, ok_n = 1,
      where_a = _where(ol, fx.a), where_b = _where(ol, fx.b), where_c = _where(ol, fx.c),
      primary = #ol._sv.orders, secondary = #ol._sv.secondary_orders,
      cache_a = (fx.a and ol._orders_cache[fx.a]) and 1 or 0, cache_b = (fx.b and ol._orders_cache[fx.b]) and 1 or 0, cache_c = (fx.c and ol._orders_cache[fx.c]) and 1 or 0,
      fix_installed = (rawget(COL, '_aoc_v522') ~= nil) and 1 or 0,
      calls = c.calls or 0, cell_calls = c.cell_calls or 0, cell_secondary = c.cell_secondary or 0,
      primary_collected = c.primary_collected or 0, secondary_collected = c.secondary_collected or 0, removed = c.removed or 0, delivered = c.delivered or 0 }
   return out
end

function CELL.teardown()
   local ol = fx.list
   local n = 0
   if ol then
      for _, id in ipairs({ fx.a, fx.b, fx.c }) do
         if id then
            local okr, r = pcall(function() return ol:remove_order(id) end)
            if okr and r then n = n + 1 end
         end
      end
   end
   if fx.speed then _set_speed(fx.speed) end
   log:always('V522FIX teardown removed=%d speed=%s', n, tostring(fx.speed))
   return { ok = true, ok_n = 1, removed = n }
end

-- Natural delivery (G-963 shape; default composition, cell flag DOWN). The fixture is a new real
-- building plan from the building service plus two carpenter orders bound to its id and one
-- unrelated order. The page then moves B to Secondary through ACE's
-- stonehearth_ace:toggle_order_list_priority and demolishes the building through the server
-- building service's destroy_building_command, as the workshop and the building editor send
-- them. Nothing here wraps the product path, so its natural counters and receipt decide.
--   real_setup    building + A/B (bound) + C (unbound); the sim keeps running
--   real_state    per order: list, cache; building alive/in destruction; product counters
--   real_cleanup  remove leftover orders through remove_order; a building still standing and
--                 not already in destruction is destroyed like V-521's cleanup
local rl = {}

local function _real_state(out)
   local ol = rl.list
   local V = _v522()
   local c = V.counters or {}
   local COL = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
   out.where_a, out.where_b, out.where_c = _where(ol, rl.a), _where(ol, rl.b), _where(ol, rl.c)
   out.cache_a = (rl.a and ol._orders_cache[rl.a]) and 1 or 0
   out.cache_b = (rl.b and ol._orders_cache[rl.b]) and 1 or 0
   out.cache_c = (rl.c and ol._orders_cache[rl.c]) and 1 or 0
   out.primary, out.secondary = #ol._sv.orders, #ol._sv.secondary_orders
   local BS = stonehearth.building
   out.building_alive_n = (rl.building and BS:get_building(rl.building)) and 1 or 0
   out.in_destruction_n = (rl.building and BS._sv._in_progress_destruction[rl.building]) and 1 or 0
   out.fix_installed = (rawget(COL, '_aoc_v522') ~= nil) and 1 or 0
   out.cell_flag_n = V._cell_active and 1 or 0
   out.calls, out.cell_calls, out.cell_secondary = c.calls or 0, c.cell_calls or 0, c.cell_secondary or 0
   out.primary_collected, out.secondary_collected = c.primary_collected or 0, c.secondary_collected or 0
   out.removed, out.delivered = c.removed or 0, c.delivered or 0
end

function CELL.real_setup()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(rl.building == nil, 'carrier already armed; real_cleanup first')
      assert(_v522()._cell_active == false, 'cell flag is up')
      local ol, ji = _order_list()
      rl.list = ol
      rl.building = stonehearth.building:_create_new_building('player_1')
      assert(rl.building and stonehearth.building:get_building(rl.building), 'no building from _create_new_building')
      local recipe, key = _pick_recipe(ji)
      rl.recipe = tostring(key)
      local a = ol:add_order('player_1', recipe, { type = 'make', amount = 1 }, rl.building)
      local b = ol:add_order('player_1', recipe, { type = 'make', amount = 1 }, rl.building)
      local c = ol:add_order('player_1', recipe, { type = 'make', amount = 1 })
      assert(type(a) == 'table' and type(b) == 'table' and type(c) == 'table' and a ~= b and b ~= c, 'add_order did not return three distinct orders')
      rl.a, rl.b, rl.c = a:get_id(), b:get_id(), c:get_id()
      out.building, out.recipe, out.a, out.b, out.c = rl.building, rl.recipe, rl.a, rl.b, rl.c
      out.b_building_id = b:get_building_id() or -1
      _real_state(out)
      log:always('V522REAL carrier: building %s recipe %s a=%d b=%d c=%d where %s/%s/%s delivered=%d',
         tostring(rl.building), rl.recipe, rl.a, rl.b, rl.c, out.where_a, out.where_b, out.where_c, out.delivered)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_state()
   local out = { ok_n = 0 }
   local ok, err = pcall(_real_state, out)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   return out
end

function CELL.real_cleanup()
   local out = { ok_n = 0, removed = 0, destroyed_n = 0 }
   pcall(function()
      local ol = rl.list
      if ol then
         for _, id in ipairs({ rl.a, rl.b, rl.c }) do
            if id and ol:find_index_of(id) then
               local okr, r = pcall(function() return ol:remove_order(id) end)
               if okr and r then out.removed = out.removed + 1 end
            end
         end
      end
      local BS = stonehearth.building
      -- A running destruction job ends in its own async destroy_building; never race it.
      if rl.building and BS:get_building(rl.building) and not BS._sv._in_progress_destruction[rl.building] then
         pcall(function() BS:destroy_building(rl.building) end)
         out.destroyed_n = BS:get_building(rl.building) and 0 or 1
      end
      out.building_left_n = (rl.building and BS:get_building(rl.building)) and 1 or 0
   end)
   rl = {}
   out.ok_n = 1
   return out
end

local COMMANDS = { setup = true, demolish = true, state = true, teardown = true,
                   real_setup = true, real_state = true, real_cleanup = true }

function CELL.drive(cmd, arg)
   assert(COMMANDS[cmd], 'unknown command')
   return CELL[cmd](arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 084ebbd3
