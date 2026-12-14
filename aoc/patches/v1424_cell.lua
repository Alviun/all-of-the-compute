--[[
   V-424 natural delivery fixture (route aoc:drive_v1424, pseudo-id 1424, via call_handlers/cell_dispatch_handler.lua;
   gated by mods.aoc.drive_rpc; harness only, disposable village world). Default composition: V424._in_cell stays
   false and no fixture id enters V424._cell_ids, so the product books the fixture citizen exactly like a village
   citizen. The cell never touches an observer, an item finder, a search or a product method.

     deliver_setup    a 3x3 pit DEPTH deep on a flat, entity-free footprint away from the landing location (terrain
                      snapshot kept), one disposable traitless player_1 citizen on its floor, its calories set to its
                      famished threshold through the expendable resource component (the call the cleric job makes,
                      cleric.lua:84). From here the game acts alone: ACE Eat marks ready on the calorie event and
                      triggers looking_for_food (eat_action.lua:93-118); the citizen's own FoodAvailableObserver arms
                      its realtime timer (food_available_observer.lua:67-75) and wakes up (ACE :52-102); both searches
                      exhaust on the pit floor (no reachable food, so no found -> _reset_timer); the next
                      looking_for_food without a stop (ACE eat_action.lua:66-91 hour-type reconsider -> :120-131
                      marked_unready -> :108-118, or a new think cycle) arms a second wakeup, which overwrites the
                      first pair. The product's normal branch releases the superseded pair and prints the bounded
                      `V424 DELIVERED #1`.
     deliver_state    read-only: product counter deltas, citizen validity, location and hunger
     deliver_hold     fixture hold: calories back to the famished threshold once they fall below half of it, so the
                      wait never reaches malnourishment damage (consumption_component.lua:290-297)
     deliver_cleanup  destroys the citizen (plain, no job), restores the pit from its snapshot when nothing else stands
                      in it; exact accounting

   A receipt printed by a village citizen earlier in the session makes setup skip the fixture.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v424_deliver'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local OWNER = 'player_1'
local HALF, DEPTH, RING = 1, 4, 2
local OFFSETS = { { 24, 0 }, { -24, 0 }, { 0, 24 }, { 0, -24 }, { 24, 24 }, { -24, -24 }, { 24, -24 }, { -24, 24 },
                  { 36, 0 }, { -36, 0 }, { 0, 36 }, { 0, -36 } }
local KEYS = { 'wakeups', 'retained', 'released', 'stock_released', 'kept_in_field', 'foreign_handle', 'release_err', 'pending',
               'retried_ok', 'delegated_mp', 'cell_wakeups', 'cell_retained', 'cell_released', 'cell_stock_released',
               'delivered', 'receipt_err' }

local F = nil   -- the live fixture

local function V()
   local m = require 'patches.v424_finderowner'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

-- V-443 (default on) installs after V424Fix and wraps the slot outermost; it calls V-424 as V443.orig unless the
-- hunger notification setting is off, in which case it skips the wakeup and V-424 never runs.
local function V443()
   local ok, m = pcall(function()
      local x = require 'patches.v443_notifygate'   -- not a tail call: env.lua resolves the requiring module from this frame
      return x
   end)
   return (ok and type(m) == 'table') and m or nil
end

-- 'v424' when V-424 owns the slot, 'v443>v424' when V-443 wraps exactly V-424's wrapper, nil otherwise.
local function chain(live, Vm)
   if rawequal(live, Vm.wakeup) then return 'v424' end
   local g = V443()
   if g and rawequal(live, g.wakeup) and g.shape == 'v424' and rawequal(g.orig, Vm.wakeup) then return 'v443>v424' end
   return nil
end

local function v443_skipped()
   local g = V443()
   return (g and g.counters and tonumber(g.counters.skipped)) or 0
end

local function b(v) return v and 1 or 0 end

local function size(t)
   local n = 0
   for _ in pairs(t or {}) do n = n + 1 end
   return n
end

local function snapc()
   local t, c = {}, V().counters
   for _, k in ipairs(KEYS) do t[k] = tonumber(c[k]) or 0 end
   return t
end

local function top_y(x, z, y)
   local ok, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(x, y, z)) end)
   return (ok and p) and p.y or nil
