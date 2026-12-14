--[[
   V-689 cell (route aoc:drive_v689 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only), for the death effect of an entity without a world position (v689_death_effect):
     death    the live RunDeathEffect.run slot on a disposable rabbit created off-world, then placed and run again
     gd_*     a player ACE golem undeployed by its own buff and then killed off-world: its own AI runs the death effect
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local function V()
   local m = require 'patches.v689_nearbyunits'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end
local function b(v) return v and 1 or 0 end

local function anchor()
   local town = stonehearth.town:get_town('player_1')
   assert(town, 'no player_1 town')
   for _, c in town:get_citizens():each() do
      local p = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
      if p then return p end
   end
   error('no placed citizen')
end

-- Part 2 (v689_death_effect): the live RunDeathEffect.run slot on a disposable rabbit that is created but never placed
-- (no world position), then placed and run again. The rabbit is a V-689 cell id, so the guard books cell_skipped and
-- never the receipt. Control: the stock body's place_entity throws (caught here, the positive control). Both legs:
-- the placed run is the stock path (proxy + effect) and returns.
function CELL.death()
   local out = { ok_n = 0, err = '' }
   local m = V()
   local e
   local ok, err = pcall(function()
      local RDE = radiant.mods.require('stonehearth.ai.actions.run_death_effect_action')
      assert(type(RDE) == 'table' and type(RDE.run) == 'function', 'RunDeathEffect missing')
      out.slot_is_fix_n = b(rawget(RDE, '_aoc_v689_death') == true and rawequal(RDE.run, m.death_wrapper))
      out.slot_is_stock_n = b(m._matches(RDE.run, m.PIN_DEATH) == true)
      local dc = m.death_counters
      local s0, c0, d0 = dc.skipped, dc.cell_skipped, dc.delivered
      e = radiant.entities.create_entity('stonehearth:rabbit', { owner = '' })
      m._cell_ids[e:get_id()] = true
      out.loc_nil_n = b(radiant.entities.get_world_grid_location(e) == nil)
      local ok1, err1 = pcall(RDE.run, RDE, nil, e, {})
      out.offworld_ok_n = b(ok1)
      out.offworld_err = ok1 and '' or tostring(err1):sub(1, 160)
      radiant.terrain.place_entity(e, anchor() + Point3(2, 0, 2))
      out.placed_n = b(radiant.entities.get_world_grid_location(e) ~= nil)
      local ok2, err2 = pcall(RDE.run, RDE, nil, e, {})
      out.placed_ok_n = b(ok2)
      out.placed_err = ok2 and '' or tostring(err2):sub(1, 160)
      out.cell_skipped_delta = dc.cell_skipped - c0
      out.skipped_delta = dc.skipped - s0
      out.delivered_delta = dc.delivered - d0
      out.ok_n = 1
   end)
   if e then
      pcall(function() m._cell_ids[e:get_id()] = nil end)
      if e:is_valid() then pcall(radiant.entities.destroy_entity, e) end
      out.destroyed_n = b(not e:is_valid())
   end
   if not ok then out.err = tostring(err) end
   return out
end

-- Part 2 natural delivery (G-963 shape; default composition, nothing booked as a cell id): a player ACE golem placed
-- next to a town citizen. undeploy: its health to 10% -> ACE's undeployment buff removes the ROOT from the world and
-- places the iconic (V-688 v3b). die: the off-world root's health to 0 -> the golem's OWN AI runs the ACE DeathAction
-- (health <= 0) -> stonehearth:die -> stonehearth:run_death_effect on an entity with no world position; the product
-- skips the proxy placement and books its bounded receipt. The cell never calls RunDeathEffect.
local GD = nil
local GOLEM = 'stonehearth:monsters:golems:golem_mining'

local function gd_iconic(g)
   local ef = g and g:is_valid() and g:get_component('stonehearth:entity_forms')
   return ef and ef:get_iconic_entity() or nil
end

local function gd_snap(out)
   local g = GD and GD.golem
   out.golem_valid_n = b(g ~= nil and g:is_valid())
   out.golem_loc_n = b(g ~= nil and g:is_valid() and radiant.entities.get_world_grid_location(g) ~= nil)
   local ic = gd_iconic(g)
   out.iconic_loc_n = b(ic ~= nil and ic:is_valid() and radiant.entities.get_world_grid_location(ic) ~= nil)
   out.health_pct = (g and g:is_valid()) and (tonumber(radiant.entities.get_health_percentage(g)) or -1) or -1
   local dc = V().death_counters
   out.d_calls = dc.calls
   out.d_skipped = dc.skipped
   out.d_cell_skipped = dc.cell_skipped
   out.d_delivered = dc.delivered
end

function CELL.gd_setup()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(GD == nil, 'golem delivery fixture live: cleanup first')
      local g = radiant.entities.create_entity(GOLEM, { owner = 'player_1' })
      GD = { golem = g, iconic = nil }
      radiant.terrain.place_entity(g, anchor() + Point3(-4, 0, -4), { force_iconic = false })
      gd_snap(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function gd_set_health(frac)
   local er = GD.golem:get_component('stonehearth:expendable_resources')
   er:set_value('health', frac > 0 and math.max(1, math.floor(er:get_max_value('health') * frac)) or 0)
end

function CELL.gd_undeploy()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(GD and GD.golem:is_valid(), 'no golem')
      gd_set_health(0.1)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.gd_die()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(GD and GD.golem:is_valid(), 'no golem')
      assert(radiant.entities.get_world_grid_location(GD.golem) == nil, 'root still in the world')
      GD.iconic = gd_iconic(GD.golem)
      gd_set_health(0)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.gd_state()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function() gd_snap(out); out.ok_n = 1 end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.gd_cleanup()
   local out = { ok_n = 0, err = '', destroyed = 0 }
   local ok, err = pcall(function()
      if GD then
         for _, e in ipairs({ GD.iconic or gd_iconic(GD.golem), GD.golem }) do
            if e and e:is_valid() then radiant.entities.destroy_entity(e); out.destroyed = out.destroyed + 1 end
         end
      end
      GD = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd)
   if cmd == 'gd_setup' then return CELL.gd_setup() end
   if cmd == 'gd_undeploy' then return CELL.gd_undeploy() end
   if cmd == 'gd_die' then return CELL.gd_die() end
   if cmd == 'gd_state' then return CELL.gd_state() end
   if cmd == 'gd_cleanup' then return CELL.gd_cleanup() end
   if cmd == 'death' then return CELL.death() end
   error('unknown cmd ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dc35212d
