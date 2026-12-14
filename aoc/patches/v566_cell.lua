--[[
   V-566 two-container cell (route aoc:drive_v566 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). The test V-566's gate names: two reachable public crates; A holds the only rating-1 match, leased to
   another owner; B holds a lower-rated free match. ACE's FindReachableStorageContainingBestEntityType rates crates by
   content without item leases, and the next step (ACE FindEntityTypeInStorage) thinks once and requires
   can_acquire_ai_lease, so the chain can settle on A with nothing it may take.

   setup    {lease_a=false} is the positive control (A free: the chain should fetch A).
            two small crates next to a disposable worker, one silkweed bundle in each (not a building resource), A's
            bundle leased to crate A (another owner), B's leased to the worker itself (other haulers leave it, the
            worker may take it); the worker gets a top-priority custom action that runs the real
            'stonehearth:pickup_item_type' with a cached filter (bundle URI) and a rating (A 1.0, B 0.5)
   state    which bundle the worker carries or has taken out of its crate, game/real time
   release  A's lease is released without any content change (the second arm)
   cleanup  the custom action removed, leases released, bundles/crates/worker destroyed
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v566_cell'))
local Point3 = _radiant.csg.Point3
local ITEM_URI = 'stonehearth:resources:fiber:silkweed_bundle'
local CRATE_URI = 'stonehearth:containers:small_crate'
local fx = {}

local function _now() return stonehearth.calendar:get_elapsed_time() end

local function _ground(o, dx, dz)
   return radiant.terrain.get_point_on_terrain(Point3(o.x + dx, o.y, o.z + dz))
end

local FILTER = nil
local function filter_fn()
   if not FILTER then
      FILTER = stonehearth.ai:filter_from_key('aoc:v566_cell', ITEM_URI, function(item)
         return item and item:is_valid() and item:get_uri() == ITEM_URI
      end)
   end
   return FILTER
end
local function rating_fn(item)
   if fx.a and item == fx.a then return 1 end
   return 0.5
end

local Fetch = radiant.class()
Fetch.name = 'aoc v566 cell fetch'
Fetch.does = 'stonehearth:top'
Fetch.args = {}
Fetch.priority = 1
local FetchAction = nil
local function fetch_action()
   if not FetchAction then
      FetchAction = stonehearth.ai:create_compound_action(Fetch)
         :execute('stonehearth:pickup_item_type', { filter_fn = filter_fn(), rating_fn = rating_fn, description = 'aoc v566 cell' })
   end
   return FetchAction
end

local function _where(item)
   if not (item and item:is_valid()) then return 'gone' end
   local c = fx.worker and fx.worker:is_valid() and radiant.entities.get_carrying(fx.worker)
   if c and c == item then return 'carried' end
   for name, crate in pairs({ A = fx.crate_a, B = fx.crate_b }) do
      local sc = crate and crate:is_valid() and crate:get_component('stonehearth:storage')
      if sc and sc:contains_item(item:get_id()) then return 'in_' .. name end
   end
   return 'elsewhere'
end

function CELL.setup(arg)
   assert(fx.worker == nil, 'already set up')
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   assert(o, 'no landing location')
   assert(radiant.resources.load_json(ITEM_URI, true, false), 'unknown item uri')
   assert(radiant.resources.load_json(CRATE_URI, true, false), 'unknown crate uri')
   local dx, dz = tonumber(arg and arg.dx) or 24, tonumber(arg and arg.dz) or 18
   local pa, pb, pw = _ground(o, dx, dz), _ground(o, dx + 8, dz), _ground(o, dx + 4, dz + 4)
   assert(pa and pb and pw and radiant.terrain.is_standable(pw), 'fixture ground not standable')
   local crate_a = radiant.entities.create_entity(CRATE_URI, { owner = 'player_1' })
   local crate_b = radiant.entities.create_entity(CRATE_URI, { owner = 'player_1' })
   radiant.terrain.place_entity(crate_a, pa)
   radiant.terrain.place_entity(crate_b, pb)
   fx.crate_a, fx.crate_b = crate_a, crate_b
   local a = radiant.entities.create_entity(ITEM_URI, { owner = 'player_1' })
   local b = radiant.entities.create_entity(ITEM_URI, { owner = 'player_1' })
   fx.a, fx.b = a, b
   assert(crate_a:get_component('stonehearth:storage'):add_item(a, true), 'crate A refused the bundle')
   assert(crate_b:get_component('stonehearth:storage'):add_item(b, true), 'crate B refused the bundle')
   local c = stonehearth.population:get_population('player_1'):create_new_citizen()
   fx.worker = c
   c:add_component('stonehearth:job'):promote_to('stonehearth:jobs:worker')
   radiant.terrain.place_entity(c, pw)
   -- lease_a=false is the positive control: A free, so the real chain should fetch A (rating 1)
   local want_lease_a = not (arg and arg.lease_a == false)
   fx.lease_a = want_lease_a and stonehearth.ai:acquire_ai_lease(a, crate_a) or false
   fx.lease_b = stonehearth.ai:acquire_ai_lease(b, c)
   local can_a = stonehearth.ai:can_acquire_ai_lease(a, c, 'player_1')
   local can_b = stonehearth.ai:can_acquire_ai_lease(b, c, 'player_1')
   c:get_component('stonehearth:ai'):add_custom_action(fetch_action())
   fx.t_setup, fx.r_setup = _now(), radiant.get_realtime()
   local pub_a = crate_a:get_component('stonehearth:storage'):is_public()
   local pub_b = crate_b:get_component('stonehearth:storage'):is_public()
   log:always('V566CELL setup worker=%d a=%d b=%d leased_a=%s leased_b=%s can_a=%s can_b=%s', c:get_id(), a:get_id(), b:get_id(),
              tostring(fx.lease_a), tostring(fx.lease_b), tostring(can_a), tostring(can_b))
   return { worker = c:get_id(), a = a:get_id(), b = b:get_id(), leased_a_n = fx.lease_a and 1 or 0, leased_b_n = fx.lease_b and 1 or 0,
            can_a_n = can_a and 1 or 0, can_b_n = can_b and 1 or 0, public_a_n = pub_a and 1 or 0, public_b_n = pub_b and 1 or 0,
            game_t = fx.t_setup }
end

function CELL.state()
   assert(fx.worker, 'not set up')
   return { a_at = _where(fx.a), b_at = _where(fx.b), game_t = _now(), real_t = radiant.get_realtime(),
            game_since_setup = _now() - (fx.t_setup or 0), real_since_setup = radiant.get_realtime() - (fx.r_setup or 0) }
end

function CELL.release()
   assert(fx.a and fx.crate_a, 'not set up')
   local before = CELL.state()
   stonehearth.ai:release_ai_lease(fx.a, fx.crate_a)
   before.can_a_after_n = stonehearth.ai:can_acquire_ai_lease(fx.a, fx.worker, 'player_1') and 1 or 0
   fx.t_release, fx.r_release = _now(), radiant.get_realtime()
   before.released_n = 1
   return before
end

function CELL.cleanup()
   local out = { destroyed_n = 0 }
   pcall(function()
      if fx.worker and fx.worker:is_valid() then
         fx.worker:get_component('stonehearth:ai'):remove_custom_action(fetch_action())
      end
   end)
   pcall(function() if fx.lease_a and fx.a and fx.a:is_valid() and fx.crate_a then stonehearth.ai:release_ai_lease(fx.a, fx.crate_a) end end)
   pcall(function() if fx.b and fx.b:is_valid() and fx.worker then stonehearth.ai:release_ai_lease(fx.b, fx.worker) end end)
   for _, key in ipairs({ 'a', 'b', 'crate_a', 'crate_b', 'worker' }) do
      pcall(function()
         local e = fx[key]
         if e and e:is_valid() then
            radiant.entities.destroy_entity(e)
            if not e:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
         end
      end)
   end
   fx = {}
   log:always('V566CELL cleanup destroyed=%d', out.destroyed_n)
   return out
end

-- ---- natural carrier: the hunger chain -----------------------------------------------------------------------------
-- A hungry traitless citizen in a walled pit with two small crates, each holding one berry basket (a food container).
-- ACE Eat -> get_food -> get_food_container_from_storage runs FindReachableStorageContainingBestEntityType (content
-- rating, no item leases) and then ACE FindEntityTypeInStorage (thinks once, needs can_acquire_ai_lease) -- the exact
-- V-566 pair on the game's own path. Crate A stands next to the citizen, crate B at the far end of the pit, so with equal
-- ratings the nearest storage wins. food_setup {lease_a=false} is the positive control (A free).
local Cube3 = _radiant.csg.Cube3
local FOOD_URI = 'stonehearth:food:berries:berry_basket'
local PIT_HX, PIT_HZ, PIT_D = 4, 1, 4
local FOFFS = {}
for _, r in ipairs({ 24, 30, 36, 44, 52, 60, 70 }) do
   for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { -1, -1 }, { 1, -1 }, { -1, 1 } }) do
      FOFFS[#FOFFS + 1] = { r * d[1], r * d[2] }
   end
end
local ff = nil

local function top_y(x, z, y)
   local ok, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(x, y, z)) end)
   return (ok and p) and p.y or nil
