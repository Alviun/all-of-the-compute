--[[
   Receives UI-only profiler and engine-counter snapshots.
   Machine-readable log records are consumed by the benchmark tools.
]]

local json = require 'lib.json_encode'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('probe'))

local PerfCallHandler = class()

local MIN_REPORT_GAP_S = 3
local _last_report = 0
-- V-084 (gate v084_fix, default on since its two-player fix/control pair of 2026-11-02; kill switch v084_fix=false): per-reporter
-- throttle and reporter-tagged state, so a second MP client can neither
-- throttle the host's rows nor overwrite the host's probe_state. The host
-- reporter is the attested benchmark player (v084_host_player, default
-- 'player_1'); other reporters keep their own state and ALT log rows.
local _last_report_by = {}

local _ledger_seen = {}   -- V-083: id -> { [seq] = true } ack-dedupe
local _ledger_gen = {}    -- V-083: nonce -> last assigned reporter generation

-- V-083 final form: every reporter (JS context) opens a ledger bound to
-- the run nonce and receives a server-assigned GENERATION. The OPEN log
-- line lets the verdict parser demand exactly one FINAL from the LAST
-- generation; an unbound legacy ledger is inconclusive by definition.
function PerfCallHandler:v083_open_ledger(session, response, nonce)
   local n = tostring(nonce or 'none')
   local g = (_ledger_gen[n] or 0) + 1
   _ledger_gen[n] = g
   log:always('V083LEDGER OPEN nonce=%s gen=%d', n, g)
   response:resolve({ gen = g })
end

-- Play-lane headstart driver support: list the calling player's carrier
-- entities by component so a CEF driver can select and open them without
-- mouse input. Read-only; entity refs are encoded as object:// URIs by the
-- response encoder. Never called in normal play.
function PerfCallHandler:list_world_entities(session, response, half)
   -- storages: public, UI-visible storage entities (ACE opens the stockpile view for them too, zones_mode.js:89-92),
   -- the 8 with the most items first; a loaded save's town may have containers and no stockpile zone
   local out = { stockpiles = {}, storages = {}, farms = {}, pastures = {}, trapping = {}, workshops = {}, citizens = {}, buildings = {}, parties = {}, err = '' }
   local stores = {}
   local ok, err = pcall(function()
      local h = tonumber(half) or 256
      local Cube3, Point3 = _radiant.csg.Cube3, _radiant.csg.Point3
      local cube = Cube3(Point3(-h, -64, -h), Point3(h, 128, h))
      local player_id = (pcall(function() return session.player_id end) and session.player_id) or 'player_1'
      local function add(list, e)
         if #list < 8 then list[#list + 1] = e end
      end
      for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
         if e and e:is_valid() and radiant.entities.get_player_id(e) == player_id then
            if e:get_component('stonehearth:farmer_field') then add(out.farms, e)
            elseif e:get_component('stonehearth:shepherd_pasture') then add(out.pastures, e)
            elseif e:get_component('stonehearth:trapping_grounds') then add(out.trapping, e)
            elseif e:get_component('stonehearth:workshop') then add(out.workshops, e)
            elseif e:get_component('stonehearth:build2:building') then add(out.buildings, e)
            elseif e:get_component('stonehearth:party') then add(out.parties, e)
            elseif e:get_component('stonehearth:job') then add(out.citizens, e)
            elseif e:get_component('stonehearth:stockpile') or e:get_uri() == 'stonehearth:stockpile' then add(out.stockpiles, e)
            end
            local st = e:get_component('stonehearth:storage')
            if st and st:is_public() and not (st.is_hidden and st:is_hidden()) then
               stores[#stores + 1] = { e = e, n = st:get_num_items() or 0 }
            end
         end
      end
      table.sort(stores, function(a, b) return a.n > b.n end)
      for i = 1, math.min(8, #stores) do out.storages[i] = stores[i].e end
   end)
   if not ok then out.err = tostring(err) end
   response:resolve(out)
end

-- Play-lane carrier driver: designate one small mining zone on the terrain a
-- few blocks from the calling player's first citizen, so worker mining
-- (DigAdjacent, work orders) runs in a throwaway world without mouse input.
-- This mutates the world, so it is gated by mods.aoc.drive_rpc (default off)
-- and rejects otherwise. Never called in normal play.
function PerfCallHandler:drive_mining_zone(session, response, half, depth, offset)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok = false, zone = 0, at = '', err = '' }
   local ok, err = pcall(function()
      local Cube3, Point3, Region3 = _radiant.csg.Cube3, _radiant.csg.Point3, _radiant.csg.Region3
      local constants = require 'stonehearth.constants'
      local player_id = (pcall(function() return session.player_id end) and session.player_id) or 'player_1'
      local h, d, o = tonumber(half) or 2, tonumber(depth) or 2, tonumber(offset) or 8
      local anchor
      local cube = Cube3(Point3(-256, -64, -256), Point3(256, 128, 256))
      for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
         if e and e:is_valid() and e:get_component('stonehearth:job') and radiant.entities.get_player_id(e) == player_id then
            anchor = e
            break
         end
      end
      assert(anchor, 'no citizen for ' .. tostring(player_id))
      local loc = radiant.entities.get_world_grid_location(anchor)
      assert(loc, 'citizen has no world location')
      local top = radiant.terrain.get_point_on_terrain(Point3(loc.x + o, loc.y, loc.z + o))
      local x, y, z = top.x, top.y, top.z
      -- Cube3 max is exclusive: the cube covers the d terrain layers under the standable point.
      local region = Region3(Cube3(Point3(x - h, y - d, z - h), Point3(x + h + 1, y, z + h + 1)))
      local zone = stonehearth.mining:dig_region(player_id, region, constants.mining.purpose.MINING, {})
      out.ok = zone ~= nil
      out.zone = zone and zone:get_id() or 0
      out.at = tostring(Point3(x, y, z))
      log:always('DRIVE mining zone ok=%s zone=%s at=%s half=%d depth=%d anchor=%s', tostring(out.ok), tostring(out.zone), out.at, h, d, tostring(anchor))
   end)
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE mining zone FAILED err=%s', out.err)
   end
   response:resolve(out)
end

-- Play-lane carrier driver: queue one real 'make' order on a crafter job's
-- order list (first available non-auto-craft recipe, or the given recipe_key)
-- through the same add_order_command the workshop UI uses. Gated by
-- mods.aoc.drive_rpc like drive_mining_zone. Never called in normal play.
function PerfCallHandler:drive_add_order(session, response, alias, recipe_key)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok = false, alias = tostring(alias), recipe = '', orders = 0, err = '' }
   local ok, err = pcall(function()
      local player_id = (pcall(function() return session.player_id end) and session.player_id) or 'player_1'
      local ji = stonehearth.job:get_job_info(player_id, alias)
      assert(ji, 'no job info for ' .. tostring(alias))
      local order_list = ji:get_order_list()
      assert(order_list, 'job has no order list')
      local chosen
      ji:foreach_available_recipes(function(recipe)
         if chosen then return end
         if recipe.is_auto_craft then return end
         if recipe_key == nil or recipe_key == '' or recipe.recipe_key == recipe_key then
            chosen = recipe
         end
      end)
      assert(chosen, 'no available recipe')
      out.recipe = tostring(chosen.recipe_key or chosen.recipe_name)
      local added = order_list:add_order_command(session, response, chosen, { type = 'make', amount = 1 })
      out.ok = added == true
      local orders = order_list._sv and order_list._sv.orders
      out.orders = type(orders) == 'table' and #orders or 0
      log:always('DRIVE add_order ok=%s alias=%s recipe=%s orders=%d', tostring(out.ok), out.alias, out.recipe, out.orders)
   end)
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE add_order FAILED alias=%s err=%s', out.alias, out.err)
   end
   response:resolve(out)
