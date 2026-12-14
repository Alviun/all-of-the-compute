--[[
   V-732 fish trap registry cell (route aoc:drive_v732 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Two small watertight pits are dug into flat terrain and filled through the
   hydrology service (the V409 pulse cell's recipe), a real ACE fish trap anchor is placed on pit A's bank, and the
   trap's own set_water_entity moves it to pit B's water and then to no water. The oracle is the two real registries:
   stonehearth.trapping._fish_traps[water_id].traps[trap_id] and
   stonehearth_ace.water_signal._water_change_listeners[water_id][trap_id].
     setup     dig both pits; returns their centres
     fill      add water to both pits; returns the water ids
     place     the anchor on pit A's south bank, facing the pit
     state     which water the trap holds and both registries for A and B
     move      set_water_entity(B, B's origin)   (A -> B)
     clear     set_water_entity(nil, nil)        (B -> nil; stock then destroys the trap, as with dried-up water)
     cleanup   the trap (if any) is destroyed; the pits and their water stay (disposable world)
   V-1021 (tools/cells/sixreal.ps1) rides the same fixture: a second real anchor on the same bank shares pit A's water,
   so ACE's own service informs the first trap (register_fish_trap -> next game loop -> recheck_effective_water_volume)
   and both traps run _recalc_effective_water_volume through the game's own callers.
     topup     pit A filled again (the first fill is gone about a minute later at game speed 4); the water body is
               read again
     place2    a second anchor beside the first on pit A's south bank
     resolve2  as resolve, for the second trap
     recalc    per trap: effective water volume, conflicting traps, water region area; the traps registered for A's
               water; V-1021's counters (live map read, copy asked)
     drop2     the second trap is destroyed (ACE unregisters it and informs the first)
]]

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v732_cell'))
local HALF, DEPTH = 3, 3
local fx = {}

local function terrain_y(x, z)
   local ok, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   return (ok and p) and p.y or nil
end
local function flat_at(cx, cz)
   local y0 = terrain_y(cx, cz)
   if not y0 then return nil end
   for x = cx - HALF - 2, cx + HALF + 2 do
      for z = cz - HALF - 2, cz + HALF + 2 do
         if terrain_y(x, z) ~= y0 then return nil end
      end
   end
   for _, e in pairs(radiant.terrain.get_entities_at_point(Point3(cx, y0, cz)) or {}) do
      if e:get_component('stonehearth:water') then return nil end
   end
   return y0
end
local function V()
   local m = require 'patches.v732_fishtrap_registry'   -- not a tail call: env.lua resolves the mod from this frame
   return m
end

function CELL.setup()
   assert(fx.a == nil, 'already set up')
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   assert(o, 'no landing location')
   local found = {}
   for _, off in ipairs({ { -30, 30 }, { 30, 30 }, { -30, -30 }, { 30, -30 }, { 0, 40 }, { 0, -40 }, { 40, 0 }, { -40, 0 },
                          { -50, 50 }, { 50, 50 }, { -50, -50 }, { 50, -50 } }) do
      local x, z = o.x + off[1], o.z + off[2]
      local y = flat_at(x, z)
      if y then found[#found + 1] = { x = x, y = y, z = z } end
      if #found == 2 then break end
   end
   assert(#found == 2, 'two flat footprints not found around the village (found ' .. #found .. ')')
   fx.a, fx.b = found[1], found[2]
   for _, p in ipairs(found) do
      radiant.terrain.subtract_region(Region3(Cube3(Point3(p.x - HALF, p.y - DEPTH, p.z - HALF), Point3(p.x + HALF + 1, p.y, p.z + HALF + 1))))
   end
   log:always('V732CELL setup a=%d,%d,%d b=%d,%d,%d', fx.a.x, fx.a.y, fx.a.z, fx.b.x, fx.b.y, fx.b.z)
   return { ok_n = 1, a = string.format('%d,%d,%d', fx.a.x, fx.a.y, fx.a.z), b = string.format('%d,%d,%d', fx.b.x, fx.b.y, fx.b.z) }
end

function CELL.fill()
   local HY = stonehearth.hydrology
   local layer = (2 * HALF + 1) * (2 * HALF + 1)
   local out = { ok_n = 1 }
   for _, k in ipairs({ 'a', 'b' }) do
      local p = fx[k]
      local fill_pt = Point3(p.x, p.y - DEPTH, p.z)
      HY:add_water(layer * 1.3, fill_pt)
      local w = HY:get_water_body_at(fill_pt)
      assert(w, 'no water body in pit ' .. k)
      fx['water_' .. k] = w
      out['water_' .. k] = w:get_id()
   end
   return out
end

function CELL.place()
   local p = fx.a
   local trap = radiant.entities.create_entity('stonehearth_ace:trapper:fish_trap_anchor', { owner = 'player_1' })
   radiant.terrain.place_entity_at_exact_location(trap, Point3(p.x, p.y, p.z + HALF + 1), { force_iconic = false, facing = 0 })
   local ft = trap:get_component('stonehearth_ace:fish_trap') or trap:add_component('stonehearth_ace:fish_trap')
   assert(ft and ft._sv, 'fish trap component missing on the placed anchor')
   fx.trap, fx.ft, fx.trap_id = trap, ft, trap:get_id()
   return { ok_n = 1, trap = trap:get_id() }
end

function CELL.state()
   local out = { ok_n = 1 }
   local trap = fx.trap
   out.trap_valid_n = (trap and trap:is_valid()) and 1 or 0
   local tid = fx.trap_id or -1
   local cur = fx.ft and trap and trap:is_valid() and fx.ft._sv.water_entity
   out.trap_water = (cur and cur:is_valid()) and cur:get_id() or 0
   local ts, ws = stonehearth.trapping, stonehearth_ace.water_signal
   for _, k in ipairs({ 'a', 'b' }) do
      local w = fx['water_' .. k]
      local wid = w and w:get_id() or -1
      local d = ts._fish_traps and ts._fish_traps[wid]
      local l = ws._water_change_listeners and ws._water_change_listeners[wid]
      out['trapping_' .. k .. '_n'] = (d and d.traps[tid] ~= nil) and 1 or 0
      out['listener_' .. k .. '_n'] = (l and l[tid] ~= nil) and 1 or 0
   end
   local c = V().counters
   out.v732_changes = c.changes
   out.v732_released = c.released_listener
   out.v732_destroy_released = c.destroy_released
   return out
end

-- ACE's placement resolves the water on the anchor's parent trace; when it has not, the explicit startup call (the
-- V409 pulse cell's fallback) gives the trap pit A's water.
function CELL.resolve()
   assert(fx.ft and fx.trap:is_valid(), 'no live trap')
   local how = 'placement'
   if fx.ft._sv.water_entity ~= fx.water_a then
      how = 'explicit'
      local a = fx.a
      fx.ft:set_water_entity(fx.water_a, Point3(a.x, a.y, a.z + HALF), true)
   end
   local out = CELL.state()
   out.how = how
   return out
end

function CELL.move()
   assert(fx.ft and fx.trap:is_valid(), 'no live trap')
   -- the pits are congruent, so B's origin is the trap's resolved origin in A moved by the pit offset
   local o, a, b = fx.ft._sv.origin, fx.a, fx.b
   assert(o, 'the trap has no resolved origin')
   local ob = Point3(o.x + b.x - a.x, o.y + b.y - a.y, o.z + b.z - a.z)
   V()._in_cell = true
   local ok, err = pcall(function() fx.ft:set_water_entity(fx.water_b, ob, false) end)
   V()._in_cell = false
   assert(ok, tostring(err))
   return CELL.state()
end

function CELL.clear()
   assert(fx.ft and fx.trap:is_valid(), 'no live trap')
   V()._in_cell = true
   local ok, err = pcall(function() fx.ft:set_water_entity(nil, nil, false) end)
   V()._in_cell = false
   assert(ok, tostring(err))
   return CELL.state()
end

-- ---- V-1021: two traps in one water ----
function CELL.topup()
   assert(fx.a, 'not set up')
   local HY = stonehearth.hydrology
   local p = fx.a
   local fill_pt = Point3(p.x, p.y - DEPTH, p.z)
   HY:add_water((2 * HALF + 1) * (2 * HALF + 1) * 1.6, fill_pt)
   local w = HY:get_water_body_at(fill_pt)
   assert(w, 'no water body in pit a')
   local same = fx.water_a ~= nil and fx.water_a:is_valid() and fx.water_a:get_id() == w:get_id()
   fx.water_a = w
   return { ok_n = 1, water_a = w:get_id(), same_body_n = same and 1 or 0 }
end

function CELL.place2()
   assert(fx.trap and fx.trap:is_valid(), 'no first trap')
   local p = fx.a
   local trap = radiant.entities.create_entity('stonehearth_ace:trapper:fish_trap_anchor', { owner = 'player_1' })
   local id = trap:get_id()
   radiant.terrain.place_entity_at_exact_location(trap, Point3(p.x + 1, p.y, p.z + HALF + 1), { force_iconic = false, facing = 0 })
   -- ACE destroys a trap that finds no water in front of it, at once
   if not trap:is_valid() then return { ok_n = 0, trap = id, died_n = 1 } end
   local ft = trap:get_component('stonehearth_ace:fish_trap') or trap:add_component('stonehearth_ace:fish_trap')
   assert(ft and ft._sv, 'fish trap component missing on the second anchor')
   fx.trap2, fx.ft2 = trap, ft
   return { ok_n = 1, trap = id, died_n = 0 }
end

function CELL.recalc()
   local out = { ok_n = 1 }
   local ts = stonehearth.trapping
   local d = ts._fish_traps and fx.water_a and fx.water_a:is_valid() and ts._fish_traps[fx.water_a:get_id()]
   out.water_valid_n = (fx.water_a and fx.water_a:is_valid()) and 1 or 0
   local registered = 0
   for _ in pairs(d and d.traps or {}) do registered = registered + 1 end
   out.registered = registered
   for i, k in ipairs({ 'trap', 'trap2' }) do
      local trap, ft = fx[k], fx[k == 'trap' and 'ft' or 'ft2']
      local live = trap and trap:is_valid() and ft
      local region = live and ft._sv.water_region
      out['valid' .. i .. '_n'] = live and 1 or 0
      out['volume' .. i] = live and ft._effective_water_volume or -1
      out['conflicts' .. i] = live and ft._conflicting_traps or -1
      out['area' .. i] = region and region:get_area() or -1
   end
   local ok, W = pcall(function()
      local m = require 'patches.v1021_wins'   -- not a tail call: env.lua resolves the mod from this frame
      return m
   end)
   local c = ok and W and W.counters or {}
   out.live, out.copy = c.v1021_live or 0, c.v1021_copy or 0
   out.installed_n = (ok and W and W.orig and W.orig.v1021_fix) and 1 or 0
   return out
end

function CELL.resolve2()
   assert(fx.ft2 and fx.trap2:is_valid(), 'no live second trap')
   local how = 'placement'
   if fx.ft2._sv.water_entity ~= fx.water_a then
      how = 'explicit'
      local a = fx.a
      fx.ft2:set_water_entity(fx.water_a, Point3(a.x + 1, a.y, a.z + HALF), true)
   end
   local out = CELL.recalc()
   out.how = how
   return out
end

function CELL.drop2()
   assert(fx.trap2 and fx.trap2:is_valid(), 'no live second trap')
   V()._in_cell = true
   pcall(radiant.entities.destroy_entity, fx.trap2)
   V()._in_cell = false
   return CELL.recalc()
end

function CELL.cleanup()
   local n = 0
   if fx.trap2 and fx.trap2:is_valid() then
      V()._in_cell = true
      pcall(radiant.entities.destroy_entity, fx.trap2)
      V()._in_cell = false
   end
   if fx.trap and fx.trap:is_valid() then
      V()._in_cell = true
      pcall(radiant.entities.destroy_entity, fx.trap)
      V()._in_cell = false
      n = 1
   end
   fx = {}
   return { ok_n = 1, destroyed_n = n }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v732_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ffd930ee