end

local function flat_site(o)
   for _, off in ipairs(FOFFS) do
      local cx, cz = math.floor(o.x + off[1]), math.floor(o.z + off[2])
      local y0 = top_y(cx, cz, o.y)
      local flat = y0 ~= nil
      for x = cx - PIT_HX - 1, cx + PIT_HX + 1 do
         if not flat then break end
         for z = cz - PIT_HZ - 1, cz + PIT_HZ + 1 do
            if top_y(x, z, o.y) ~= y0 then flat = false; break end
         end
      end
      if flat then
         local area = Cube3(Point3(cx - PIT_HX - 1, y0 - PIT_D, cz - PIT_HZ - 1), Point3(cx + PIT_HX + 2, y0 + 4, cz + PIT_HZ + 2))
         local busy = 0
         for _, e in pairs(radiant.terrain.get_entities_in_cube(area) or {}) do
            if e:is_valid() and e:get_component('terrain') == nil and (not radiant._root_entity or e:get_id() ~= radiant._root_entity:get_id()) then
               busy = busy + 1
            end
         end
         if busy == 0 then return cx, cz, y0 end
      end
   end
   return nil
end

local function stacks(e)
   local s = e and e:is_valid() and e:get_component('stonehearth:stacks')
   return s and s:get_stacks() or -1
