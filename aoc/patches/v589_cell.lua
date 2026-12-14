--[[
   V-589 harness fixture (route aoc:drive_v589 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). One synchronous RPC per case, so no farmer AI can touch the fixture: a real 3x1 farm field (real
   till/plant completions, so ACE's fertilizable layer holds each planted plot), a disposable citizen standing next to
   plot 1 and carrying the real stonehearth_ace:consumables:fertilizer with N stacks, and the LIVE FertilizeCropAdjacent
   class (V-589 wrapper in the fix leg) run as the AI would: start_thinking then run then stop, with an AI shell whose
   execute records run_effect / follow_path instead of animating or walking. The native pathfinder search, the
   reservation, consume_carrying, notify_crop_fertilized and quality all run for real.
     case {kind}  last   = 1 dose, crops on plots 1 and 3 (the defect: a search/reservation/walk after the last dose)
                  full   = 2 doses, crops on plots 1 and 3 (both legs walk to plot 3 and fertilize it)
                  single = 1 dose, one crop on plot 1 (no next crop in either leg)
   Read before stop: follow_path calls, reserved plots, fertilized plots, carrying; after stop: reserved plots.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local CROP = 'stonehearth:crops:turnip_crop'
local FERTILIZER = 'stonehearth_ace:consumables:fertilizer'
local ALIAS = 'stonehearth_ace:actions:fertilize_crop_adjacent'
local SESSION = { player_id = 'player_1' }
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v589_cell'))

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

local function _ai_shell(carrying)
   local lg = require('lib.quiet_log').wrap(radiant.log.create_logger('v589cell'))
   local ai = { CURRENT = { carrying = carrying }, ready = 0, executed = {} }
   ai.log = { detail = function(_, ...) lg:detail(...) end }
   function ai:get_log() return self.log end
   function ai:protect_argument(a) self.protected = a end
   function ai:set_think_output() self.ready = self.ready + 1 end
   function ai:execute(what, args) self.executed[#self.executed + 1] = tostring(what) end
   return ai
end

local function _count(list, what)
   local n = 0
   for _, w in ipairs(list) do if w == what then n = n + 1 end end
   return n
end

local function _plots(field, layer, which)
   local s = {}
   for x = 1, 3 do
      local p = Point3(x - 1, 0, 0)
      local hit = false
      pcall(function()
         if which == 'reserved' then
            hit = layer:get_component('destination'):get_reserved():get():contains(p)
         elseif which == 'fertilizable' then
            hit = layer:get_component('destination'):get_region():get():contains(p)
         elseif which == 'fertilized' then
            hit = field._sv.contents[x][1] and field._sv.contents[x][1].is_fertilized == true
         end
      end)
      if hit then s[#s + 1] = tostring(x) end
   end
   return table.concat(s, ',')
end

function CELL.case(arg)
   local kind = type(arg) == 'table' and arg.kind or 'last'
   local V = require 'patches.v589_fertilizelastdose'
   local fx = {}
   local out = { kind = kind }
   local c0 = {}
   for k, v in pairs(V.counters) do c0[k] = v end
   V._cell_active = true
   local ok, err = pcall(function()
      local C = radiant.mods.load_script(ALIAS)
      out.live_wrapped_n = rawget(C, '_aoc_v589') == true and 1 or 0
      local doses = kind == 'full' and 2 or 1
      local plots = kind == 'single' and { 1 } or { 1, 3 }
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or -14, tonumber(arg and arg.dz) or 14)
      fx.field = stonehearth.farming:create_new_field(SESSION, origin, { x = 3, y = 1 }, 'farm', 0)
      local field = fx.field:get_component('stonehearth:farmer_field')
      local base = field._location
      assert(base, 'field has no _location')
      field:set_crop(nil, nil, CROP)
      for x = 1, 3 do field:notify_till_location_finished(Point3(base.x + x - 1, base.y, base.z)) end
      for _, x in ipairs(plots) do
         -- the real planting completion: crop entity, plantable bookkeeping and ACE's fertilizable point
         field:notify_plant_location_finished(Point3(base.x + x - 1, base.y, base.z))
         assert(field._sv.contents[x][1].contents, 'no crop planted at ' .. x)
      end
      local layer = field._sv._fertilizable_layer
      assert(layer and layer:is_valid(), 'no fertilizable layer')
      out.fertilizable_before = _plots(field, layer, 'fertilizable')
      -- the farmer: a disposable citizen next to plot 1, holding the real fertilizer
      fx.cit = stonehearth.population:get_population('player_1'):create_new_citizen()
      radiant.terrain.place_entity(fx.cit, _ground(base, 0, -1))
      -- a citizen created in this same RPC has no native pathfinder yet (its AI adds one when it starts acting); the
      -- action's search (:141-144) needs it
      out.pathfinder_added_n = fx.cit:get_component('stonehearth:pathfinder') == nil and 1 or 0
      fx.cit:add_component('stonehearth:pathfinder')
      fx.item = radiant.entities.create_entity(FERTILIZER, { owner = fx.cit })
      fx.item:get_component('stonehearth:stacks'):set_stacks(doses)
      assert(radiant.entities.pickup_item(fx.cit, fx.item) ~= false, 'pickup refused')
      out.stacks_before = fx.item:get_component('stonehearth:stacks'):get_stacks()
      local args = { field_layer = layer, location = Point3(base.x, base.y, base.z) }
      local ai = _ai_shell(fx.item)
      local act = setmetatable({}, { __index = C })
      act:start_thinking(ai, fx.cit, args)
      out.think_ready = ai.ready
      act:run(ai, fx.cit, args)
      out.run_effects = _count(ai.executed, 'stonehearth:run_effect')
      out.follow_paths = _count(ai.executed, 'stonehearth:follow_path')
      out.reserved_before_stop = _plots(field, layer, 'reserved')
      out.fertilized = _plots(field, layer, 'fertilized')
      out.fertilizable_after = _plots(field, layer, 'fertilizable')
      local carrying = radiant.entities.get_carrying(fx.cit)
      out.carrying_n = carrying and 1 or 0
      out.item_valid_n = fx.item:is_valid() and 1 or 0
      act:stop(ai, fx.cit, args)
      out.reserved_after_stop = _plots(field, layer, 'reserved')
      out.ok_n = 1
   end)
   V._cell_active = false
   if not ok then out.ok_n = 0; out.err = tostring(err) end
   for k, v in pairs(V.counters) do out['v589_' .. k] = v - (c0[k] or 0) end
   -- teardown, owner-exact: the fertilizer if it survived, the citizen, the field (it destroys its crops and layers)
   out.destroyed_n = 0
   for _, key in ipairs({ 'item', 'cit', 'field' }) do
      pcall(function()
         local e = fx[key]
         if e and e:is_valid() then
            radiant.entities.destroy_entity(e)
            if not e:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
         end
      end)
   end
   log:always('V589CELL case=%s ok=%d follow_paths=%s reserved_before_stop=[%s] fertilized=[%s] err=%s', kind, out.ok_n,
      tostring(out.follow_paths), tostring(out.reserved_before_stop), tostring(out.fertilized), tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local fn = cmd and CELL[cmd]
   assert(cmd ~= 'drive' and type(fn) == 'function', 'v589_cell: unknown command ' .. tostring(cmd))
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 83a45272