end

-- Play-lane carrier driver: flip one faction-wide work-order suspend flag
-- through the stock command (fires stonehearth:population:
-- faction_work_order_changed, the V-223 shared-handle carrier). Gated by
-- mods.aoc.drive_rpc. Never called in normal play.
function PerfCallHandler:drive_work_order(session, response, work_order, is_suspended)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok = false, work_order = tostring(work_order), suspended = is_suspended == true, err = '' }
   local ok, err = pcall(function()
      local player_id = (pcall(function() return session.player_id end) and session.player_id) or 'player_1'
      local pop = stonehearth.population:get_population(player_id)
      assert(pop, 'no population for ' .. tostring(player_id))
      pop:set_work_order_suspend_command(session, response, work_order, is_suspended == true)
      out.ok = true
      log:always('DRIVE work_order=%s suspended=%s', out.work_order, tostring(out.suspended))
   end)
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE work_order FAILED err=%s', out.err)
   end
   response:resolve(out)
end

-- Play-lane carrier driver (census-to-BOM boot R326): create the fixtures the
-- open entries name as carriers, through the same server paths the tools use:
-- two trapping grounds (V-212 WildernessSignal, V-477 _try_spawn), one party
-- with two citizens plus two linked ACE patrol banners (V-201, V-364, V-436)
-- and one ACE quest storage zone with two ghost points (V-468). Throwaway
-- worlds only; gated by mods.aoc.drive_rpc. Never called in normal play.
function PerfCallHandler:drive_fixtures(session, response)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { trapping = 0, party = nil, members = 0, banners = 0, quest_zone = nil, err = {} }
   local Cube3, Point3, Point2 = _radiant.csg.Cube3, _radiant.csg.Point3, _radiant.csg.Point2
   local player_id = (pcall(function() return session.player_id end) and session.player_id) or 'player_1'
   local function step(name, fn)
      local ok, err = pcall(fn)
      if not ok then
         out.err[#out.err + 1] = name .. ': ' .. tostring(err)
         log:always('DRIVE fixtures %s FAILED err=%s', name, tostring(err))
      end
   end
   local citizens = {}
   local cube = Cube3(Point3(-256, -64, -256), Point3(256, 128, 256))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if e and e:is_valid() and e:get_component('stonehearth:job') and radiant.entities.get_player_id(e) == player_id then
         citizens[#citizens + 1] = e
         if #citizens >= 2 then break end
      end
   end
   local anchor = citizens[1] and radiant.entities.get_world_grid_location(citizens[1])
   if not anchor then
      out.err[#out.err + 1] = 'no citizen anchor'
      response:resolve(out)
      return
   end
   local function ground(dx, dz)
      return radiant.terrain.get_point_on_terrain(Point3(anchor.x + dx, anchor.y, anchor.z + dz))
   end
   step('trapping_grounds', function()
      for k = 1, 2 do
         local p = ground(-30, -20 + 16 * k)
         local kind = radiant.terrain.get_block_kind_at(Point3(p.x, p.y - 1, p.z)) or 'grass'
         local tg = stonehearth.trapping:create_trapping_grounds(player_id, p, { x = 12, z = 12 }, kind)
         if tg then out.trapping = out.trapping + 1 end
      end
   end)
   local party
   step('party', function()
      party = stonehearth.unit_control:get_controller(player_id):create_party()
      local pc = party:get_component('stonehearth:party')
      for _, c in ipairs(citizens) do
         pc:add_member(c)
         out.members = out.members + 1
      end
      out.party = party
   end)
   step('patrol_banners', function()
      if not party then return end
      -- ACE keys banner models/colours by the population party name
      -- ('party_1'..'party_4', patrol_banner_component.lua:9-12), not the
      -- numeric unit-control id (R326 boot 1: set_model_variant(nil) overload error).
      local party_id = 'party_' .. tostring(party:get_component('stonehearth:party'):get_id())
      local banners = {}
      for k = 1, 2 do
         local b = radiant.entities.create_entity('stonehearth_ace:gizmos:patrol_banner', { owner = player_id })
         b:add_component('stonehearth_ace:patrol_banner'):set_party(party_id)
         radiant.terrain.place_entity(b, ground(10 * k, 24))
         banners[#banners + 1] = b
      end
      local c1, c2 = banners[1]:get_component('stonehearth_ace:patrol_banner'), banners[2]:get_component('stonehearth_ace:patrol_banner')
      c1:set_next_banner(banners[2]); c1:set_prev_banner(banners[2])
      c2:set_next_banner(banners[1]); c2:set_prev_banner(banners[1])
      out.banners = #banners
   end)
   step('quest_storage_zone', function()
      local constants = require 'stonehearth.constants'
      local uri = constants.game_master.quests.QUEST_STORAGE_ZONE_URI
      local p = ground(24, -14)
      local zone = radiant.entities.create_entity(uri, { owner = player_id })
      radiant.terrain.place_entity(zone, p)
      local shape = Cube3(Point3.zero, Point3(2, 1, 2))
      zone:add_component('region_collision_shape')
         :set_region_collision_type(_radiant.om.RegionCollisionShape.NONE)
         :set_region(_radiant.sim.alloc_region3())
         :get_region():modify(function(cursor) cursor:add_unique_cube(shape) end)
      zone:add_component('destination')
         :set_auto_update_adjacent(true)
         :set_region(_radiant.sim.alloc_region3())
         :get_region():modify(function(cursor) cursor:add_unique_cube(shape) end)
      zone:add_component('stonehearth_ace:quest_storage_zone'):apply_settings(Point2(2, 2), 0, { p, p + Point3(1, 0, 1) })
      out.quest_zone = zone
   end)
   log:always('DRIVE fixtures trapping=%d party=%s members=%d banners=%d quest_zone=%s errors=%d', out.trapping, tostring(out.party), out.members, out.banners, tostring(out.quest_zone), #out.err)
   response:resolve(out)
end

-- Play-lane carrier driver (V-476 titanstorm health bar): damage or set the
-- titan's health through the stock weather controller's own method
-- (titanstorm.lua:189-210 apply_damage_to_titan; health field :130-131), so
-- the client health-bar view receives real state deltas. Requires the
-- titanstorm to be the current weather. Gated by mods.aoc.drive_rpc.
function PerfCallHandler:drive_titan_damage(session, response, amount, set_health)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok = false, health = nil, max = nil, err = '' }
   local ok, err = pcall(function()
      local w = stonehearth.weather:get_current_weather()
      assert(w, 'no current weather')
      -- WeatherState keeps the weather script in _sv.script_controller
      -- (weather_state.lua:31,59); the titanstorm script owns the health.
      local ctrl = type(w._sv) == 'table' and w._sv.script_controller or nil
      assert(type(ctrl) == 'table' and type(ctrl.apply_damage_to_titan) == 'function', 'current weather is not the titanstorm controller')
      if set_health ~= nil then
         ctrl._sv.titan_health = math.max(0, math.min(tonumber(set_health) or 0, ctrl._sv.max_titan_health or 500))
         ctrl.__saved_variables:mark_changed()
      else
         ctrl:apply_damage_to_titan(tonumber(amount) or 10)
      end
      out.ok = true
      out.health = ctrl._sv.titan_health
      out.max = ctrl._sv.max_titan_health
      log:always('DRIVE titan_damage amount=%s set_health=%s -> health=%s/%s', tostring(amount), tostring(set_health), tostring(out.health), tostring(out.max))
   end)
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE titan_damage FAILED err=%s', out.err)
   end
   response:resolve(out)
end

-- V-276 host cell driver (throwaway worlds only): cmd = setup | reset | zero |
-- move | read | converge | converge_read | teardown, arg = spec table
-- (setup) or block count (move, converge).
-- Gated by mods.aoc.drive_rpc and requires v276_cell (the cell module owns
-- the fixture and the counting wrappers).
function PerfCallHandler:drive_v276(session, response, cmd, arg)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok = false, cmd = tostring(cmd), err = '' }
   local ok, err = pcall(function()
      local CELL = require 'patches.v276_cell'
      local r
      if cmd == 'setup' then r = CELL.setup(type(arg) == 'table' and arg or {})
      elseif cmd == 'reset' then r = CELL.reset()
      elseif cmd == 'zero' then CELL.zero(CELL.state.footman:get_id()); r = { ok = true }
      elseif cmd == 'move' then r = CELL.move(arg)
      elseif cmd == 'read' then r = CELL.read()
      elseif cmd == 'converge' then r = CELL.converge(arg)
      elseif cmd == 'converge_read' then r = CELL.converge_read()
      elseif cmd == 'teardown' then r = CELL.teardown()
      else error('unknown cmd ' .. tostring(cmd)) end
      for k, v in pairs(r) do
         -- A response key named `n` makes the engine serialize the table as an
         -- array; the client then sees no named fields. Fail loudly instead.
         assert(k ~= 'n', "response key 'n' is not serializable; use count")
         out[k] = v
      end
      out.ok = true
   end)
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE v276 %s FAILED err=%s', tostring(cmd), out.err)
   end
   response:resolve(out)
end

-- V-418 narrow cells driver (throwaway worlds only): cmd = oracle | read |
-- prestart | prestart_read; arg = spec (oracle). Gated by mods.aoc.drive_rpc
-- and requires v418_cell.
function PerfCallHandler:drive_v418(session, response, cmd, arg)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok = false, cmd = tostring(cmd), err = '' }
   local ok, err = pcall(function()
      local CELL = require 'patches.v418_cell'
      local r
      if cmd == 'oracle' then r = CELL.oracle(type(arg) == 'table' and arg or {})
      elseif cmd == 'read' then r = CELL.read()
      elseif cmd == 'prestart' then r = CELL.prestart()
      elseif cmd == 'prestart_read' then r = CELL.prestart_read()
      else error('unknown cmd ' .. tostring(cmd)) end
      for k, v in pairs(r) do
         -- A response key named `n` makes the engine serialize the table as an
         -- array; the client then sees no named fields. Fail loudly instead.
         assert(k ~= 'n', "response key 'n' is not serializable; use count")
         out[k] = v
      end
      out.ok = true
   end)
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE v418 %s FAILED err=%s', tostring(cmd), out.err)
   end
   response:resolve(out)
end

-- V-460 vanilla receipt driver (throwaway worlds only): plants n stock crops,
-- drives them to the terminal stage and fires the guarded seam. Gated by
-- mods.aoc.drive_rpc.
function PerfCallHandler:drive_v460(session, response, leg, n)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok = false, err = '' }
   local ok, err = pcall(function()
      -- n: crop count for the growth arms, or an arm name (pause | checker |
      -- foreign | save | attach) for the remaining V-460 legs
      local r = require('patches.v460_cell').drive(leg, n)
      for k, v in pairs(r) do
         -- A response key named `n` makes the engine serialize the table as an
         -- array; the client then sees no named fields. Fail loudly instead.
         assert(k ~= 'n', "response key 'n' is not serializable; use count")
         out[k] = v
      end
      out.ok = true
   end)
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE v460 FAILED err=%s', out.err)
   end
   response:resolve(out)
end

-- V-470/471/472 host cell driver (throwaway worlds only): cmd = setup |
-- arm { kind, n } | remove { kind } | judge { kind, leg } | teardown.
-- Gated by mods.aoc.drive_rpc.
function PerfCallHandler:drive_v470(session, response, cmd, arg)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok = false, cmd = tostring(cmd), err = '' }
   local ok, err = pcall(function()
      local CELL = require 'patches.v470_cell'
      local r
      if cmd == 'setup' then r = CELL.setup()
      elseif cmd == 'arm' then r = CELL.arm(arg)
      elseif cmd == 'remove' then r = CELL.remove(arg)
      elseif cmd == 'reparent' then r = CELL.reparent(arg)
      elseif cmd == 'judge' then r = CELL.judge(arg)
      elseif cmd == 'teardown' then r = CELL.teardown()
      else error('unknown cmd ' .. tostring(cmd)) end
      for k, v in pairs(r) do
         -- A response key named `n` makes the engine serialize the table as an
         -- array; the client then sees no named fields. Fail loudly instead.
         assert(k ~= 'n', "response key 'n' is not serializable; use count")
         out[k] = v
      end
      out.ok = true
   end)
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE v470 %s FAILED err=%s', tostring(cmd), out.err)
   end
   response:resolve(out)