end

-- the world itself (root/terrain) is not an occupant
local function is_world(e)
   if not e or not e:is_valid() then return true end
   local root = radiant._root_entity
   if root and e:get_id() == root:get_id() then return true end
   return e:get_component('terrain') ~= nil
end

local function occupants(cube)
   local n, names = 0, {}
   for _, e in pairs(radiant.terrain.get_entities_in_cube(cube) or {}) do
      if not is_world(e) then
         n = n + 1
         if #names < 3 then names[#names + 1] = tostring(e) end
      end
   end
   return n, table.concat(names, ' ')
end

-- flat footprint (pit plus a RING-wide ring at one height) with nothing on or above it
local function find_site(o)
   for _, off in ipairs(OFFSETS) do
      local cx, cz = math.floor(o.x + off[1]), math.floor(o.z + off[2])
      local y0 = top_y(cx, cz, o.y)
      local flat = y0 ~= nil
      local x = cx - HALF - RING
      while flat and x <= cx + HALF + RING do
         for z = cz - HALF - RING, cz + HALF + RING do
            if top_y(x, z, o.y) ~= y0 then flat = false; break end
         end
         x = x + 1
      end
      if flat then
         local area = Cube3(Point3(cx - HALF - RING, y0 - DEPTH - 1, cz - HALF - RING), Point3(cx + HALF + RING + 1, y0 + 4, cz + HALF + RING + 1))
         if occupants(area) == 0 then return cx, cz, y0 end
      end
   end
   return nil
end

-- The hunger notification setting: V-443 (default on) skips every FoodAvailable wakeup while it is off (ACE default
-- gameplay_settings.json:205-209, so 124044 never reached V-424). The fixture turns it on for player_1 through ACE's own
-- single-setting writer and restores the exact entry in cleanup (v443_cell.lua:137-163 shape).
local SET_MOD, SET_FIELD = 'stonehearth_ace', 'show_food_unfindable_notification'
local function setting_read()
   local ok, v = pcall(function() return stonehearth.client_state:get_client_gameplay_setting(OWNER, SET_MOD, SET_FIELD, true) end)
   if not ok then return 'err' end
   return tostring(v)
end
local function setting_table()
   local st = stonehearth.client_state:get_client_states()[OWNER]
   assert(st, 'no client state for ' .. OWNER)
   local all = st._sv._gameplay_settings
   assert(type(all) == 'table' and type(all[SET_MOD]) == 'table', 'no uploaded ' .. SET_MOD .. ' settings for ' .. OWNER)
   return all[SET_MOD]
end
local function setting_on()
   local mod = setting_table()
   local e = mod[SET_FIELD]
   F.setting = { mod = mod, entry = e, had = e ~= nil, value = e and e.value, read = setting_read() }
   stonehearth.client_state:set_client_gameplay_setting(OWNER, SET_MOD, SET_FIELD, true)
end
-- 'restored' | 'replaced' (a bulk upload replaced the mod table: the newer table stays) | 'none'
local function setting_restore()
   local sv = F and F.setting
   if not sv then return 'none' end
   F.setting = nil
   local ok, mod = pcall(setting_table)
   if not ok or not rawequal(mod, sv.mod) then return 'replaced' end
   if sv.had then
      sv.entry.value = sv.value
      mod[SET_FIELD] = sv.entry
   else
      mod[SET_FIELD] = nil
   end
   return 'restored'
