--[[
   V-570 harness fixture (route aoc:drive_v570 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, disposable worlds). Commands:
     run      (synchronous) verifies the sites and players first, then creates six REAL items near the landing
              location (ale x3: player_1 / unowned / goblins; berry basket x2: player_1 / unowned; oak log: player_1),
              builds inner filters through the LIVE makers (the food singleton; drink inner filters under fresh,
              probed-absent intolerance keys: one matching nothing, one matching ale's catalog materials) and container
              filters through the LIVE base-action start_thinking of all four consumers, evaluates each container
              filter on the items, and runs a foreign same-namespace inner filter as the negative control. Then it
              starts one REAL item-finder search with the food container filter from a player_1 citizen.
     state    reads the search (found / exhausted) and the module's counters since run.
     cleanup  destroys the search handle and the six items. Registry entries minted here are immortal by engine
              design (ai_service.lua:548-565); their keys are cell-unique and never reached by natural callers.
   Every container filter is minted inside run with V570._cell_active set, so residual answers book cell_residual and
   never the product receipt.
   Natural delivery (deliver_*, below): a fixture-hungry citizen's own Eat AI searches food containers by itself.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v570_cell'))
local Point3 = _radiant.csg.Point3

local NPC = 'goblins'
local OWNER = 'player_1'
local FOOD_URI = 'stonehearth:food:berries:berry_basket'
local DRINK_URI = 'stonehearth_ace:drink:ale'
local PLAIN_URI = 'stonehearth:resources:wood:oak_log'
local ACTION_PATHS = {
   food_ground = 'stonehearth.ai.actions.get_food_from_container',
   food_storage = 'stonehearth.ai.actions.get_food_container_from_storage',
   drink_ground = 'stonehearth_ace.ai.actions.drinking.get_drink_from_container',
   drink_storage = 'stonehearth_ace.ai.actions.drinking.get_drink_container_from_storage',
}

local S = { items = {}, search = nil, found = 0, found_ids = {}, exhausted = 0, c0 = nil }

local function V()
   local m = require 'patches.v570_filtercert'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function counters()
   local ok, m = pcall(V)
   local out = {}
   if ok and m then for k, v in pairs(m.counters) do out[k] = v end end
   return out
end

local function delta(a, b, k) return (tonumber(b[k]) or 0) - (tonumber(a[k]) or 0) end

-- filter_from_key(ns, key, nil) throws for a missing key without storing anything (ai_service.lua:555-561)
local function key_absent(ns, key)
   local ok = pcall(function() return stonehearth.ai:filter_from_key(ns, key, nil) end)
   return not ok
end

local function pick_key(ns, candidates)
   for _, k in ipairs(candidates) do
      if key_absent(ns, k) then return k end
   end
end

local function spot(o, dx, dz)
   return radiant.terrain.get_point_on_terrain(Point3(o.x + dx, o.y, o.z + dz))
end

local function make_item(uri, owner, p)
   local e = radiant.entities.create_entity(uri, { debug_text = 'aoc v570 cell' })
   S.items[#S.items + 1] = e
   if owner ~= nil then radiant.entities.set_player_id(e, owner) end
   radiant.terrain.place_entity_at_exact_location(e, p)
   return e
end

-- the live base action's start_thinking with a stub ai; returns the container filter and the think output
local function build(name, kind, inner, owner)
   local factory = radiant.mods.require(ACTION_PATHS[name])
   local C = factory and rawget(factory, '_base_action')
   assert(type(C) == 'table' and type(C.start_thinking) == 'function', name .. ': no base action')
   local out
   local ai = { set_think_output = function(_, o) out = o end }
   local entity = { get_player_id = function() return owner end }
   C.start_thinking({}, ai, entity, { [kind .. '_filter_fn'] = inner })
   assert(type(out) == 'table', name .. ': no think output')
   return out[kind .. '_container_filter_fn'], out
end

local function r2s(ok, v)
   if not ok then return 'E' end
   if v == true then return 'T' end
   if v == false then return 'F' end
   return 'X'
end

function CELL.run(nonce)
   local out = { ok_n = 0 }
   local Vm = V()
   local EL = radiant.mods.require('stonehearth.ai.lib.eating_lib')
   local DL = radiant.mods.require('stonehearth_ace.ai.lib.drinking_lib')
   out.fix_live_n = (EL and rawget(EL, '_aoc_v570') == true and DL and rawget(DL, '_aoc_v570') == true) and 1 or 0
   local dispatch = 0
   for _, path in pairs(ACTION_PATHS) do
      local f = radiant.mods.require(path)
      if f and rawget(f, '_base_action') and rawget(rawget(f, '_base_action'), '_aoc_v570') == true then dispatch = dispatch + 1 end
   end
   out.dispatch_actions = dispatch
   local c0 = counters()
   S.c0 = c0
   local ok, err = pcall(function()
      -- 1. verify everything before the first world mutation
      local town = stonehearth.town:get_town(OWNER)
      local o = town and town:get_landing_location()
      assert(o, 'no landing location')
      assert(stonehearth.population:get_population(NPC) ~= nil, 'no ' .. NPC .. ' population')
      local citizen
      local pop = stonehearth.population:get_population(OWNER)
      assert(pop, 'no ' .. OWNER .. ' population')
      for _, c in pop:get_citizens():each() do
         if c and c:is_valid() and radiant.entities.get_world_grid_location(c) then citizen = c; break end
      end
      assert(citizen, 'no placed citizen')
      local pts = {}
      for i = 1, 6 do
         pts[i] = spot(o, 3 + i, 4)
         assert(pts[i], 'no terrain point ' .. i)
      end
      local tag = tostring(nonce or 'none'):gsub('[^%w_]', '_')
      local none_key = pick_key('drink_filter', { 'aoc_v570_none_' .. tag, 'aoc_v570_none_' .. tag .. '_b' })
      local alc_key = pick_key('drink_filter', { 'kept ale alcoholic', 'alcoholic kept ale', 'ale kept alcoholic' })
      local foreign_key = pick_key('drink_filter', { 'aoc_v570_foreign_' .. tag, 'aoc_v570_foreign_' .. tag .. '_b' })
      assert(none_key and alc_key and foreign_key, 'no free drink_filter keys')
      out.alc_key = alc_key
      -- 2. items
      local ale_p1 = make_item(DRINK_URI, OWNER, pts[1])
      local ale_un = make_item(DRINK_URI, nil, pts[2])
      local ale_en = make_item(DRINK_URI, NPC, pts[3])
      local bas_p1 = make_item(FOOD_URI, OWNER, pts[4])
      local bas_un = make_item(FOOD_URI, nil, pts[5])
      local log_p1 = make_item(PLAIN_URI, OWNER, pts[6])
      out.owners = table.concat({ ale_p1:get_player_id(), ale_un:get_player_id(), ale_en:get_player_id(), bas_p1:get_player_id(),
                                  bas_un:get_player_id(), log_p1:get_player_id() }, ',')
      out.items_native_n = type(ale_p1) == 'userdata' and 1 or 0
      -- 3. inner filters through the live makers; container filters through the live start_thinking.
      -- Informational: whether natural callers minted the shared singletons before this cell (then the certificate
      -- also proves their maker was the patched one) or this cell mints them now.
      out.food_singleton_preexisting_n = key_absent('food_filter', 'any food! it\'s actually all the same filter!') and 0 or 1
      out.drink_common_preexisting_n = key_absent('drink_filter', '') and 0 or 1
      out.cert_drink_common_n = Vm._cert[DL.make_drink_filter(nil)] ~= nil and 1 or 0
      Vm._cell_active = true
      local food_inner = EL.make_food_filter()
      local none_inner = DL.make_drink_filter(none_key)
      local alc_inner = DL.make_drink_filter(alc_key)
      local fcalls = 0
      local foreign = function(item) fcalls = fcalls + 1; return true end
      local foreign_inner = stonehearth.ai:filter_from_key('drink_filter', foreign_key, foreign)
      out.cert_food_n = Vm._cert[food_inner] ~= nil and 1 or 0
      out.cert_drink_n = (Vm._cert[none_inner] ~= nil and Vm._cert[alc_inner] ~= nil) and 1 or 0
      out.cert_foreign_n = Vm._cert[foreign_inner] ~= nil and 1 or 0
      local fg = build('food_ground', 'food', food_inner, '')
      local fs, fs_out = build('food_storage', 'food', food_inner, '')
      local dg = build('drink_ground', 'drink', none_inner, OWNER)
      local dga = build('drink_ground', 'drink', alc_inner, OWNER)
      local ds, ds_out = build('drink_storage', 'drink', none_inner, OWNER)
      local dsf = build('drink_storage', 'drink', foreign_inner, OWNER)
      Vm._cell_active = false
      out.storage_owner_n = (fs_out.owner_player_id == '' and ds_out.owner_player_id == OWNER) and 1 or 0
      out.food_shared_n = rawequal(fg, fs) and 1 or 0   -- same namespace and key: the second start_thinking gets the first closure
      -- 4. truth tables (T/F/E per item: ale_p1 ale_un ale_en bas_p1 bas_un log_p1)
      local items = { ale_p1, ale_un, ale_en, bas_p1, bas_un, log_p1 }
      local function row(fn)
         local s = {}
         for i, it in ipairs(items) do s[i] = r2s(pcall(fn, it)) end
         return table.concat(s)
      end
      local m0 = counters()
      out.t_food_ground = row(fg)
      out.t_drink_ground = row(dg)
      out.t_drink_ground_alc = row(dga)
      out.t_drink_storage = row(ds)
      local m1 = counters()
      out.t_foreign = row(dsf)
      out.foreign_calls = fcalls
      local m2 = counters()
      out.cell_residual_eval = delta(m0, m1, 'cell_residual')
      out.residual_eval = delta(m0, m1, 'residual')
      out.foreign_item_eval = delta(m0, m1, 'foreign_item')
      out.drift_eval = delta(m0, m1, 'drift')
      out.foreign_residual = delta(m1, m2, 'cell_residual') + delta(m1, m2, 'residual')
      -- 5. one real item-finder search with the food container filter, from a placed citizen
      local loc = radiant.entities.get_world_grid_location(citizen)
      S.found, S.found_ids, S.exhausted = 0, {}, 0
      S.search = citizen:add_component('stonehearth:item_finder'):find_reachable_entity_type(loc, fg, function(item)
            S.found = S.found + 1
            if item and item:is_valid() then S.found_ids[#S.found_ids + 1] = item:get_id() end
            return true
         end, {
            description = 'aoc v570 cell food container',
            owner_player_id = OWNER,
            exhausted_cb = function() S.exhausted = S.exhausted + 1 end,
         })
      out.search_started_n = S.search ~= nil and 1 or 0
      out.basket_ids = bas_p1:get_id() .. ',' .. bas_un:get_id()
   end)
   if V()._cell_active then V()._cell_active = false end
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   local c1 = counters()
   out.residual_delta = delta(c0, c1, 'residual')
   out.delivered_delta = delta(c0, c1, 'delivered')
   out.certified_delta = delta(c0, c1, 'certified')
   log:always('V570CELL run ok=%d fix_live=%d dispatch=%d cert=%s/%s food=%s drink=%s alc=%s storage=%s foreign=%s calls=%s cell_residual=%s err=%s',
      out.ok_n, out.fix_live_n, out.dispatch_actions, tostring(out.cert_food_n), tostring(out.cert_drink_n), tostring(out.t_food_ground),
      tostring(out.t_drink_ground), tostring(out.t_drink_ground_alc), tostring(out.t_drink_storage), tostring(out.t_foreign),
      tostring(out.foreign_calls), tostring(out.cell_residual_eval), tostring(out.err))
   return out
end

function CELL.state()
   local c1 = counters()
   local c0 = S.c0 or c1
   local out = { ok_n = 1, found = S.found, exhausted = S.exhausted, found_ids = table.concat(S.found_ids, ','),
                 search_live_n = S.search ~= nil and 1 or 0 }
   out.cell_residual_since_run = delta(c0, c1, 'cell_residual')
   out.residual_since_run = delta(c0, c1, 'residual')
   out.foreign_item_since_run = delta(c0, c1, 'foreign_item')
   return out
end

function CELL.cleanup()
   local out = { ok_n = 0, destroyed = 0 }
   local ok, err = pcall(function()
      if S.search then S.search:destroy(); S.search = nil end
      for _, e in ipairs(S.items) do
         if e and e:is_valid() then radiant.entities.destroy_entity(e) end
         if e and not e:is_valid() then out.destroyed = out.destroyed + 1 end
      end
      out.items = #S.items
      S.items = {}
   end)
   out.ok_n = ok and 1 or 0
   if not ok then out.err = tostring(err) end
   out.search_gone_n = S.search == nil and 1 or 0
   return out
end

-- ---- natural delivery (G-963/G-994 shape) ----------------------------------------------------------------------------
--[[
   The default composition: v570_fix at its default, V570._cell_active never raised, nothing wrapped and no filter or
   closure built by the cell. deliver_setup verifies every precondition before the first world change, then lays out:
     1. one REAL berry basket (a food container: catalog food_satisfaction, owner player_1) on the ground near one placed
        player_1 citizen, entered into the inventory;
     2. that citizen's calories lowered to the midpoint of its famished and hungry thresholds (only when above it).
   The citizen's own AI does the rest: the resource's own expendable_resource_changed event re-runs the live ACE Eat
   action (eat_action.lua:93-118; its start_thinking :31 took the food singleton from the installed maker), the
   stonehearth:get_food compound runs the live get_food_from_container / get_food_container_from_storage start_thinking
   (the product's replicas) and the native item finder evaluates the minted container closure on its candidates. The
   first certified answer books the bounded `V570 DELIVERED #1` (v570_filtercert.lua:130-140). The receipt cannot name the
   item or the citizen: any natural container search after the cell start may book it.
   deliver_state only reads. deliver_cleanup destroys the basket if it still exists and, when the citizen never ate,
   raises its calories back to the pre-fixture value (it never lowers them).
]]
local MPGate = require 'lib.mp_gate'
local DV_FOOD_KEY = 'any food! it\'s actually all the same filter!'   -- ace_eating_lib.lua:111
local DV_COUNTERS = { 'certified', 'uncertified', 'outer_minted', 'outer_cached', 'residual', 'cell_residual', 'full', 'drift', 'foreign_item',
                      'delegated_mp', 'delivered', 'receipt_err' }
local DV = {}   -- the one delivery fixture of this boot

local function dv_snap()
   local c = V().counters
   local t = {}
   for _, k in ipairs(DV_COUNTERS) do t[k] = tonumber(c[k]) or 0 end
   return t
end

local function dv_deltas(out, c0)
   local now = dv_snap()
   for _, k in ipairs(DV_COUNTERS) do out['d_' .. k] = now[k] - ((c0 and c0[k]) or 0) end
   out.delivered = now.delivered
   out.cell_flag_n = V()._cell_active and 1 or 0
end

local function dv_servings(e)
   local sc = e and e:is_valid() and e:get_component('stonehearth:stacks')
   return sc and tonumber(sc:get_stacks()) or -1
end

-- read-only; returns the refusal reason or nil
local function dv_precheck(out)
   local Vm = V()
   local EL = radiant.mods.require('stonehearth.ai.lib.eating_lib')
   local DL = radiant.mods.require('stonehearth_ace.ai.lib.drinking_lib')
   out.fix_live_n = (EL and rawget(EL, '_aoc_v570') == true and DL and rawget(DL, '_aoc_v570') == true) and 1 or 0
   local dispatch = 0
   for _, path in pairs(ACTION_PATHS) do
      local f = radiant.mods.require(path)
      if f and rawget(f, '_base_action') and rawget(rawget(f, '_base_action'), '_aoc_v570') == true then dispatch = dispatch + 1 end
   end
   out.dispatch_actions = dispatch
   out.cell_flag_n = Vm._cell_active and 1 or 0
   out.delivered = tonumber(Vm.counters.delivered) or 0
   out.mp_latched_n = MPGate.latched() and 1 or 0
   -- the food singleton: absent (the next Eat start_thinking mints it through the installed maker) or certified;
   -- filter_from_key(ns, key, nil) throws for a missing key without storing anything (ai_service.lua:548-565)
   local okF, fn = pcall(function() return stonehearth.ai:filter_from_key('food_filter', DV_FOOD_KEY, nil) end)
   if okF and type(fn) == 'function' then
      out.food_singleton = (Vm._cert[fn] ~= nil) and 'certified' or 'uncertified'
   else
      out.food_singleton = 'absent'
   end
   local cat = stonehearth.catalog:get_catalog_data(FOOD_URI)
   out.basket_edible_n = (cat ~= nil and cat.food_satisfaction ~= nil and cat.food_satisfaction ~= false) and 1 or 0
   if DV.basket ~= nil then return 'a delivery fixture is armed; deliver_cleanup first' end
   if out.fix_live_n ~= 1 or out.dispatch_actions ~= 4 then return 'v570_fix is not live on both libraries and all four consumers' end
   if out.cell_flag_n ~= 0 then return 'the cell flag is up' end
   if out.delivered ~= 0 then return 'the product receipt is already booked' end
   if out.mp_latched_n ~= 0 then return 'MPGate latched' end
   if out.food_singleton == 'uncertified' then return 'the food singleton was minted outside the installed maker: no food certificate this session' end
   if out.basket_edible_n ~= 1 then return FOOD_URI .. ' has no catalog food_satisfaction' end
   return nil
end

-- a placed player_1 citizen with readable hunger thresholds, or nil
local function dv_citizen()
   local pop = stonehearth.population:get_population(OWNER)
   if not pop then return nil end
   for _, c in pop:get_citizens():each() do
      if c and c:is_valid() and radiant.entities.get_world_grid_location(c) then
         local cons = c:get_component('stonehearth:consumption')
         local er = c:get_component('stonehearth:expendable_resources')
         local h = cons and tonumber(cons._hungry_threshold)
         local f = cons and tonumber(cons._famished_threshold)
         if er and h and f and h > f and tonumber(er:get_value('calories')) then
            return c, cons, er, h, f
         end
      end
   end
end

function CELL.deliver_setup()
   local out = { ok_n = 0, mutated_n = 0 }
   local ok, err = pcall(function()
      local why = dv_precheck(out)
      if why then
         out.refused = why
         return
      end
      local citizen, cons, er, h, f = dv_citizen()
      if not citizen then
         out.refused = 'no placed player_1 citizen with readable hunger thresholds'
         return
      end
      local inv = stonehearth.inventory:get_inventory(OWNER)
      assert(inv, 'no ' .. OWNER .. ' inventory')
      local loc = radiant.entities.get_world_grid_location(citizen)
      DV.citizen, DV.citizen_id = citizen, citizen:get_id()
      DV.cal0 = tonumber(er:get_value('calories'))
      DV.target = math.floor((h + f) / 2)
      DV.t0 = stonehearth.calendar:get_elapsed_time()
      DV.c0 = dv_snap()
      out.citizen_id = DV.citizen_id
      out.hungry_threshold, out.famished_threshold = h, f
      out.calories0, out.calories_target = DV.cal0, DV.target
      -- 1. the basket
      local basket = radiant.entities.create_entity(FOOD_URI, { owner = OWNER })
      DV.basket = basket
      out.mutated_n = 1
      local p = radiant.terrain.find_placement_point(loc, 2, 6, basket, 1, true)
      radiant.terrain.place_entity(basket, p, { force_iconic = false })
      if not inv:contains_item(basket) then inv:add_item(basket) end
      DV.basket_id = basket:get_id()
      out.basket_id = DV.basket_id
      out.basket_owner = basket:get_player_id()
      out.basket_in_world_n = radiant.entities.get_world_grid_location(basket) ~= nil and 1 or 0
      out.basket_native_n = type(basket) == 'userdata' and 1 or 0
      DV.servings0 = dv_servings(basket)
      out.servings0 = DV.servings0
      -- 2. hunger, through the resource's own setter (its changed event reaches the Eat action)
      if DV.cal0 > DV.target then
         er:set_value('calories', DV.target)
         DV.set = true
      end
      out.calories_set_n = DV.set and 1 or 0
      out.calories_now = tonumber(er:get_value('calories'))
      local okH, score = pcall(function() return cons:get_hunger_score() end)
      out.hunger_score = okH and tonumber(score) or -1
      dv_deltas(out, DV.c0)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V570DELIVER setup ok=%d citizen=%s basket=%s calories=%s->%s refused=%s err=%s', out.ok_n, tostring(out.citizen_id),
      tostring(out.basket_id), tostring(out.calories0), tostring(out.calories_now), tostring(out.refused), tostring(out.err))
   return out
end

function CELL.deliver_state()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(DV.citizen_id ~= nil, 'no delivery fixture')
      dv_deltas(out, DV.c0)
      local c = DV.citizen
      out.citizen_valid_n = (c and c:is_valid()) and 1 or 0
      if out.citizen_valid_n == 1 then
         local er = c:get_component('stonehearth:expendable_resources')
         local cons = c:get_component('stonehearth:consumption')
         out.calories = er and tonumber(er:get_value('calories')) or -1
         local okH, score = pcall(function() return cons:get_hunger_score() end)
         out.hunger_score = okH and tonumber(score) or -1
         local last = cons and cons._sv and tonumber(cons._sv._last_eating_time)
         out.ate_n = (last ~= nil and DV.t0 ~= nil and last > DV.t0) and 1 or 0
      end
      out.basket_valid_n = (DV.basket and DV.basket:is_valid()) and 1 or 0
      out.basket_in_world_n = (out.basket_valid_n == 1 and radiant.entities.get_world_grid_location(DV.basket) ~= nil) and 1 or 0
      out.servings = dv_servings(DV.basket)
      out.elapsed = stonehearth.calendar:get_elapsed_time() - (DV.t0 or 0)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_cleanup()
   local out = { ok_n = 0, created = 0, destroyed = 0, already_invalid = 0, still_valid = 0, removed_from_storage = 0, restored_n = 0 }
   local ok, err = pcall(function()
      if DV.basket == nil then
         out.nothing_armed_n = 1
         out.ok_n = 1
         return
      end
      out.created = 1
      local b = DV.basket
      if b:is_valid() then
         local inv = stonehearth.inventory:get_inventory(OWNER)
         local container = inv and inv:container_for(b)
         local sc = container and container:is_valid() and container:get_component('stonehearth:storage')
         if sc and sc:remove_item(b:get_id()) then out.removed_from_storage = 1 end
         radiant.entities.destroy_entity(b)
         if b:is_valid() then out.still_valid = 1 else out.destroyed = 1 end
      else
         out.already_invalid = 1
      end
      -- the induced hunger is undone only when the citizen never ate since the setup; calories are never lowered here
      local c = DV.citizen
      if DV.set and c and c:is_valid() then
         local er = c:get_component('stonehearth:expendable_resources')
         local cons = c:get_component('stonehearth:consumption')
         local last = cons and cons._sv and tonumber(cons._sv._last_eating_time)
         local ate = last ~= nil and DV.t0 ~= nil and last > DV.t0
         local now = er and tonumber(er:get_value('calories'))
         out.ate_n = ate and 1 or 0
         if er and not ate and now ~= nil and now < DV.cal0 then
            er:set_value('calories', DV.cal0)
            out.restored_n = 1
         end
         out.calories_end = er and tonumber(er:get_value('calories')) or -1
      end
      dv_deltas(out, DV.c0)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   DV = {}
   log:always('V570DELIVER cleanup ok=%d created=%d destroyed=%d already_invalid=%d still_valid=%d restored=%d err=%s', out.ok_n, out.created,
      out.destroyed, out.already_invalid, out.still_valid, out.restored_n, tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v570_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 77609960
