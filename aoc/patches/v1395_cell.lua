--[[
   In-game carriers for the ACE 0.9.6.22 corrections (route aoc:drive_v1395 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only; tools/cells/ace22fix.ps1). Every command builds its carrier from real
   entities and calls the game's own (live, possibly wrapped) method, then reads the result where the game keeps it.
   Nothing under test is replaced; where a count is needed a recorder sits beside the path for the length of the call.

     pasture    V-1395: two real 8x8 pastures (stonehearth.shepherd:create_new_pasture); a real sheep captured by the
                first; the first changes type to poyo through set_pasture_type_command, the second is a poyo pasture
                with room. Where is the sheep afterwards (tracked by which pasture, still tagged)?
     skep       V-1399: a real ACE bee skep with the good status, terrain added above it, its live _update.
                V-1400: a real berry bush at the town's quality cap, the skep's live _pollinate_target with a sure roll.
                V-1403: one live _update in the open with real plants around (the copy's counter).
                V-1405: the real crop buff added to the bush; its saved expiry.
     transform  a real ACE beehive's live _place_additional_items; loot rolls counted beside the path (V-1401 until
                ACE 0.9.6.23 took the single roll in; kept as the check of ACE's own body)
     summon     V-1397: the live AttackSummon run on two real rabbits in a coroutine, stopped during its effect; the
                target's assault events and the summoner's assaulting flag
     jacko      the live Jacko protector start on a real citizen; its 15 minute pulse called once (V-1396 until ACE
                0.9.6.23 imported the raycast library itself)
     lootlog    V-1402: the live mining service roll for a real block kind; table_tostring calls counted beside it
     es_start / es_read   V-1394 (boot with Ethereal Storage): real loot with a rabbit spawn through the live
                output_items, and a real rabbit with that loot killed through the mod's kill event; rabbits counted
     active {on}  the modules' cell flags
     shuffle    V-1407 (tools/cells/cr667.ps1): the game's live CombatIdleShuffle:_choose_destination on a real rabbit
                and a real target, both placed; then the target taken out of the world, then the fighter
     skepq      V-1432 (tools/cells/cr667.ps1): one live _update of a real ACE bee skep in the open and one under a
                roof; the terrain's shelter queries counted beside the path for the length of each update
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local SESSION = { player_id = 'player_1' }
local SHEEP, POYO = 'stonehearth:sheep', 'stonehearth:poyo'
local SKEP = 'stonehearth_ace:herbalist:bee_skep'
local BUSH = 'stonehearth:plants:berry_bush'
local UP, NEUTRAL, DOWN = 'stonehearth_ace:buffs:pollinated:pollination:up', 'stonehearth_ace:buffs:pollinated:pollination:neutral', 'stonehearth_ace:buffs:pollinated:pollination:down'
local CROP_BUFF = 'stonehearth_ace:buffs:pollinated:crop'
local fx = {}

local function _module(name)
   local ok, M = pcall(function()
      local m = require(name)
      return m
   end)
   return ok and M or nil
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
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

local function _destroy(e) if e and e:is_valid() then pcall(radiant.entities.destroy_entity, e) end end

local function _guard(fn)
   local ok, r = pcall(fn)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.active(arg)
   local on = arg and (arg.on == 1 or arg.on == true)
   for _, m in ipairs({ 'patches.v1395_pastureretype', 'patches.v1399_beeskep', 'patches.v1394_esspawns', 'patches.v1407_shuffle' }) do
      local M = _module(m)
      if M then M._cell_active = on end
   end
   return { on_n = on and 1 or 0 }
end

-- V-1395 ------------------------------------------------------------------------------------------------------------
function CELL.pasture()
   return _guard(function()
      local out = {}
      local SP = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
      out.fix_installed_n = rawget(SP, '_aoc_v1395') == true and 1 or 0
      local speed0
      pcall(function() speed0 = stonehearth.game_speed:get_game_speed(); stonehearth.game_speed:set_game_speed(0, true) end)
      local o = _origin()
      local p1 = stonehearth.shepherd:create_new_pasture(SESSION, _ground(o, 34, -34), { x = 10, z = 10 })
      local p2 = stonehearth.shepherd:create_new_pasture(SESSION, _ground(o, 48, -34), { x = 10, z = 10 })
      local pc1, pc2 = p1:get_component('stonehearth:shepherd_pasture'), p2:get_component('stonehearth:shepherd_pasture')
      pc1:set_pasture_type_command(SESSION, nil, SHEEP)
      pc2:set_pasture_type_command(SESSION, nil, POYO)
      local sheep = radiant.entities.create_entity(SHEEP, { owner = 'animals' })
      radiant.terrain.place_entity_at_exact_location(sheep, pc1:get_center_point())
      pc1:convert_and_add_animals({ sheep })
      out.captured_n = pc1:get_num_animals()
      local id = sheep:get_id()
      local r = pc1:set_pasture_type_command(SESSION, nil, POYO)
      out.retype_n = r and 1 or 0
      out.p1_type, out.p2_type = tostring(pc1:get_pasture_type()), tostring(pc2:get_pasture_type())
      out.in_p1 = pc1._sv.tracked_critters[id] and 1 or 0
      out.in_p2 = pc2._sv.tracked_critters[id] and 1 or 0
      local tag
      pcall(function() tag = sheep:get_component('stonehearth:equipment'):has_item_type('stonehearth:pasture_equipment:tag') end)
      out.tagged_n = tag and 1 or 0
      local M = _module('patches.v1395_pastureretype')
      out.c_released = M and (M.counters.released + M.counters.cell_released) or -1
      _destroy(p1); _destroy(p2); _destroy(sheep)
      pcall(function() stonehearth.game_speed:set_game_speed(speed0 or 1, true) end)
      return out
   end)
end

-- V-1399 / V-1400 / V-1403 / V-1405 ---------------------------------------------------------------------------------
function CELL.skep()
   return _guard(function()
      local out = {}
      local C = radiant.mods.require('stonehearth_ace.components.bee_skep.bee_skep_component')
      out.fix_installed_n = rawget(C, '_aoc_v1399') == true and 1 or 0
      out.fix1400_n = rawget(C, '_aoc_v1400') == true and 1 or 0
      local o = _origin()
      local at = _ground(o, -30, 30)
      local skep = radiant.entities.create_entity(SKEP, { owner = 'player_1' })
      radiant.terrain.place_entity(skep, at, { force_iconic = false })
      local comp = skep:get_component('stonehearth_ace:bee_skep')
      assert(comp, 'no bee skep component')
      local loc = radiant.entities.get_world_grid_location(skep)
      -- V-1403: one update in the open, real plants around
      local bushes = {}
      for i = 1, 6 do
         local b = radiant.entities.create_entity(BUSH, { owner = 'player_1' })
         radiant.terrain.place_entity(b, _ground(loc, 3 + i, 2))
         bushes[#bushes + 1] = b
      end
      comp._sv._paused = false
      local M = _module('patches.v1399_beeskep')
      local u0 = M and M.counters.v1403_updates or -1
      local okc = pcall(function() comp:_update() end)
      out.open_update_n = okc and 1 or 0
      out.v1403_updates = M and (M.counters.v1403_updates - u0) or -1
      -- V-1399: the good status, then a roof
      comp:_update_status_buff(1000)
      out.up_before_n = radiant.entities.has_buff(skep, UP) and 1 or 0
      local roof = Cube3(Point3(loc.x - 1, loc.y + 4, loc.z - 1), Point3(loc.x + 2, loc.y + 5, loc.z + 2))
      radiant.terrain.add_cube(roof)
      out.sheltered_n = stonehearth.terrain:is_sheltered(loc + (Point3.unit_y * 3)) and 1 or 0
      local score0 = comp._sv._score
      out.score0, out.score_loss = score0, comp._score_loss
      comp:_update()
      out.score_drop = score0 - comp._sv._score
      out.up_after_n = radiant.entities.has_buff(skep, UP) and 1 or 0
      out.down_after_n = radiant.entities.has_buff(skep, DOWN) and 1 or 0
      radiant.terrain.subtract_cube(roof)
      -- V-1400: a bush at the cap, a sure roll
      local lib = radiant.mods.require('stonehearth_ace.lib.item_quality.item_quality_lib')
      local cap = lib.get_max_random_quality('player_1')
      out.cap = cap
      local bush = bushes[1]
      out.bush_category = tostring(radiant.entities.get_category(bush))
      lib.apply_quality(bush, cap)
      out.q_before = radiant.entities.get_item_quality(bush)
      local chance = comp._improvement_chance
      comp._improvement_chance = { 1, 1, 1, 1, 1 }
      local okp, errp = pcall(function() comp:_pollinate_target(bush) end)
      comp._improvement_chance = chance
      out.pollinate_n = okp and 1 or 0
      out.pollinate_err = okp and '' or tostring(errp)
      out.q_after = radiant.entities.get_item_quality(bush)
      -- V-1405: the crop buff's expiry
      local b2 = bushes[2]
      radiant.entities.add_buff(b2, CROP_BUFF)
      local buff
      pcall(function() buff = b2:get_component('stonehearth:buffs')._sv.buffs[CROP_BUFF] end)
      out.buff_n = buff and 1 or 0
      local now = stonehearth.calendar:get_elapsed_time()
      local exp = buff and buff._sv and buff._sv.expire_time
      out.expiry_days = exp and math.floor((exp - now) / stonehearth.calendar:parse_duration('1d') * 100 + 0.5) / 100 or -1
      _destroy(skep)
      for _, b in ipairs(bushes) do _destroy(b) end
      return out
   end)
end

-- ACE's own transform roll (was V-1401) ----------------------------------------------------------------------------
function CELL.transform()
   return _guard(function()
      local out = {}
      local TC = radiant.mods.require('stonehearth_ace.components.transform.transform_component')
      local LootTable = radiant.mods.require('stonehearth.lib.loot_table.loot_table')
      local o = _origin()
      local hive = radiant.entities.create_entity('stonehearth_ace:beehive', { owner = 'player_1' })
      radiant.terrain.place_entity(hive, _ground(o, -36, 24))
      local tc = hive:get_component('stonehearth_ace:transform')
      assert(tc, 'no transform component on the beehive')
      out.has_additional_n = tc:get_transform_options().additional_items and 1 or 0
      local rolls = 0
      local real = LootTable.roll_loot
      local rec = function(...) rolls = rolls + 1; return real(...) end
      LootTable.roll_loot = rec
      local ok, spilled = pcall(function() return tc:_place_additional_items(nil, radiant.entities.get_world_grid_location(hive)) end)
      if LootTable.roll_loot == rec then LootTable.roll_loot = real end
      out.call_n = ok and 1 or 0
      out.err = ok and '' or tostring(spilled)
      out.rolls = rolls
      local n = 0
      if ok and type(spilled) == 'table' then for _, e in pairs(spilled) do n = n + 1; _destroy(e) end end
      out.spilled = n
      _destroy(hive)
      return out
   end)
end

-- ACE's own Jacko pulse (was V-1396) --------------------------------------------------------------------------------
function CELL.jacko()
   return _guard(function()
      local out = {}
      local C = radiant.mods.require('stonehearth.data.gm.campaigns.kitties.arcs.trigger.kitties.encounters.jacko_script')
      local cat
      for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do cat = c; break end
      assert(cat, 'no citizen')
      local inst = setmetatable({ _sv = { jacko = cat, player_id = 'player_1' }, _despawn = function() end }, { __index = C })
      local cal = stonehearth.calendar
      local real = cal.set_interval
      local pulse
      cal.set_interval = function(self, name, period, cb, ...)
         if name == 'grant jacko thought' then pulse = cb end
         return real(self, name, period, cb, ...)
      end
      local oks, errs = pcall(function() inst:_start_protecting() end)
      cal.set_interval = real
      out.start_n = oks and 1 or 0
      out.start_err = oks and '' or tostring(errs)
      out.pulse_found_n = pulse and 1 or 0
      local okp, errp = false, 'no pulse'
      if pulse then okp, errp = pcall(pulse) end
      out.pulse_n = okp and 1 or 0
      out.pulse_err = okp and '' or tostring(errp):sub(1, 160)
      pcall(function() inst._thought_grant_interval:destroy() end)
      pcall(function() inst._threat_trace:destroy() end)
      return out
   end)
end

-- V-1402 ------------------------------------------------------------------------------------------------------------
function CELL.lootlog()
   return _guard(function()
      local out = {}
      local kind
      for k in pairs(stonehearth.mining._loot_tables or {}) do kind = k; break end
      assert(kind, 'no mining loot table')
      out.kind = tostring(kind)
      local calls = 0
      local real = radiant.util.table_tostring
      local rec = function(...) calls = calls + 1; return real(...) end
      radiant.util.table_tostring = rec
      local ok, loot = pcall(function() return stonehearth.mining:roll_loot(kind) end)
      if radiant.util.table_tostring == rec then radiant.util.table_tostring = real end
      out.roll_n = ok and type(loot) == 'table' and 1 or 0
      out.calls = calls
      out.restored_n = radiant.util.table_tostring == real and 1 or 0
      local M = _module('patches.v1402_lootlog')
      out.c_skipped = M and M.counters.skipped or -1
      return out
   end)
end

-- V-1394 (boot with Ethereal Storage) -------------------------------------------------------------------------------
local RABBIT = 'stonehearth:rabbit'
-- rabbit ids near a point: new ids count, so a wild rabbit walking in or out changes nothing
local function _rabbit_ids(at)
   local ids = {}
   local cube = Cube3(Point3(at.x - 8, at.y - 3, at.z - 8), Point3(at.x + 9, at.y + 4, at.z + 9))
   for id, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if e:get_uri() == RABBIT then ids[e:get_id()] = true end
   end
   return ids
end
local function _new_ids(at, before, skip)
   local n = 0
   for id in pairs(_rabbit_ids(at)) do
      if not before[id] and id ~= skip then n = n + 1 end
   end
   return n
end
local SPAWN_LOOT = { entries = { r = { num_rolls = { min = 1, max = 1 }, items = { r = { type = 'spawn', uri = RABBIT, weight = 1, options = { owner = 'animals' } } } } } }

function CELL.es_start()
   return _guard(function()
      local out = {}
      out.es_loaded_n = type(rawget(_G, 'ethereal_storage')) == 'table' and 1 or 0
      local M = _module('patches.v1394_esspawns')
      -- placed in the output chain (V-1181's guard may sit outside it)
      local V1181 = _module('patches.v1181_etherealsource')
      local cur = radiant.entities.output_items
      out.output_wrapped_n = (M and M._output_wrapper and (cur == M._output_wrapper or (V1181 and cur == V1181._wrapper and M._output_inner ~= nil))) and 1 or 0
      local Drops = radiant.mods.require('stonehearth.components.loot_drops.loot_drops_component')
      out.kill_wrapped_n = (M and M._kill_wrapper and rawget(Drops, '_on_kill_event') == M._kill_wrapper) and 1 or 0
      local LootTable = radiant.mods.require('stonehearth.lib.loot_table.loot_table')
      local o = _origin()
      fx.a1 = _ground(o, -44, -44)
      fx.a2 = _ground(o, 44, -44)
      fx.r1_before, fx.r2_before = _rabbit_ids(fx.a1), _rabbit_ids(fx.a2)
      local marker = radiant.entities.create_entity('stonehearth:object:transient')
      fx.id0 = marker:get_id()
      radiant.entities.destroy_entity(marker)
      -- a mining-like output: the items and the spawns of one real roll
      local items, spawns = LootTable(SPAWN_LOOT):roll_loot()
      out.spawns_rolled = spawns and #spawns or -1
      radiant.entities.output_items(items, fx.a1, 1, 3, { owner = 'player_1', spill_fail_items = true, spawns = spawns })
      -- a kill: a real rabbit with that loot, killed through the game's kill path
      local victim = radiant.entities.create_entity(RABBIT, { owner = 'animals' })
      radiant.terrain.place_entity(victim, fx.a2)
      victim:add_component('stonehearth:loot_drops'):set_loot_table(SPAWN_LOOT)
      fx.victim_id = victim:get_id()
      radiant.entities.kill_entity(victim, { source_id = 'player_1' })
      return out
   end)
end

function CELL.es_read()
   return _guard(function()
      local out = {}
      out.output_spawned = _new_ids(fx.a1, fx.r1_before or {}, nil)
      -- every rabbit made after the start within 120 blocks of the town, and how far it is from each point
      local o = _origin()
      local far, list, near1, near2 = 0, {}, 0, 0
      local big = Cube3(Point3(o.x - 120, o.y - 40, o.z - 120), Point3(o.x + 121, o.y + 41, o.z + 121))
      for _, e in pairs(radiant.terrain.get_entities_in_cube(big)) do
         if e:get_uri() == RABBIT and e:get_id() > (fx.id0 or 0) and e:get_id() ~= fx.victim_id then
            far = far + 1
            local p = radiant.entities.get_world_grid_location(e)
            if p and p:distance_to(fx.a1) <= 30 then near1 = near1 + 1 end
            if p and p:distance_to(fx.a2) <= 30 then near2 = near2 + 1 end
            if p and #list < 6 then list[#list + 1] = string.format('%d:%d/%d', e:get_id(), math.floor(p:distance_to(fx.a1)), math.floor(p:distance_to(fx.a2))) end
         end
      end
      out.new_rabbits = far
      out.output_new, out.kill_new = near1, near2
      out.new_where = table.concat(list, ',')
      out.kill_spawned = _new_ids(fx.a2, fx.r2_before or {}, fx.victim_id)
      local M = _module('patches.v1394_esspawns')
      out.c_dispatched = M and (M.counters.dispatched + M.counters.cell_dispatched) or -1
      out.c_kill_spawns = M and M.counters.kill_spawns or -1
      return out
   end)
end

-- V-1412 ----------------------------------------------------------------------------------------------------------
-- a real Build2 building entity made and placed exactly as the building service does (building_service.lua:268-269),
-- three oak logs of banked surplus handed back through V-908's live return; where do they land?
function CELL.v908drop()
   return _guard(function()
      local out = {}
      local V908 = require 'patches.v908_bankreturn'
      local B = radiant.mods.require('stonehearth.components.building2.building')
      out.fix_installed_n = rawget(B, '_aoc_v908') == true and 1 or 0
      local landing = stonehearth.town:get_town('player_1'):get_landing_location()
      local be = radiant.entities.create_entity('stonehearth:build2:entities:building', { owner = 'player_1' })
      radiant.terrain.place_entity_at_exact_location(be, Point3(0, 0, 0))
      local bl = radiant.entities.get_world_grid_location(be)
      out.building_at = bl and string.format('%d,%d,%d', bl.x, bl.y, bl.z) or 'nil'
      out.building_to_banner = bl and math.floor(bl:distance_to(landing)) or -1
      local self = setmetatable({ _entity = be, _sv = { _aoc_v908 = { ['wood resource'] = { { uri = 'stonehearth:resources:wood:oak_log', stacks = 3, quality = 1 } } },
                                                        _banked_resources = { ['wood resource'] = { count = 3 } } } }, { __index = B })
      local before = #V908.recent
      local n = V908._return_surplus(self)
      out.items = n
      local row = V908.recent[#V908.recent]
      local far, near, worst = 0, 0, 0
      for _, e in pairs(radiant.terrain.get_entities_in_cube(Cube3(Point3(landing.x - 10, landing.y - 6, landing.z - 10), Point3(landing.x + 11, landing.y + 7, landing.z + 11)))) do
         if e:get_uri() == 'stonehearth:resources:wood:oak_log' and e:get_id() > be:get_id() then
            near = near + 1
            local p = radiant.entities.get_world_grid_location(e)
            if p then worst = math.max(worst, math.floor(p:distance_to(landing))) end
            _destroy(e)
         end
      end
      out.near_banner, out.worst_to_banner = near, worst
      out.drop = row and row.drop and string.format('%d,%d,%d', row.drop.x, row.drop.y, row.drop.z) or 'nil'
      out.recent_n = #V908.recent - before
      _destroy(be)
      return out
   end)
end

-- V-1414: a make order of `amount` on the carpenter's list for a level-1 recipe of wood only, with logs for it at the
-- town's landing location; make_state reads the order's remaining count on the server
local ord = {}
function CELL.make_order(arg)
   return _guard(function()
      local amount = (type(arg) == 'table' and tonumber(arg.amount)) or 4
      local ji = stonehearth.job:get_job_info('player_1', 'stonehearth:jobs:carpenter')
      assert(ji, 'no carpenter job info')
      local ol = ji:get_order_list()
      local best
      for _, cat in pairs(ji:get_recipe_list() or {}) do
         for _, r in pairs(cat.recipes or {}) do
            local rr = r.recipe or r
            local ok = type(rr.produces) == 'table' and rr.produces[1] and (rr.level_requirement or 1) <= 1 and type(rr.ingredients) == 'table'
               and #rr.ingredients > 0 and not rr.manual_unlock and not rr.is_auto_craft
            for _, ing in ipairs(rr.ingredients or {}) do
               if ing.material ~= 'wood resource' then ok = false end
            end
            if ok and (not best or rr.recipe_name < best.recipe_name) then best = rr end
         end
      end
      assert(best, 'no level-1 wood-only carpenter recipe')
      local inv = stonehearth.inventory:get_inventory('player_1')
      local o = _origin()
      for i = 1, 30 do
         local e = radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = 'player_1' })
         local forms = e:get_component('stonehearth:entity_forms')
         local w = forms and forms:get_iconic_entity() or e
         radiant.terrain.place_entity(w, _ground(o, -4 + (i % 6), 4 + math.floor(i / 6)))
         inv:add_item(w)
      end
      local order = ol:add_order('player_1', best, { type = 'make', amount = amount })
      assert(order, 'add_order returned nil')
      ord.order = order
      local n = 0
      for _ in ipairs(rawget(ol, '_sv').orders or {}) do n = n + 1 end
      return { order_id = order:get_id(), recipe = tostring(best.recipe_name), amount = amount, orders = n }
   end)
end
function CELL.make_state()
   return _guard(function()
      local o = ord.order
      assert(o, 'no order')
      local sv = rawget(o, '_sv') or {}
      local cond = sv.condition or {}
      local gone = false
      pcall(function() gone = o.__destroyed == true or sv.order_list == nil end)
      return { remaining = cond.remaining or -1, amount = cond.amount or -1, gone_n = gone and 1 or 0 }
   end)
end

-- V-1407 ------------------------------------------------------------------------------------------------------------
function CELL.shuffle()
   return _guard(function()
      local out = {}
      local C = radiant.mods.require('stonehearth.ai.actions.combat.combat_idle_shuffle_action')
      out.fix_installed_n = rawget(C, '_aoc_v1407_installed') == true and 1 or 0
      local o = _origin()
      local a = radiant.entities.create_entity('stonehearth:rabbit', { owner = 'animals' })
      local b = radiant.entities.create_entity('stonehearth:rabbit', { owner = 'animals' })
      radiant.terrain.place_entity(a, _ground(o, 40, 40), { force_iconic = false })
      radiant.terrain.place_entity(b, _ground(o, 43, 40), { force_iconic = false })
      local action = setmetatable({}, { __index = C })
      local function call(x, y)
         local ok, r = pcall(function() return C._choose_destination(action, x, y) end)
         return ok, ok and r or nil, ok and '' or tostring(r)
      end
      local ok1, d1, e1 = call(a, b)
      out.both_placed_ok_n, out.both_placed_dest_n, out.both_placed_err = ok1 and 1 or 0, d1 and 1 or 0, e1
      radiant.terrain.remove_entity(b)
      out.target_in_world_n = radiant.entities.get_world_grid_location(b) and 1 or 0
      local ok2, d2, e2 = call(a, b)
      out.target_gone_ok_n, out.target_gone_dest_n, out.target_gone_err = ok2 and 1 or 0, d2 and 1 or 0, e2
      radiant.terrain.place_entity(b, _ground(o, 43, 40), { force_iconic = false })
      radiant.terrain.remove_entity(a)
      local ok3, d3, e3 = call(a, b)
      out.fighter_gone_ok_n, out.fighter_gone_dest_n, out.fighter_gone_err = ok3 and 1 or 0, d3 and 1 or 0, e3
      local M = _module('patches.v1407_shuffle')
      out.guarded = M and (M.counters.guarded + M.counters.cell_guarded) or -1
      _destroy(a); _destroy(b)
      return out
   end)
end

-- V-1432 ------------------------------------------------------------------------------------------------------------
function CELL.skepq()
   return _guard(function()
      local out = {}
      local C = radiant.mods.require('stonehearth_ace.components.bee_skep.bee_skep_component')
      out.fused_n = rawget(C, '_aoc_v1432') == true and 1 or 0
      local o = _origin()
      local skep = radiant.entities.create_entity(SKEP, { owner = 'player_1' })
      radiant.terrain.place_entity(skep, _ground(o, -36, 36), { force_iconic = false })
      local comp = skep:get_component('stonehearth_ace:bee_skep')
      assert(comp, 'no bee skep component')
      comp._sv._paused = false
      local T = stonehearth.terrain
      local real = T.is_sheltered
      local n = 0
      local function counted(fn)
         n = 0
         T.is_sheltered = function(...) n = n + 1; return real(...) end
         local ok, err = pcall(fn)
         T.is_sheltered = real
         return ok, ok and '' or tostring(err), n
      end
      local okO, errO, nO = counted(function() comp:_update() end)
      out.open_ok_n, out.open_err, out.open_queries = okO and 1 or 0, errO, nO
      local loc = radiant.entities.get_world_grid_location(skep)
      local roof = Cube3(Point3(loc.x - 1, loc.y + 4, loc.z - 1), Point3(loc.x + 2, loc.y + 5, loc.z + 2))
      radiant.terrain.add_cube(roof)
      local okR, errR, nR = counted(function() comp:_update() end)
      out.roof_ok_n, out.roof_err, out.roof_queries = okR and 1 or 0, errR, nR
      out.down_after_n = radiant.entities.has_buff(skep, DOWN) and 1 or 0
      radiant.terrain.subtract_cube(roof)
      out.restored_n = (T.is_sheltered == real) and 1 or 0
      _destroy(skep)
      return out
   end)
end

function CELL.drive(cmd, arg)
   local f = CELL[cmd]
   assert(type(f) == 'function', 'unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 597774db
