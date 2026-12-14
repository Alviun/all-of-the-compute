--[[
   V-113 real fixture (G-967; server VM, aoc:drive_v113, harness boots only through drive_rpc).
   A disposable level-2 herbalist and ACE Exploration Gardens (stonehearth_ace:herbalist:exploration_garden, mode
   find_native_seed_herb: herbalist level 2, 4h stage cooldowns) driven through the real component and the herbalist's
   own AI. The host reads the registry through V113.cell_snapshot and the garden's own saved fields:
     setup     herbalist created, promoted, levelled to 2; nothing placed yet
     place     one garden placed in the world (startup), returns its id
     state     garden fields (user, owner, stage, uses, usable) + the snapshot for the herbalist and the gardens
     owner     set_owner(garden, another citizen)
     offworld  remove a garden from the world, and place it back with arg.back
     destroy   destroy a garden
     cleanup   destroy every fixture garden; the promoted herbalist stays (G-963)
   The gardens and the herbalist are the cell's own; nothing else in the village is touched.
]]

local Point3 = _radiant.csg.Point3
local GARDEN = 'stonehearth_ace:herbalist:exploration_garden'
local HERBALIST = 'stonehearth:jobs:herbalist'

local CELL = {}
local fx = { gardens = {} }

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

local function _id(e)
   return (e and e:is_valid()) and e:get_id() or 0
end

local function _garden(i)
   local g = fx.gardens[tonumber(i) or 1]
   assert(g and g:is_valid(), 'no fixture garden ' .. tostring(i))
   return g
end

local function _snapshot()
   local V113 = require 'patches.v113_shadow'
   local ids = { _id(fx.herb), _id(fx.other) }
   for _, g in ipairs(fx.gardens) do ids[#ids + 1] = _id(g) end
   local ok, s = pcall(V113.cell_snapshot, ids)
   return ok and s or { err = tostring(s) }
end

local function _garden_row(g)
   local row = { id = _id(g) }
   if g and g:is_valid() then
      local pi = g:get_component('stonehearth_ace:periodic_interaction')
      if pi then
         local sv = pi._sv or {}
         row.user = _id(sv.current_user)
         row.owner = _id(sv.current_owner)
         row.stage = sv.interaction_stage or 0
         row.uses = sv.num_uses or 0
         row.mode = tostring(sv.current_mode)
         row.usable = pi:is_usable() and 1 or 0
         row.in_world = radiant.entities.get_world_grid_location(g) and 1 or 0
      end
   end
   return row
end

function CELL.drive(cmd, arg)
   arg = type(arg) == 'table' and arg or {}
   local out = {}
   if cmd == 'setup' then
      local o = _origin()
      fx.origin = o
      local pop = stonehearth.population:get_population('player_1')
      local herb = pop:create_new_citizen()
      radiant.terrain.place_entity(herb, _ground(o, 4, 2))
      local job = herb:get_component('stonehearth:job')
      job:promote_to(HERBALIST, { skip_visual_effects = true })
      for _ = 1, 3 do
         if job:get_current_job_level() >= 2 then break end
         job:level_up(true)
      end
      fx.herb = herb
      -- another citizen for the owner-change leg
      for _, c in pop:get_citizens():each() do
         if c:is_valid() and c ~= herb then fx.other = c; break end
      end
      out.herb = _id(herb)
      out.other = _id(fx.other)
      out.job = tostring(job:get_job_uri())
      out.level = job:get_current_job_level()
   elseif cmd == 'place' then
      local o = fx.origin or _origin()
      -- the root garden carries the periodic interaction; place_entity would put its iconic form down by default
      local g = radiant.entities.create_entity(GARDEN, { owner = 'player_1' })
      local dx = tonumber(arg.dx) or -6
      local dz = tonumber(arg.dz) or 4
      radiant.terrain.place_entity(g, _ground(o, dx, dz), { force_iconic = false })
      fx.gardens[#fx.gardens + 1] = g
      out.index = #fx.gardens
      out.garden = _id(g)
   elseif cmd == 'owner' then
      local g = _garden(arg.index)
      local pi = g:get_component('stonehearth_ace:periodic_interaction')
      out.changed = pi:set_owner(arg.clear and nil or fx.other) == true
   elseif cmd == 'offworld' then
      local g = _garden(arg.index)
      if arg.back then
         local o = fx.origin or _origin()
         radiant.terrain.place_entity(g, _ground(o, tonumber(arg.dx) or 6, tonumber(arg.dz) or -4), { force_iconic = false })
      else
         radiant.terrain.remove_entity(g)
      end
   elseif cmd == 'destroy' then
      local g = _garden(arg.index)
      out.destroyed = _id(g)
      radiant.entities.destroy_entity(g)
   elseif cmd == 'adopt' then
      -- load leg: the fixture's gardens from the saved world and their user as the herbalist
      fx.gardens = {}
      local ec = radiant._root_entity:get_component('entity_container')
      for _, child in ec:each_child() do
         if child:get_uri() == GARDEN then fx.gardens[#fx.gardens + 1] = child end
      end
      for _, g in ipairs(fx.gardens) do
         local u = g:get_component('stonehearth_ace:periodic_interaction')._sv.current_user
         if u and u:is_valid() then fx.herb = u; break end
      end
      out.adopted = #fx.gardens
   elseif cmd == 'cleanup' then
      local n = 0
      for _, g in ipairs(fx.gardens) do
         if g and g:is_valid() then radiant.entities.destroy_entity(g); n = n + 1 end
      end
      fx.gardens = {}
      out.destroyed_count = n
   elseif cmd ~= 'state' then
      error('unknown command ' .. tostring(cmd))
   end
   -- every answer carries the current state
   out.herb = out.herb or _id(fx.herb)
   out.gardens = {}
   for i, g in ipairs(fx.gardens) do out.gardens[i] = _garden_row(g) end
   out.snap = _snapshot()
   if fx.herb and fx.herb:is_valid() then
      local j = fx.herb:get_component('stonehearth:job')
      out.level = j and j:get_current_job_level() or 0
   end
   return out
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2f257b75