end
function CELL.deliver_setup(arg)
   local out = { ok_n = 0, err = '', skipped_n = 0, dug_n = 0 }
   local Vm = V()
   local ok, err = pcall(function()
      assert(F == nil, 'a fixture is live: cleanup first')
      local FAO = radiant.mods.require('stonehearth.ai.observers.food_available_observer')
      local ch = type(FAO) == 'table' and chain(rawget(FAO, '_wakeup'), Vm) or nil
      out.chain = tostring(ch)
      out.v443_skipped_before = v443_skipped()
      out.fix_live_n = b(type(FAO) == 'table' and rawget(FAO, '_aoc_v424') == true and ch ~= nil)
      out.find_owner = tostring(Vm.find_owner)
      out.mp_n = b(require('lib.mp_gate').latched())
      out.in_cell_n = b(Vm._in_cell)
      out.cell_ids_n = size(Vm._cell_ids)
      local c0 = snapc()
      out.delivered_before = c0.delivered
      out.wakeups_before = c0.wakeups
      out.retained_before = c0.retained
      assert(out.fix_live_n == 1, 'V-424 fix is not the live _wakeup')
      assert(out.mp_n == 0 and out.in_cell_n == 0 and out.cell_ids_n == 0, 'not a default single-player session')
      if c0.delivered ~= 0 then
         -- a village citizen already spent the receipt in this session: no fixture
         out.skipped_n = 1
         out.ok_n = 1
         return
      end
      local pop = stonehearth.population:get_population(OWNER)
      assert(pop and type(pop.create_new_citizen_traitless) == 'function', 'player_1 population missing')
      local town = stonehearth.town:get_town(OWNER)
      local o = town and town:get_landing_location()
      assert(o, 'no landing location')
      local cx, cz, y0 = find_site(o)
      assert(cx, 'no flat entity-free footprint around the landing location')
      local dig = Cube3(Point3(cx - HALF, y0 - DEPTH, cz - HALF), Point3(cx + HALF + 1, y0, cz + HALF + 1))
      F = { c0 = c0, created = 0, dig = dig, cx = cx, cz = cz, y0 = y0, holds = 0, dug = false }
      setting_on()
      out.setting_before = F.setting.read
      out.setting = setting_read()
      assert(out.setting == 'true', 'the hunger notification setting did not turn on')
      F.snapshot = radiant.terrain.intersect_cube(dig)
      assert(F.snapshot ~= nil, 'no terrain snapshot of the pit')
      radiant.terrain.subtract_cube(dig)
      F.dug = true
      out.dug_n = b(not radiant.terrain.is_terrain(Point3(cx, y0 - 1, cz)) and radiant.terrain.is_terrain(Point3(cx, y0 - DEPTH - 1, cz)))
      out.pit = string.format('%d,%d,%d', cx, y0, cz)
      local c = pop:create_new_citizen_traitless()
      assert(c and c:is_valid(), 'no citizen')
      F.citizen, F.id, F.created = c, c:get_id(), 1
      F.name = tostring(c)
      radiant.terrain.place_entity_at_exact_location(c, Point3(cx, y0 - DEPTH, cz))
      local cons = c:get_component('stonehearth:consumption')
      local er = c:get_component('stonehearth:expendable_resources')
      assert(cons and er, 'citizen lacks consumption or expendable resources')
      F.cons, F.er = cons, er
      F.target = tonumber(cons._famished_threshold)
      assert(F.target and F.target > 0, 'no famished threshold')
      out.calories_spawn = er:get_value('calories')
      er:set_value('calories', F.target)
      out.calories = er:get_value('calories')
      out.hunger = cons:get_hunger_score()
      out.min_hunger = cons:get_min_hunger_to_eat_now()
      out.citizen = F.id
      out.citizen_s = F.name
      out.in_cell_ids_n = b(Vm._cell_ids[F.id] == true)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V424DELIVER setup ok=%d skipped=%d citizen=%s pit=%s dug=%d hunger=%s/%s err=%s', out.ok_n, out.skipped_n,
      tostring(out.citizen_s), tostring(out.pit), out.dug_n, tostring(out.hunger), tostring(out.min_hunger), out.err)
   return out
