--[[
   V-600 host cell on demand (route aoc:drive_v600 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). REAL terrain (a pillar added beside the origin), two
   disposable citizens (their ai threads parked), a REAL bow equipped on the shooter, the REAL
   CombatService.in_range with the real weapon data / range modifier, and the REAL
   MoveToTargetableLocation._find_location (the compound's base action) over the real supported
   region / real potential line of sight.
     probe    shooter on top of a pillar 0.55 R above the target (h >= R/2), target one block away
              horizontally: fix -- in_range true (the documented formula extends downward shots)
              and _find_location finds a location on the pillar; control -- the shipped guard says
              false and the seek finds nothing on the pillar. Same height (h 0) is true in both
              legs, far below (h < -R/2) false in both. Everything is torn down inside the call.
   Provenance: the cell flag is raised only around the cell's own calls.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local BOW = 'stonehearth_ace:weapons:long_bow'

local Hold = radiant.class()
Hold.name = 'aoc v600 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args)
   ai:set_think_output()
end
function Hold:run(ai, entity, args)
   ai:suspend('aoc v600 cell hold')
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin (landing location or citizen)')
   return o
end

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

local function _park(e)
   local aic = e and e:get_component('stonehearth:ai')
   if aic then aic:add_custom_action(Hold); return true end
   return false
end

local function _pt(p)
   return p and string.format('(%d,%d,%d)', p.x, p.y, p.z) or ''
end

function CELL.probe(arg)
   local V = require 'patches.v600_rangedheight'
   local fx = {}
   local out = {}
   local ok, r = pcall(function()
      local CS = radiant.mods.require('stonehearth.services.server.combat.combat_service')
      local d = debug.getinfo(CS.in_range, 'S')
      out.wrapper_n = d.short_src:find('v600_rangedheight', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('ace_combat_service', 1, true) and 1 or 0
      local factory = radiant.mods.require('stonehearth_ace.ai.actions.combat.move_to_targetable_location_action')
      local M = factory._base_action
      out.seek_wrapper_n = debug.getinfo(M._find_location, 'S').short_src:find('v600_rangedheight', 1, true) and 1 or 0
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 30, tonumber(arg and arg.dz) or -30)
      local pop = stonehearth.population:get_population('player_1')
      local shooter = pop:create_new_citizen()
      fx.shooter = shooter
      local target = pop:create_new_citizen()
      fx.target = target
      -- the bow decides R: real weapon data + the shooter's real range modifier
      local bow = radiant.entities.create_entity(BOW, { owner = 'player_1' })
      fx.bow = bow
      radiant.entities.equip_item(shooter, bow)
      local weapon = stonehearth.combat:get_main_weapon(shooter)
      out.weapon_is_bow = (weapon == bow) and 1 or 0
      local R = stonehearth.combat:get_weapon_range(shooter, bow)
      out.range = R
      local h_high = math.ceil(0.55 * R)   -- above the shipped guard (h >= R/2), inside the formula
      out.h_high = h_high
      -- the pillar: a solid column h_high blocks tall two blocks east of the target column
      local base = Point3(origin.x + 2, origin.y, origin.z)
      local kinds = radiant.terrain.get_block_types()
      local tag = kinds.rock_layer_1 or kinds.rock_layer_2 or kinds.soil_dark
      fx.pillar = Cube3(base, Point3(base.x + 1, base.y + h_high, base.z + 1), tag)
      radiant.terrain.add_cube(fx.pillar)
      local top = Point3(base.x, base.y + h_high, base.z)
      radiant.terrain.place_entity(shooter, top)
      -- batch155: a target right at the pillar's foot had no line of sight from the top (the segment
      -- grazes the column's own face); six blocks east the descent clears the column while the
      -- formula's horizontal reach (R*sqrt(1+2h/R), well above 6) is untouched
      radiant.terrain.place_entity(target, _ground(origin, 8, 0))
      out.shooter_parked = _park(shooter) and 1 or 0
      out.target_parked = _park(target) and 1 or 0
      local sl = radiant.entities.get_world_grid_location(shooter)
      local tl = radiant.entities.get_world_grid_location(target)
      out.shooter_at = _pt(sl); out.target_at = _pt(tl)
      out.h_actual = sl.y - tl.y
      out.horizontal = Point3(sl.x, 0, sl.z):distance_to(Point3(tl.x, 0, tl.z))
      -- the REAL in_range at the real positions (fix: formula allows; control: guard refuses)
      V._cell_active = true
      out.in_range_high = stonehearth.combat:in_range(shooter, target, bow) and 1 or 0
      -- same height and far below through the same body with explicit locations
      out.in_range_same = stonehearth.combat:in_range(shooter, target, bow, Point3(tl.x + 1, tl.y, tl.z), tl) and 1 or 0
      out.in_range_far_below = stonehearth.combat:in_range(shooter, target, bow, Point3(tl.x + 1, tl.y - math.ceil(0.6 * R), tl.z), tl) and 1 or 0
      -- the public predicate is the shipped body for direct callers in both legs
      out.public_high = stonehearth.combat:location_in_range(sl, tl, R) and 1 or 0
      -- the REAL seek from the pillar top: the candidate on the pillar is h_high above the target
      local seeker = M()
      local okf, found = pcall(M._find_location, seeker, shooter, target)
      V._cell_active = false
      out.seek_ok = okf and 1 or 0
      out.seek_err = okf and '' or tostring(found)
      out.seek_found = (okf and found) and 1 or 0
      out.seek_at = (okf and found) and _pt(found) or ''
      out.seek_on_pillar = (okf and found and found.y >= tl.y + h_high - 1) and 1 or 0
      local c = V.counters
      out.checks = c.checks; out.ranged = c.ranged; out.reach_or_default = c.reach_or_default; out.seek_checks = c.seek_checks; out.seek_ranged = c.seek_ranged
      out.changed_allow = c.changed_allow; out.changed_reject = c.changed_reject; out.cell_changed = c.cell_changed; out.delivered = c.delivered; out.delegated_mp = c.delegated_mp
      return out
   end)
   local res
   if ok then res = r; res.ok = true; res.ok_n = 1 else res = { ok = false, ok_n = 0, err = tostring(r) } end
   -- teardown inside the call
   local destroyed = 0
   pcall(function()
      for _, k in ipairs({ 'shooter', 'target' }) do
         local e = fx[k]
         if e and e:is_valid() then
            local aic = e:get_component('stonehearth:ai')
            if aic then pcall(function() aic:remove_custom_action(Hold) end) end
         end
      end
   end)
   for _, k in ipairs({ 'bow', 'target', 'shooter' }) do
      local e = fx[k]
      if e and e:is_valid() then
         local okd = pcall(radiant.entities.destroy_entity, e)
         if okd then destroyed = destroyed + 1 end
      end
   end
   pcall(function() if fx.pillar then radiant.terrain.subtract_cube(fx.pillar) end end)
   res.destroyed_n = destroyed
   V._cell_active = false
   return res
end

-- probe2 (G-914 contract's remaining automatic arms, one synchronous command, torn down inside the call): the REAL
-- in_range with explicit locations for bow (R 30) and long bow (R 32) on both sides of the shipped R/2 threshold,
-- far below, the formula's own boundary h = -R/2, the melee reach branch (wooden sword, reach 1.5: unchanged, the
-- public predicate decides in both legs) and a blocked line of sight through in_range_and_has_line_of_sight at real
-- positions. Verdicts are recorded per case next to the shipped public predicate's own answer; the fix leg's
-- changed_allow/cell_changed deltas bind which cases the fix changed. The ranged-attack/retreat consumers (AI run)
-- are not driven here.
local BOW_SHORT = 'stonehearth:weapons:bow'
local SWORD = 'stonehearth:weapons:wooden_sword'

function CELL.probe2(arg)
   local V = require 'patches.v600_rangedheight'
   local fx = {}
   local out = {}
   local ok, r = pcall(function()
      local CS = radiant.mods.require('stonehearth.services.server.combat.combat_service')
      local d = debug.getinfo(CS.in_range, 'S')
      out.wrapper_n = d.short_src:find('v600_rangedheight', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('ace_combat_service', 1, true) and 1 or 0
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 30, tonumber(arg and arg.dz) or -36)
      local pop = stonehearth.population:get_population('player_1')
      local shooter = pop:create_new_citizen()
      fx.shooter = shooter
      local target = pop:create_new_citizen()
      fx.target = target
      radiant.terrain.place_entity(target, origin)
      radiant.terrain.place_entity(shooter, _ground(origin, 6, 0))
      out.shooter_parked = _park(shooter) and 1 or 0
      out.target_parked = _park(target) and 1 or 0
      local tl = radiant.entities.get_world_grid_location(target)
      local c0 = {}
      for k, v in pairs(V.counters) do c0[k] = v end
      local cases = {}
      local function rec(name, verdict, shipped)
         cases[#cases + 1] = string.format('%s=%d/%d', name, verdict and 1 or 0, shipped and 1 or 0)
         out['c_' .. name] = verdict and 1 or 0
         out['s_' .. name] = shipped and 1 or 0
      end
      V._cell_active = true
      out.phase = 'ranged'
      -- ranged: two real bows, explicit locations relative to the target (equipping the second replaces and
      -- discards the first; each weapon is only used while it is the main weapon)
      for _, spec in ipairs({ { key = 'bow', uri = BOW_SHORT }, { key = 'lbow', uri = BOW } }) do
         out.phase = 'ranged_' .. spec.key
         local w = radiant.entities.create_entity(spec.uri, { owner = 'player_1' })
         fx[spec.key] = w
         radiant.entities.equip_item(shooter, w)
         local weapon = stonehearth.combat:get_main_weapon(shooter)
         out[spec.key .. '_equipped'] = (weapon == w) and 1 or 0
         local R = stonehearth.combat:get_weapon_range(shooter, w)
         out[spec.key .. '_R'] = R
         local half = math.ceil(R / 2)
         local function at(h, hx)
            return Point3(tl.x + hx, tl.y + h, tl.z)
         end
         local function chk(name, h, hx)
            local a = at(h, hx)
            local verdict = stonehearth.combat:in_range(shooter, target, w, a, tl)
            local shipped = stonehearth.combat:location_in_range(a, tl, R)
            rec(spec.key .. '_' .. name, verdict, shipped)
         end
         chk('same', 0, 5)                       -- both legs true
         chk('below_threshold', half - 1, 5)     -- h < R/2: both legs true
         chk('at_threshold', half, 5)            -- h >= R/2: shipped false, fix true (formula extends)
         chk('high', math.ceil(0.55 * R), 5)     -- the probe's own case again: shipped false, fix true
         chk('far_below', -math.ceil(0.6 * R), 5)   -- h < -R/2: both false
         chk('boundary_below_h0', -math.floor(R / 2), 0)   -- h = -R/2, straight below: adjusted 0, distance 0
         chk('boundary_below_h1', -math.floor(R / 2), 1)   -- h = -R/2, one block off: false both
         chk('out_of_range_same', 0, math.ceil(R) + 3)     -- horizontal beyond R at same height: both false
      end
      -- melee reach: the reach branch is the public predicate in both legs (G-914 range-only)
      out.phase = 'reach'
      local sword = radiant.entities.create_entity(SWORD, { owner = 'player_1' })
      fx.sword = sword
      radiant.entities.equip_item(shooter, sword)
      out.sword_equipped = (stonehearth.combat:get_main_weapon(shooter) == sword) and 1 or 0
      local reach = (radiant.entities.get_entity_data(sword, 'stonehearth:combat:weapon_data') or {}).reach or -1
      out.reach = reach
      local function chkm(name, h, hx)
         local a = Point3(tl.x + hx, tl.y + h, tl.z)
         local verdict = stonehearth.combat:in_range(shooter, target, sword, a, tl)
         local shipped = stonehearth.combat:location_in_range(a, tl, reach)
         rec('reach_' .. name, verdict, shipped)
      end
      chkm('adjacent', 0, 1)
      chkm('above2', 2, 1)
      chkm('below2', -2, 1)
      -- line of sight at the real positions: same height, six blocks apart, then a wall between. A fresh bow: the
      -- equipment component discards a replaced weapon (batch182: re-equipping the first bow threw 'invalid
      -- reference in native get_id').
      out.phase = 'los'
      local bow2 = radiant.entities.create_entity(BOW_SHORT, { owner = 'player_1' })
      fx.bow2 = bow2
      radiant.entities.equip_item(shooter, bow2)
      out.bow2_equipped = (stonehearth.combat:get_main_weapon(shooter) == bow2) and 1 or 0
      local sl = radiant.entities.get_world_grid_location(shooter)
      out.los_open = stonehearth.combat:in_range_and_has_line_of_sight(shooter, target, bow2) and 1 or 0
      local kinds = radiant.terrain.get_block_types()
      local tag = kinds.rock_layer_1 or kinds.rock_layer_2 or kinds.soil_dark
      local wx = math.floor((sl.x + tl.x) / 2)
      fx.wall = Cube3(Point3(wx, tl.y, tl.z - 2), Point3(wx + 1, tl.y + 4, tl.z + 3), tag)
      radiant.terrain.add_cube(fx.wall)
      out.los_blocked = stonehearth.combat:in_range_and_has_line_of_sight(shooter, target, bow2) and 1 or 0
      radiant.terrain.subtract_cube(fx.wall)
      fx.wall = nil
      out.los_open_again = stonehearth.combat:in_range_and_has_line_of_sight(shooter, target, bow2) and 1 or 0
      out.phase = 'done'
      V._cell_active = false
      out.cases = table.concat(cases, ' ')
      local c = V.counters
      out.d_checks = c.checks - (c0.checks or 0)
      out.d_ranged = c.ranged - (c0.ranged or 0)
      out.d_reach = c.reach_or_default - (c0.reach_or_default or 0)
      out.d_changed_allow = c.changed_allow - (c0.changed_allow or 0)
      out.d_changed_reject = c.changed_reject - (c0.changed_reject or 0)
      out.d_cell_changed = c.cell_changed - (c0.cell_changed or 0)
      out.delivered = c.delivered
      return out
   end)
   local res
   if ok then res = r; res.ok = true; res.ok_n = 1 else res = { ok = false, ok_n = 0, err = tostring(r), phase = out.phase or '' } end
   local destroyed = 0
   pcall(function()
      for _, k in ipairs({ 'shooter', 'target' }) do
         local e = fx[k]
         if e and e:is_valid() then
            local aic = e:get_component('stonehearth:ai')
            if aic then pcall(function() aic:remove_custom_action(Hold) end) end
         end
      end
   end)
   -- Equipped weapons die with their owner, so destroyed_n counts only the entities still valid at this point;
   -- left_n (fixture entities still valid afterwards) is the teardown criterion.
   local keys = { 'bow2', 'sword', 'lbow', 'bow', 'target', 'shooter' }
   for _, k in ipairs(keys) do
      local e = fx[k]
      if e and e:is_valid() then
         local okd = pcall(radiant.entities.destroy_entity, e)
         if okd then destroyed = destroyed + 1 end
      end
   end
   local left = 0
   for _, k in ipairs(keys) do
      local e = fx[k]
      if e and e:is_valid() then left = left + 1 end
   end
   pcall(function() if fx.wall then radiant.terrain.subtract_cube(fx.wall) end end)
   res.destroyed_n = destroyed
   res.left_n = left
   V._cell_active = false
   return res
end

function CELL.drive(cmd, arg)
   -- real_* commands belong to the real-consumer carrier (patches/v600real_cell.lua); plain require in a closure
   if tostring(cmd):sub(1, 5) == 'real_' then
      local REAL = require 'patches.v600real_cell'
      return REAL.drive(cmd, arg)
   end
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v600_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 203d0efa
