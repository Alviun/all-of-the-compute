--[[
   V-493 / V-494 real pasture cell (route aoc:drive_v493 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). Codex's remaining outcome leg (G-918): a disposable REAL
   sheep -> poyo -> sheep pasture with the actual tag/tracker/owner/deadline before and after, under the
   fix and under the shipped bodies. Two real pastures (stonehearth.shepherd:create_new_pasture, as the
   village setup makes them), two real sheep owned by 'animals', the sim paused for the whole cell so the
   animals stay where they are placed.
     setup    P1 and P2 (sheep pastures) side by side away from the village; S1 captured by P1 and S2 by
              P2 through the live convert_and_add_animals seam (the fix's replica or ACE's body)
     cycle    P1 -> poyo: stock frees S1 (tag gone, despawn after_day buff ADDED, P1 count 0);
              S2 is moved into P1's region; P1 -> sheep: ACE re-claims every sheep in the region --
              S1 (released, untagged) and S2 (still tagged by P2)
     probe    per sheep: tag count, which pastures track it, owner, despawn buff; P1/P2 counts; module counters
              fix:     S1 one tag, tracked by P1, owner player_1, buff ABSENT; S2 one tag, P2 only; P1 count 1
              shipped: S1 keeps the buff (V-494); S2 gets a second tag and both pastures track it (V-493)
     cleanup  both pastures destroyed (their release frees the sheep: a fresh free must create a new deadline),
              then the sheep, then the sim resumes at the speed the cell found
   Provenance: V493._cell_active is true from setup to cleanup, so no product DELIVERED row is consumed.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local SHEEP = 'stonehearth:sheep'
local POYO = 'stonehearth:poyo'
local TAG = 'stonehearth:pasture_equipment:tag'
local DESPAWN = 'stonehearth:buffs:despawn:after_day'
local SESSION = { player_id = 'player_1' }
local SIZE = 8

local fx = {}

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

local function _set_speed(speed)
   local ok = pcall(function() stonehearth.game_speed:set_game_speed(speed, true) end)
   return ok
end

local function _pc(p) return p and p:is_valid() and p:get_component('stonehearth:shepherd_pasture') or nil end

local function _tag_count(animal)
   if not (animal and animal:is_valid()) then return -1 end
   local eq = animal:get_component('stonehearth:equipment')
   if not eq then return 0 end
   local n = 0
   for _, item in pairs(eq:get_all_items() or {}) do
      if item and item:is_valid() and item:get_uri() == TAG then n = n + 1 end
   end
   return n
end

local function _tracked_by(animal)
   local id = animal and animal:is_valid() and animal:get_id()
   local who = {}
   for name, p in pairs({ P1 = fx.p1, P2 = fx.p2 }) do
      local pc = _pc(p)
      if pc and id and pc._sv.tracked_critters[id] ~= nil then who[#who + 1] = name end
   end
   table.sort(who)
   return table.concat(who, '+')
end

local function _buff(animal)
   if not (animal and animal:is_valid()) then return -1 end
   return radiant.entities.has_buff(animal, DESPAWN) and 1 or 0
end

local function _owner(animal)
   if not (animal and animal:is_valid()) then return 'gone' end
   return tostring(radiant.entities.get_player_id(animal))
end

local function _count(p)
   local pc = _pc(p)
   return pc and pc._sv.num_critters or -1
end

local function _snapshot(prefix, out)
   out[prefix .. '_s1_tags'] = _tag_count(fx.s1)
   out[prefix .. '_s1_tracked'] = _tracked_by(fx.s1)
   out[prefix .. '_s1_owner'] = _owner(fx.s1)
   out[prefix .. '_s1_buff'] = _buff(fx.s1)
   out[prefix .. '_s2_tags'] = _tag_count(fx.s2)
   out[prefix .. '_s2_tracked'] = _tracked_by(fx.s2)
   out[prefix .. '_s2_owner'] = _owner(fx.s2)
   out[prefix .. '_s2_buff'] = _buff(fx.s2)
   out[prefix .. '_p1_count'] = _count(fx.p1)
   out[prefix .. '_p2_count'] = _count(fx.p2)
end

local function _counters(out)
   pcall(function()
      local V = require 'patches.v493_pasturecapture'
      local c = V.counters
      for _, k in ipairs({ 'converts', 'animals', 'captured', 'skipped_tagged', 'skipped_tracked', 'skipped_foreign', 'skipped_invalid', 'skipped_leased',
                           'ineligible_captured', 'despawn_removed', 'despawn_uncertain', 'capture_errors', 'cell_skipped', 'cell_despawn_removed',
                           'delivered_493', 'delivered_494' }) do out['c_' .. k] = c[k] end
   end)
end

local function _make_pasture(loc, animal_type)
   local p = stonehearth.shepherd:create_new_pasture(SESSION, loc, { x = SIZE, z = SIZE })
   local pc = p:get_component('stonehearth:shepherd_pasture')
   pc:set_pasture_type_command(SESSION, nil, animal_type)
   return p, pc
end

local function _make_sheep(loc)
   local s = radiant.entities.create_entity(SHEEP, { owner = 'animals' })
   radiant.terrain.place_entity_at_exact_location(s, loc)
   return s
end

function CELL.setup(arg)
   local ok, r = pcall(function()
      local out = {}
      local V = require 'patches.v493_pasturecapture'
      V._cell_active = true
      fx.V = V
      pcall(function() fx.speed0 = stonehearth.game_speed:get_game_speed() end)
      out.paused_n = _set_speed(0) and 1 or 0
      local SP = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
      local d = debug.getinfo(SP.convert_and_add_animals, 'S')
      -- the live method is V076's outer wrapper in both legs (it installs after V493); the module flag on
      -- the class tells whether the V-493 replica sits underneath it
      out.fix_installed_n = (rawget(SP, '_aoc_v493') == true) and 1 or 0
      out.live_src = tostring(d.short_src):gsub('\\', '/'):match('([^/]+)%.lua$') or tostring(d.short_src)
      out.wrapper_n = d.short_src:find('v493_pasturecapture', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('ace_shepherd_pasture_component', 1, true) and 1 or 0
      local origin = _origin()
      local dx, dz = tonumber(arg and arg.dx) or 34, tonumber(arg and arg.dz) or 34
      local l1 = _ground(origin, dx, dz)
      local l2 = _ground(origin, dx + SIZE + 4, dz)
      fx.p1, fx.pc1 = _make_pasture(l1, SHEEP)
      fx.p2, fx.pc2 = _make_pasture(l2, SHEEP)
      out.p1_id, out.p2_id = fx.p1:get_id(), fx.p2:get_id()
      out.p1_type, out.p2_type = tostring(fx.pc1:get_pasture_type()), tostring(fx.pc2:get_pasture_type())
      fx.c1 = fx.pc1:get_center_point()
      fx.c2 = fx.pc2:get_center_point()
      fx.s1 = _make_sheep(fx.c1)
      fx.s2 = _make_sheep(fx.c2)
      out.s1_id, out.s2_id = fx.s1:get_id(), fx.s2:get_id()
      _snapshot('wild', out)
      -- the live seam captures each sheep into its pasture (the fix's replica or ACE's body)
      fx.pc1:convert_and_add_animals({ fx.s1 })
      fx.pc2:convert_and_add_animals({ fx.s2 })
      _snapshot('captured', out)
      _counters(out)
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.cycle()
   local ok, r = pcall(function()
      local out = {}
      assert(fx.pc1 and fx.s1 and fx.s2, 'setup first')
      out.to_poyo_n = fx.pc1:set_pasture_type_command(SESSION, nil, POYO) and 1 or 0
      _snapshot('released', out)
      -- S2 (still P2's) stands inside P1 when P1 becomes a sheep pasture again
      radiant.terrain.place_entity_at_exact_location(fx.s2, Point3(fx.c1.x + 1, fx.c1.y, fx.c1.z + 1))
      out.s2_in_p1_n = 1
      out.to_sheep_n = fx.pc1:set_pasture_type_command(SESSION, nil, SHEEP) and 1 or 0
      _snapshot('reclaimed', out)
      _counters(out)
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.cleanup()
   local out = { destroyed_n = 0 }
   pcall(function()
      _snapshot('before_cleanup', out)
      for _, k in ipairs({ 'p1', 'p2' }) do
         local e = fx[k]
         if e and e:is_valid() then
            if pcall(radiant.entities.destroy_entity, e) then out.destroyed_n = out.destroyed_n + 1 end
         end
      end
      -- a fresh free creates a fresh deadline: the pastures' release put the buff back
      out.after_release_s1_buff = _buff(fx.s1)
      out.after_release_s2_buff = _buff(fx.s2)
      out.after_release_s1_tags = _tag_count(fx.s1)
      out.after_release_s2_tags = _tag_count(fx.s2)
      for _, k in ipairs({ 's1', 's2' }) do
         local e = fx[k]
         if e and e:is_valid() then
            if pcall(radiant.entities.destroy_entity, e) then out.destroyed_n = out.destroyed_n + 1 end
         end
      end
   end)
   if fx.V then fx.V._cell_active = false end
   out.resumed_n = _set_speed(fx.speed0 or 1) and 1 or 0
   fx = {}
   out.ok = true; out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v493_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2d28751c