end

function CELL.food_setup(arg)
   assert(ff == nil, 'a food fixture is live')
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   assert(o, 'no landing location')
   assert(radiant.resources.load_json(FOOD_URI, true, false), 'unknown food uri')
   local cx, cz, y0 = flat_site(o)
   assert(cx, 'no flat empty site for the pit')
   local dig = Cube3(Point3(cx - PIT_HX, y0 - PIT_D, cz - PIT_HZ), Point3(cx + PIT_HX + 1, y0, cz + PIT_HZ + 1))
   ff = { dig = dig, snapshot = radiant.terrain.intersect_cube(dig) }
   radiant.terrain.subtract_cube(dig)
   local floor = y0 - PIT_D
   local function crate_with_food(x)
      local crate = radiant.entities.create_entity(CRATE_URI, { owner = 'player_1' })
      radiant.terrain.place_entity_at_exact_location(crate, Point3(x, floor, cz))
      local food = radiant.entities.create_entity(FOOD_URI, { owner = 'player_1' })
      assert(crate:get_component('stonehearth:storage'):add_item(food, true), 'crate refused the basket')
      return crate, food
   end
   ff.crate_a, ff.a = crate_with_food(cx - PIT_HX + 2)
   ff.crate_b, ff.b = crate_with_food(cx + PIT_HX)
   local pop = stonehearth.population:get_population('player_1')
   local c = pop:create_new_citizen_traitless()
   radiant.terrain.place_entity_at_exact_location(c, Point3(cx - PIT_HX, floor, cz))
   ff.citizen = c
   ff.lease_a = not (arg and arg.lease_a == false) and stonehearth.ai:acquire_ai_lease(ff.a, ff.crate_a) or false
   local cons = c:get_component('stonehearth:consumption')
   local er = c:get_component('stonehearth:expendable_resources')
   assert(cons and er, 'citizen lacks consumption')
   ff.cons, ff.er = cons, er
   -- {below = n}: n calories under the famished threshold (at the threshold itself a citizen may wait for a mealtime)
   ff.target = tonumber(cons._famished_threshold) - (tonumber(arg and arg.below) or 0)
   er:set_value('calories', ff.target)
   ff.stacks_a0, ff.stacks_b0 = stacks(ff.a), stacks(ff.b)
   ff.t0, ff.r0 = stonehearth.calendar:get_elapsed_time(), radiant.get_realtime()
   local can_a = stonehearth.ai:can_acquire_ai_lease(ff.a, c, 'player_1')
   log:always('V566FOOD setup citizen=%d a=%d b=%d lease_a=%s can_a=%s stacks=%d/%d pit=%d,%d,%d', c:get_id(), ff.a:get_id(),
              ff.b:get_id(), tostring(ff.lease_a), tostring(can_a), ff.stacks_a0, ff.stacks_b0, cx, floor, cz)
   return { ok_n = 1, citizen = c:get_id(), leased_a_n = ff.lease_a and 1 or 0, can_a_n = can_a and 1 or 0,
            stacks_a = ff.stacks_a0, stacks_b = ff.stacks_b0, calories = er:get_value('calories'),
            hunger = cons:get_hunger_score(), min_hunger = cons:get_min_hunger_to_eat_now() }