end

-- V-489 fixture driver (throwaway worlds only): cmd = setup | attach |
-- add_hunter | enable | disable | event | toggle_ed | toggle_de | demote |
-- read | teardown; arg = hunter id | 'all' | { hunters = n }. Gated by
-- mods.aoc.drive_rpc.
function PerfCallHandler:drive_v489(session, response, cmd, arg)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok = false, cmd = tostring(cmd), err = '' }
   local ok, err = pcall(function()
      local CELL = require 'patches.v489_cell'
      local r
      if cmd == 'setup' then r = CELL.setup(type(arg) == 'table' and arg or {})
      elseif cmd == 'attach' then r = CELL.attach()
      elseif cmd == 'add_hunter' then r = CELL.add_hunter()
      elseif cmd == 'enable' then r = CELL.set_hunting(arg or 'all', true)
      elseif cmd == 'disable' then r = CELL.set_hunting(arg or 'all', false)
      elseif cmd == 'event' then r = CELL.event(arg or 'all')
      elseif cmd == 'toggle_ed' then r = CELL.toggle(arg or 'all', 'ed')
      elseif cmd == 'toggle_de' then r = CELL.toggle(arg or 'all', 'de')
      elseif cmd == 'demote' then r = CELL.demote(arg)
      elseif cmd == 'arm_probe' then r = CELL.arm_probe(arg, 'e')
      elseif cmd == 'arm_probe_de' then r = CELL.arm_probe(arg, 'de')
      elseif cmd == 'read' then r = CELL.read()
      elseif cmd == 'teardown' then r = CELL.teardown()
      else error('unknown cmd ' .. tostring(cmd)) end
      for k, v in pairs(r) do
         -- A response key named `n` makes the engine serialize the table as an
         -- array; the client then sees no named fields. Fail loudly instead.
         assert(k ~= 'n', "response key 'n' is not serializable; use count")
         out[k] = v
      end
      out.ok = true
   end)
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE v489 %s FAILED err=%s', tostring(cmd), out.err)
   end
   response:resolve(out)