end

function CELL.deliver_state(arg)
   local out = { ok_n = 0, err = '', hold_due_n = 0 }
   local Vm = V()
   local ok, err = pcall(function()
      local c1 = snapc()
      local base = F and F.c0 or c1
      for _, k in ipairs(KEYS) do out['d_' .. k] = c1[k] - (base[k] or 0) end
      out.delivered = c1.delivered
      out.v443_skipped = v443_skipped()   -- wakeups V-443 skipped (setting off): those never reach V-424
      out.setting = setting_read()   -- re-read every poll: a bulk client upload can replace the mod table
      local g = V443()
      out.v443_ran_on = (g and g.counters and tonumber(g.counters.ran_on)) or -1
      out.in_cell_n = b(Vm._in_cell)
      out.cell_ids_n = size(Vm._cell_ids)
      out.fixture_n = b(F ~= nil and F.citizen ~= nil)
      out.holds = F and F.holds or 0
      if F and F.citizen then
         local c = F.citizen
         out.citizen = F.id
         out.citizen_valid_n = b(c:is_valid())
         if c:is_valid() then
            local p = radiant.entities.get_world_grid_location(c)
            out.loc = tostring(p)
            out.in_pit_n = b(p ~= nil and p.y <= F.y0 - DEPTH and math.abs(p.x - F.cx) <= HALF and math.abs(p.z - F.cz) <= HALF)
            out.calories = F.er:get_value('calories')
            out.hunger = F.cons:get_hunger_score()
            out.min_hunger = F.cons:get_min_hunger_to_eat_now()
            out.hold_due_n = b(tonumber(out.calories) ~= nil and out.calories < F.target / 2)
         end
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_hold(arg)
   local out = { ok_n = 0, err = '', held_n = 0 }
   local ok, err = pcall(function()
      assert(F and F.citizen and F.citizen:is_valid(), 'no live fixture citizen')
      out.calories_before = F.er:get_value('calories')
      if out.calories_before < F.target / 2 then
         F.er:set_value('calories', F.target)
         F.holds = F.holds + 1
         out.held_n = 1
      end
      out.calories = F.er:get_value('calories')
      out.holds = F.holds
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_cleanup(arg)
   local out = { ok_n = 0, err = '', created = 0, destroyed = 0, already_invalid = 0, still_valid = 0, destroy_err = '',
                 pit_dug_n = 0, pit_restored_n = 0, pit_occupants = 0, pit_names = '' }
   local ok, err = pcall(function()
      if not F then return end
      out.setting_restore = setting_restore()
      out.setting_after = setting_read()
      out.created = F.created
      out.holds = F.holds
      local c = F.citizen
      if c then
         if c:is_valid() then
            local okD, eD = pcall(radiant.entities.destroy_entity, c)
            if not okD then out.destroy_err = tostring(eD) end
            if c:is_valid() then out.still_valid = 1 else out.destroyed = 1 end
         else
            out.already_invalid = 1
         end
      end
      if F.dug then
         out.pit_dug_n = 1
         local n, names = occupants(F.dig)
         out.pit_occupants, out.pit_names = n, names
         if n == 0 and out.still_valid == 0 then
            radiant.terrain.add_region(F.snapshot)
            F.dug = false
            out.pit_restored_n = b(radiant.terrain.is_terrain(Point3(F.cx, F.y0 - 1, F.cz)))
         end
      end
   end)
   if ok and out.still_valid == 0 then F = nil end
   if not ok then out.err = tostring(err) end
   out.ok_n = ok and 1 or 0
   log:always('V424DELIVER cleanup ok=%d created=%d destroyed=%d gone=%d still=%d pit_restored=%d occupants=%d err=%s', out.ok_n,
      out.created, out.destroyed, out.already_invalid, out.still_valid, out.pit_restored_n, out.pit_occupants, out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v1424_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 05c11248