end

function CELL.food_state()
   assert(ff, 'no food fixture')
   local c = ff.citizen
   local carrying = c:is_valid() and radiant.entities.get_carrying(c)
   -- what the citizen's AI says it is doing (a positive control that never eats needs this to say why)
   local status = 'none'
   pcall(function()
      local aic = c:get_component('stonehearth:ai')
      status = tostring(aic and aic:get_status_text_key())
   end)
   local hunger, min_now = -1, -1
   pcall(function() hunger, min_now = ff.cons:get_hunger_score(), ff.cons:get_min_hunger_to_eat_now() end)
   return { ok_n = 1, status = status, hunger = hunger, min_hunger = min_now,
            stacks_a = stacks(ff.a), stacks_b = stacks(ff.b), calories = ff.er:get_value('calories'),
            target = ff.target, carrying = carrying and carrying:get_uri() or 'none',
            game_since = stonehearth.calendar:get_elapsed_time() - ff.t0, real_since = radiant.get_realtime() - ff.r0 }
end

function CELL.food_release()
   assert(ff and ff.a, 'no food fixture')
   if ff.lease_a then stonehearth.ai:release_ai_lease(ff.a, ff.crate_a); ff.lease_a = false end
   ff.er:set_value('calories', ff.target)
   return { ok_n = 1, released_n = 1, can_a_after_n = stonehearth.ai:can_acquire_ai_lease(ff.a, ff.citizen, 'player_1') and 1 or 0 }
end

function CELL.food_cleanup()
   local out = { destroyed_n = 0, restored_n = 0 }
   if not ff then return out end
   pcall(function() if ff.lease_a then stonehearth.ai:release_ai_lease(ff.a, ff.crate_a) end end)
   for _, key in ipairs({ 'citizen', 'a', 'b', 'crate_a', 'crate_b' }) do
      pcall(function()
         local e = ff[key]
         if e and e:is_valid() then radiant.entities.destroy_entity(e); out.destroyed_n = out.destroyed_n + 1 end
      end)
   end
   pcall(function()
      -- the terrain snapshot taken before the dig puts back the exact blocks (v1424_cell's restore)
      if ff.snapshot then radiant.terrain.add_region(ff.snapshot); out.restored_n = 1 end
   end)
   ff = nil
   log:always('V566FOOD cleanup destroyed=%d restored=%d', out.destroyed_n, out.restored_n)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v566_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6eea6d02