end

-- AI2 phase 0 driver (throwaway worlds only): cmd = ledger | teardown |
-- install | report. Proves install -> teardown -> install in host with the
-- owner ledger (the auto-exit never flushes a shut_down row). Gated by
-- mods.aoc.drive_rpc.
function PerfCallHandler:drive_ai2(session, response, cmd)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok = false, cmd = tostring(cmd), err = '' }
   local ok, err = pcall(function()
      local AI2 = require 'patches.ai2_shadow'
      if cmd == 'teardown' then
         local l = AI2.teardown()
         out.restored, out.left, out.handles, out.left_keys, out.live = l.restored, l.left, l.handles, table.concat(l.left_keys or {}, ','), AI2.is_live()
         log:always('AI2SHADOW TEARDOWN restored=%d left=%d handles=%d left_keys=%s (rpc)', l.restored, l.left, l.handles, out.left_keys)
      elseif cmd == 'install' then
         local okA, errA = AI2.arm()
         out.armed, out.arm_err, out.live, out.ready_source = okA, tostring(errA or ''), AI2.is_live(), AI2.ready_source()
         log:always('AI2SHADOW REINSTALL ok=%s err=%s live=%s ready_source=%s (rpc)', tostring(okA), tostring(errA or ''), tostring(AI2.is_live()), tostring(AI2.ready_source()))
      elseif cmd == 'ledger' then
         out.live = AI2.is_live()
         out.ready_source = AI2.ready_source()
      elseif cmd == 'report' then
         for _, line in ipairs(AI2.report(AI2.stats, 'RPC')) do log:always('%s', line) end
         out.live = AI2.is_live()
      else error('unknown cmd ' .. tostring(cmd)) end
      out.ok = true
   end)
   if not ok then
      out.err = tostring(err)
      log:always('DRIVE ai2 %s FAILED err=%s', tostring(cmd), out.err)
   end
   response:resolve(out)
end

-- Harness only (force_speed > 0): the page polls this right after load so a save loaded paused starts at the
-- target speed within about a second, instead of at the first report_counters call (>= 10 s later). The regular
-- report path keeps enforcing, so a later re-pause is still corrected.
function PerfCallHandler:force_speed_enforce(session, response)
   local out = { ready = false, cur = -1, target = -1 }
   pcall(function()
      local FS = require 'lib.force_speed'
      FS.enforce()
      local gs = stonehearth.game_speed
      local cur = gs and gs._sv and gs._sv.curr_speed
      local target = radiant.util.get_config('force_speed', 0)
      out.cur = type(cur) == 'number' and cur or -1
      out.target = type(target) == 'number' and target or -1
      out.ready = out.target > 0 and out.cur == out.target
   end)
   response:resolve(out)
end

function PerfCallHandler:report_counters(session, response, report)
   if type(report) ~= 'table' then
      response:reject({ error = 'expected table' })
      return
   end

   local sp = rawget(_G, 'aoc')
   local bench_done = sp and aoc.benchmark_done == true or false
   -- Loop-independent arming hook for the autotest runner (default absent).
   if sp and type(rawget(sp, 'autotest_arm')) == 'function' then
      pcall(sp.autotest_arm)
   end
   -- V-360 harness containment (G-709 GO): a degraded channel drops boolean
   -- values, so the benchmark exit terminal is also carried as a numeric 0/1
   -- plus the exact run nonce. The boolean stays for compatibility; the UI may
   -- exit through the numeric arm only for 1 AND its adopted ledger nonce.
   local bench_done_n = bench_done and 1 or 0
   local bench_nonce = tostring(radiant.util.get_config('benchmark_run_nonce', ''))

   -- V-083 transport ledger: a retried payload that already landed is
   -- acked as a duplicate and never double-logged.
   local led = report.ledger
   if type(led) == 'table' and led.id ~= nil and led.seq ~= nil then
      local seen = _ledger_seen[led.id]
      if not seen then
         seen = {}
         _ledger_seen[led.id] = seen
      end
      if seen[led.seq] then
         response:resolve({ dup = true, bench_done = bench_done, bench_done_n = bench_done_n, bench_nonce = bench_nonce })
         return
      end
      seen[led.seq] = true
   end

   -- Pre-load realtime intervals are replaced with the restored time tracker.
   -- Re-arm save diagnostics from this live post-load RPC path instead.
   if sp then
      pcall(function()
         local FS = require 'lib.force_speed'
         if type(FS.enforce) == 'function' then
            FS.enforce()
         end
      end)
      -- Republish counters after save load for the same timer-lifetime reason.
      pcall(function()
         local PC = require 'lib.perf_counters'
         if type(PC.publish_from_probe) == 'function' then
            PC.publish_from_probe()
         end
      end)

      -- Loaded-save diagnostics also need a work denominator.
      pcall(function()
         local WC = require 'lib.work_counters'
         if type(WC.try_autoinstall) == 'function' then
            WC.try_autoinstall()
         end
      end)
   end

   -- V-084: reporter identity. Stock path (gate off) keeps the shared
   -- state and throttle exactly as before.
   local fixed = radiant.util.get_config('v084_fix', true) ~= false
   local pid = tostring(session and session.player_id or '?')
   local is_host = true
   if fixed then
      is_host = (pid == tostring(radiant.util.get_config('v084_host_player', 'player_1')))
   end

   -- Keep every snapshot for benchmark edge freshness, even when log output
   -- is throttled. ai_sums are cumulative and benchmark.lua takes deltas.
   if sp then
      local state = {
         counters = report.counters_server,
         ai_sums = report.ai_sums,    -- { thinks=, runs=, aborts=, publishes= }
         ui_ok = report.ui_ok,        -- 1 = composited & visible, 0 = stalled
         heals = report.heals or 0,   -- watchdog heal attempts so far
         err_server = report.err_server,   -- error-browser totals, -1 = no trace
         err_client = report.err_client,
         t = radiant.get_realtime(),
      }
      if fixed then
         state.reporter = pid
         if is_host then
            sp.probe_state = state
         else
            sp.probe_state_by_player = sp.probe_state_by_player or {}
            sp.probe_state_by_player[pid] = state
         end
      else
         sp.probe_state = state
      end
   end

   local now = radiant.get_realtime()
   if fixed then
      -- nil, not 0: a reporter's FIRST report is never throttled by the
      -- epoch (found offline by v084_cell on the game's Lua VM).
      local last = _last_report_by[pid]
      if last ~= nil and (now - last) < MIN_REPORT_GAP_S then
         response:resolve({ throttled = true, bench_done = bench_done, bench_done_n = bench_done_n, bench_nonce = bench_nonce })
         return
      end
      _last_report_by[pid] = now
   else
      if (now - _last_report) < MIN_REPORT_GAP_S then
         response:resolve({ throttled = true, bench_done = bench_done, bench_done_n = bench_done_n, bench_nonce = bench_nonce })
         return
      end
      _last_report = now
   end

   -- Non-host reporters (fix on) log ALT rows with a leading reporter tag so
   -- every existing parser keeps reading exactly the host rows.
   local buckets_tag = 'PERFBUCKETS %s'
   local counters_tag = 'PERFCOUNTERS %s'
   if fixed and not is_host then
      buckets_tag = 'PERFBUCKETS_ALT reporter=' .. pid .. ' %s'
      counters_tag = 'PERFCOUNTERS_ALT reporter=' .. pid .. ' %s'
   end

   if type(report.buckets) == 'table' then
      log:always(buckets_tag, json.encode({
         win_s = report.window_s,
         samples = report.samples,
         ui_fps = report.ui_fps,
         max_raf_gap_ms = report.max_raf_gap_ms,
         ledger_seq = report.ledger and report.ledger.seq or nil,
         ledger_late = report.ledger and report.ledger.late or nil,
         ui_ok = report.ui_ok,
         ui_watch = report.ui_watch,
         heals = report.heals,
         -- This explicit payload whitelist must include every emitted counter.
         tracer_uris_live = report.tracer_uris_live,
         trace_handles_live = report.trace_handles_live,
         save_freeze_ms = report.save_freeze_ms,
         err_server = report.err_server,
         err_client = report.err_client,
         avg_ms = report.buckets,
         max_ms = report.buckets_max,
      }))
   end

   if type(report.counters_server) == 'table' or type(report.counters_client) == 'table' then
      log:always(counters_tag, json.encode({
         server = report.counters_server,
         client = report.counters_client,
      }))
   end

   response:resolve({ bench_done = bench_done, bench_done_n = bench_done_n, bench_nonce = bench_nonce })
end

-- V-1309: the datastore of the lamps whose effect the server swapped (patches/v1309_lampparts.lua); nil until installed.
function PerfCallHandler:v1309_get_store(session, response)
   local sp = rawget(_G, 'aoc')
   local store = sp and rawget(sp, '_v1309_store') or nil
   response:resolve({ store = store })
end

-- Exposes whether connection graphs exist. Missing state keeps stock RPCs.
function PerfCallHandler:sperf_get_connection_graph_flag(session, response)
   local sp = rawget(_G, 'aoc')
   local store = sp and rawget(sp, '_t5_flag_store') or nil
   response:resolve({ store = store })
end

-- Returns the transient recipe store used by the UI comparison.
function PerfCallHandler:sperf_get_recipe_store(session, response, alias)
   local store = nil
   pcall(function()
      local ji = stonehearth.job:get_job_info(session.player_id, alias)
      if ji then
         store = rawget(ji, '_sperf_recipe_store')
      end
   end)
   response:resolve({ store = store })
end

-- Return the oracle registry entry and both revision-marked stores for a job.
function PerfCallHandler:sperf_get_recipe_oracle(session, response, alias)
   local out = {}
   pcall(function()
      local Oracle = require 'patches.v066_oracle'
      local entry = Oracle.get_entry(session.player_id, alias)
      if entry then
         out.revision = entry.revision
         out.verdict = entry.verdict
         out.stock_len = entry.stock_len
         out.cand_len = entry.cand_len
      end
      out.reveals = Oracle.get_reveals()
      local ji = stonehearth.job:get_job_info(session.player_id, alias)
      if ji then
         out.stock_store = rawget(ji, '_sperf_oracle_store_stock')
         out.cand_store = rawget(ji, '_sperf_oracle_store_cand')
      end
   end)
   response:resolve(out)
end

-- Return every job alias with oracle data for this player.
function PerfCallHandler:sperf_get_oracle_aliases(session, response)
   local aliases = {}
   pcall(function()
      local Oracle = require 'patches.v066_oracle'
      aliases = Oracle.get_aliases(session.player_id)
   end)
   response:resolve({ aliases = aliases })
end

-- Return readiness timestamps relative to server VM startup and sample the
-- current town, game-speed and game-loop state.
function PerfCallHandler:sperf_k46_timeline(session, response)
   local out = { marks = {}, probes = {} }
   pcall(function()
      local sp = rawget(_G, 'aoc')
      if sp and sp.k46 then
         out.marks = sp.k46.marks
      end
      local ok_town, town = pcall(function()
         return stonehearth.town and stonehearth.town:get_town(session.player_id) ~= nil
      end)
      out.probes.town_for_session = ok_town and town or false
      local ok_speed, speed = pcall(function()
         return stonehearth.game_speed and stonehearth.game_speed:get_game_speed()
      end)
      if ok_speed then
         out.probes.game_speed = speed
      end
      local ok_now, now = pcall(function()
         return radiant.gamestate.now()
      end)
      if ok_now then
         out.probes.game_now_ms = now
      end
      -- Report which services are currently available.
      local services = ''
      pcall(function()
         for _, name in ipairs({ 'town', 'inventory', 'job', 'calendar',
                                 'game_speed', 'population', 'hydrology' }) do
            if stonehearth[name] ~= nil then
               services = services .. name:sub(1, 3) .. '+'
            else
               services = services .. name:sub(1, 3) .. '-'
            end
         end
      end)
      out.probes.services = services
   end)
   response:resolve(out)
end

-- Probe the calling player's town directly. Realtime timers do not advance
-- during this loading window, while RPC handlers remain available.
function PerfCallHandler:sperf_world_ready(session, response)
   local ready = false
   pcall(function()
      ready = stonehearth.town ~= nil
         and stonehearth.town:get_town(session.player_id) ~= nil
   end)
   response:resolve({ ready = ready })
end

-- Return the transient crafter summary store for a job.
function PerfCallHandler:sperf_get_crafter_summary(session, response, alias)
   local store = nil
   pcall(function()
      local Shadow = require 'patches.v077_shadow'
      store = Shadow.get_store(session.player_id, alias)
   end)
   response:resolve({ store = store })
end

-- Return crafter job aliases that currently have members for this player.
function PerfCallHandler:sperf_get_crafter_aliases(session, response)
   local aliases = {}
   pcall(function()
      local Shadow = require 'patches.v077_shadow'
      aliases = Shadow.get_crafter_aliases(session.player_id)
   end)
   response:resolve({ aliases = aliases })
end

-- V-297: returns the synthetic underscore-contract attest store.
function PerfCallHandler:v297_get_probe(session, response)
   local store = nil
   pcall(function()
      local Probe = require 'patches.v297_svprobe'
      if type(Probe.get_store) == 'function' then
         store = Probe.get_store()
      end
   end)
   response:resolve({ store = store })
end

-- Returns the transient datastore used by the save/remoting probe.
function PerfCallHandler:sperf_get_v066_probe(session, response)
   local store = nil
   pcall(function()
      local Probe = require 'patches.v066_probe'
      if type(Probe.get_store) == 'function' then
         store = Probe.get_store()
      end
   end)
   response:resolve({ store = store })
end

function PerfCallHandler:v183_pulse(session, response)
   pcall(function()
      local Cell = require 'patches.v183_cell'
      if type(Cell.pulse) == 'function' then
         Cell.pulse()
      end
   end)
   response:resolve({})
end

-- Uses the server's presence state; failures retain the stock timer.
function PerfCallHandler:sperf_is_multiplayer(session, response)
   local mp = true
   local ok, val = pcall(function()
      return stonehearth.presence:is_multiplayer()
   end)
   if ok then
      mp = val and true or false
   end
   response:resolve({ mp = mp })
end

function PerfCallHandler:get_initial_crops(session, response)
   local ok, result = pcall(function()
      local fs = stonehearth.farming
      local kingdom = stonehearth.population:get_population(session.player_id):get_kingdom()
      local initial = fs._initial_crops and fs._initial_crops[kingdom]
      if type(initial) ~= 'table' then
         return { canonical = false }
      end
      local data = rawget(fs, '_data')
      local crop_list = data and data.player_crops and data.player_crops[session.player_id]
      if crop_list then
         local all = rawget(fs, '_all_crops') or {}
         local herb = rawget(fs, '_herbalist_crops')
         for key in pairs(crop_list) do
            if all[key] == nil and not (herb and herb[key] ~= nil) then
               return { canonical = false }
            end
         end
      end
      local map = {}
      for k, v in pairs(initial) do
         map[k] = v and true or false
      end
      return { canonical = true, kingdom = kingdom, initial_crops = map }
   end)
   if ok then
      response:resolve(result)
   else
      response:resolve({ canonical = false })
   end
end

function PerfCallHandler:get_farm_crop_palette(session, response)
   local ok, result = pcall(function()
      local all = stonehearth.farming:get_all_crop_types(session)
      if type(all) ~= 'table' then
         return { legacy = true }
      end
      local rows = {}
      for k, v in pairs(all) do
         if type(v) == 'table' and v.field_types ~= nil and type(v.crop_info) == 'table' then
            rows[k] = {
               crop_key = v.crop_key,
               crop_type = v.crop_type,
               crop_level_requirement = v.crop_level_requirement,
               ordinal = v.ordinal,
               initial_crop = v.initial_crop,
               field_types = v.field_types,
               crop_info = {
                  icon = v.crop_info.icon,
                  name = v.crop_info.name,
                  description = v.crop_info.description,
                  preferred_seasons = v.crop_info.preferred_seasons,
               },
            }
         end
      end
      -- Workshop field report 2026-08-22 (blank farm UI): every crop
      -- lacking the ACE `field_types` shape is filtered out above, so
      -- a no-ACE (or shape-drifted) install produced an EMPTY palette
      -- that was NOT flagged legacy -- the client then rendered zero
      -- crops instead of falling back. Empty projection => legacy.
      if next(rows) == nil then
         return { legacy = true }
      end
      return { all_crops = rows }
   end)
   if ok then
      response:resolve(result)
   else
      response:resolve({ legacy = true })
   end
end

-- V-360: degraded-boot fallback for the clock/speed HUD. In a degraded
-- client session the game-speed service datastore can fail to remote at
-- all (observed live 2026-08-22: fresh traces on the service object
-- never deliver while every RPC works, and the calendar object traces
-- fine). This returns the datastore's public fields over the working
-- RPC channel so the client can feed the HUD with REAL state instead of
-- a stub.
function PerfCallHandler:v360_speed_state(session, response)
   local out = {}
   local ok = pcall(function()
      local svc = stonehearth.game_speed
      local sv = svc and svc._sv
      if type(sv) == 'table' then
         for k, v in pairs(sv) do
            if type(k) == 'string' and k:sub(1, 1) ~= '_'
               and (type(v) == 'number' or type(v) == 'boolean' or type(v) == 'string') then
               out[k] = v
            end
         end
      end
   end)
   if ok and out.curr_speed ~= nil then
      -- V-360 channel finding (2026-08-23, window probe 18/18 eaten):
      -- deferred responses (response:resolve) ride the per-session
      -- event stream, which is dead for everything registered after
      -- the boot race in a degraded session. A SYNC return rides the
      -- direct HTTP channel, which always works -- so the healer's
      -- fallback must use it.
      out.ok = true
      return out
   end
   -- G-427 p3: the error path must ALSO be a sync return -- a reject
   -- rides the deferred channel that may be eaten.
   return { ok = false, err = 'game_speed state unavailable' }
end

-- V-360 sync-channel calendar snapshot: POD copy of the calendar
-- service's date plus the current season display fields, returned
-- SYNCHRONOUSLY so the clock healer can keep the date widget ticking
-- when the session's deferred/event stream is dead.
function PerfCallHandler:v360_calendar_state(session, response)
   local out = nil
   pcall(function()
      local cal = stonehearth.calendar
      local d = cal and cal._sv and cal._sv.date
      if type(d) == 'table' then
         out = { date = {} }
         for k, v in pairs(d) do
            if type(v) == 'number' or type(v) == 'string' or type(v) == 'boolean' then
               out.date[k] = v
            end
         end
      end
   end)
   pcall(function()
      local seasons = stonehearth.seasons
      local cur = seasons and seasons._sv and seasons._sv.current_season
      if out and type(cur) == 'table' then
         out.season = {}
         for k, v in pairs(cur) do
            if type(v) == 'number' or type(v) == 'string' or type(v) == 'boolean' then
               out.season[k] = v
            end
         end
      end
   end)
   if out and out.date and out.date.day ~= nil then
      out.ok = true
      return out
   end
   -- G-427 p3: sync error path (see v360_speed_state).
   return { ok = false, err = 'calendar state unavailable' }
end

-- G-427/G-429: matched channel/return-type probe matrix -- IDENTICAL
-- controller and payload; the differences are ONLY return channel and
-- return TYPE. Every probe logs a unique server-side ENTRY line first,
-- so entry-without-completion isolates the return/serialization path
-- while missing entry isolates registration/controller/load order.
local probe_log = require('lib.quiet_log').wrap(radiant.log.create_logger('v360probe'))

-- G-430: every probe accepts a client seq and logs ENTRY *and* EXIT
-- with it, so the raw correlated timeline per call-ID is client-send
-- (embedded in the client line as data), server-entry, server-exit,
-- client-completion.
function PerfCallHandler:v360_probe_sync(session, response, seq)
   probe_log:always('V360PROBE ENTRY sync seq=%s', tostring(seq))
   local out = { ok = true, mode = 'sync', seq = seq, gt = radiant.gamestate.now() }
   probe_log:always('V360PROBE EXIT sync seq=%s', tostring(seq))
   return out
end

function PerfCallHandler:v360_probe_deferred(session, response, seq)
   probe_log:always('V360PROBE ENTRY deferred seq=%s', tostring(seq))
   response:resolve({ ok = true, mode = 'deferred', seq = seq, gt = radiant.gamestate.now() })
   probe_log:always('V360PROBE EXIT deferred seq=%s', tostring(seq))
end

function PerfCallHandler:v360_probe_objref(session, response, seq)
   probe_log:always('V360PROBE ENTRY objref seq=%s', tostring(seq))
   -- Same shape as the WORKING stonehearth handlers (get_service /
   -- get_clock_object): a datastore/object REFERENCE, not a POD table.
   local ds = stonehearth.calendar.__saved_variables
   probe_log:always('V360PROBE EXIT objref seq=%s', tostring(seq))
   return ds
end

function PerfCallHandler:v191_viewer_state(session, response, arg1, arg2)
   -- Two caller shapes: UI JS passes one table {force, ack_gen};
   -- client Lua passes SCALARS (force, ack_gen) -- R25b proved the
   -- table-arg form's deferred response never reaches a client-Lua
   -- done callback (the eaten-channel class G-574 point 7 warned
   -- about), so the ack flow uses the scalar form.
   local args
   if type(arg1) == 'table' then
      args = arg1
   else
      args = { force = arg1 == true, ack_gen = arg2 }
   end
   local result = 'err'
   pcall(function()
      local V191 = require 'patches.v191_fastpath'
      local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v191'))
      if args and args.force then
         -- G-385: the client flag-change hook requests an immediate
         -- authoritative re-read; the server trusts only its own
         -- global-config read, never client-supplied flag values.
         result = V191.force_recheck(log)
         log:always('V191 FORCE-RECHECK via klientkrok -> %s', tostring(result))
      else
         result = V191.on_viewer_state(
            args and args.hpaths, args and args.npaths, args and args.gen, log)
      end
   end)
   -- G-574 point 3: echo the client's ack generation verbatim so the
   -- ack-gated flip can bind the answer to its own request; the server
   -- keeps no state keyed by it.
   response:resolve({ result = result, gen = args and args.ack_gen })
end

function PerfCallHandler:sperf_persist_state(session, response)
   local ok, st = pcall(function()
      return require('patches.persist_matrix').get_state()
   end)
   if ok and type(st) == 'table' then
      response:resolve(st)
   else
      response:resolve({ active = false, state = 'err' })
   end
end

function PerfCallHandler:sperf_persist_event(session, response, evt)
   pcall(function()
      require('patches.persist_matrix').on_event(evt)
   end)
   response:resolve({ ok = true })
end

function PerfCallHandler:sperf_v324_matrix_state(session, response)
   local ok, st = pcall(function()
      return require('patches.v324_matrix').get_state()
   end)
   if ok and type(st) == 'table' then
      response:resolve(st)
   else
      response:resolve({ active = false, state = 'err' })
   end
end

function PerfCallHandler:sperf_v324_matrix_event(session, response, evt)
   pcall(function()
      require('patches.v324_matrix').on_event(evt)
   end)
   response:resolve({ ok = true })
end

-- V-447 matrix steering (G-638 p6 locked routes; gate v447_matrix,
-- default OFF, fail-closed). set_weather drives the real
-- WeatherService:set_weather_override (a genuine controller switch;
-- pass uri=nil in teardown to clear the override). Both calls return
-- the state READBACK the verdict must bind each capture to.
local function _v447_weather_readback()
   local w = stonehearth.weather
   local sv = w and w.__saved_variables and w.__saved_variables:get_data()
   local cur = sv and sv.current_weather_state
   local ok, uri = pcall(function() return cur and cur:get_uri() end)
   return {
      override = sv and sv.weather_override or nil,
      current_uri = (ok and uri) or nil,
   }
end

function PerfCallHandler:sperf_v447_set_weather(session, response, uri)
   if radiant.util.get_config('v447_matrix', false) ~= true then
      response:reject({ err = 'v447_matrix gate off' })
      return
   end
   local ok, err = pcall(function()
      assert(uri == nil or type(uri) == 'string', 'uri maste vara nil eller strang')
      stonehearth.weather:set_weather_override(uri, session.player_id)
   end)
   if not ok then
      response:reject({ err = tostring(err) })
      return
   end
   response:resolve(_v447_weather_readback())
end

function PerfCallHandler:sperf_v447_get_state(session, response)
   if radiant.util.get_config('v447_matrix', false) ~= true then
      response:reject({ err = 'v447_matrix gate off' })
      return
   end
   local ok, st = pcall(function()
      return {
         time = stonehearth.calendar:get_time_and_date(),
         weather = _v447_weather_readback(),
      }
   end)
   if ok then
      response:resolve(st)
   else
      response:reject({ err = tostring(st) })
   end
end

-- G-664 p7 M3: coarse activation-cell phase for the client save leg.
-- Fail-closed: 'inactive' whenever the cell is off or not yet armed.
-- G-694 farm-UI smoke: expose the smoke fixture's farm entity ids so the
-- CEF-driven probe can select them for a REAL palette open. Read-only;
-- returns an empty list unless the v200_smoke_fallowfarm fixture ran.
function PerfCallHandler:v200_smoke_farms(session, response)
   local farms = {}
   pcall(function()
      local reg = require 'lib.smoke_registry'
      for _, f in ipairs(reg.farms) do
         table.insert(farms, { id = f.id, fallow = f.fallow })
      end
   end)
   response:resolve({ farms = farms })
end

function PerfCallHandler:get_v451_act_phase(session, response)
   local phase = 'inactive'
   pcall(function()
      local cell = require 'patches.v451_actcell'
      if type(cell) == 'table' and type(cell.phase) == 'string' then
         phase = cell.phase
      end
   end)
   response:resolve({ phase = phase })
end

return PerfCallHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8bd49ade
