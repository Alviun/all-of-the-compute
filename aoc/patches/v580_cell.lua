--[[
   V-580 host cell on demand (route aoc:drive_v580 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). A disposable bee skep (real
   stonehearth_ace:herbalist:bee_skep: base honey + optional loot 0-2 rolls) gets a real
   stonehearth_ace:output component with one real input container (auto_craft output storage:
   storage + stonehearth_ace:input, no filter) as its input; the real _do_spawn_resource runs on
   the automatic no-spill path (harvester nil, spill false) exactly as auto_request_harvest :180
   invokes it. Attempts:
     mixed    input capacity 1: when the loot roll is non-empty the loot fills the slot and the base
              honey is refused (a mixed outcome); a zero roll delivers the base alone (not mixed,
              retried up to 6 times -- the roll is the real RNG); fix: a representative is returned,
              the node depletes once; shipped: nil although an item was delivered, no depletion
     refused  input capacity 0: total refusal -> nil and no depletion in both legs
     full     input capacity 32: everything delivered -> representative and depletion in both legs
   result   counters; cleanup destroys the container's items, the container and the skep.
   Provenance: the node component carries _aoc_v580_cell.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local SKEP = 'stonehearth_ace:herbalist:bee_skep'
local INPUT = 'stonehearth_ace:containers:auto_craft:output_storage'
local fx = {}

local function _origin()
   local o
   pcall(function()
      local town = stonehearth.town:get_town('player_1')
      o = town and town:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin')
   return o
end

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

local function _storage()
   return fx.input and fx.input:get_component('stonehearth:storage')
end

local function _empty_storage()
   local st = _storage()
   if not st then return 0 end
   local n = 0
   for id, item in pairs(st:get_items() or {}) do
      pcall(function() st:remove_item(id) end)
      pcall(radiant.entities.destroy_entity, item)
      n = n + 1
   end
   return n
end

local function _attempt(capacity)
   local st = _storage()
   _empty_storage()
   st:set_capacity(capacity)
   local V = require 'patches.v580_partialharvest'
   local c = V.counters
   local before = { partials = c.partials + c.cell_partials, refusals = c.total_refusals, full = c.full + c.base_only + c.zero_roll, delegated = c.delegated_manual }
   fx.rn._sv.harvestable = true
   local loc = radiant.entities.get_world_grid_location(fx.skep)
   local ok, rep = pcall(function() return fx.rn:_do_spawn_resource(nil, loc, 'player_1', false) end)
   local delivered = st:get_num_items()
   return {
      ok = ok and 1 or 0, err = ok and '' or tostring(rep),
      rep = (ok and rep ~= nil) and 1 or 0, rep_uri = (ok and rep and rep.get_uri) and tostring(rep:get_uri()) or '',
      delivered = delivered, harvestable_after = fx.rn._sv.harvestable and 1 or 0,
      d_partial = (c.partials + c.cell_partials) - before.partials, d_refusal = c.total_refusals - before.refusals,
      d_full = (c.full + c.base_only + c.zero_roll) - before.full, d_delegated = c.delegated_manual - before.delegated,
   }
end

function CELL.probe()
   local V = require 'patches.v580_partialharvest'
   local ok, r = pcall(function()
      local out = {}
      local C = require 'stonehearth.components.renewable_resource_node.renewable_resource_node_component'
      local d = debug.getinfo(C._place_spawned_items, 'S')
      out.wrapper_n = d.short_src:find('v580_partialharvest', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('ace_renewable_resource_node_component', 1, true) and 1 or 0
      local origin = _ground(_origin(), 26, 22)
      local skep = radiant.entities.create_entity(SKEP, { owner = 'player_1' })
      fx.skep = skep
      radiant.terrain.place_entity(skep, origin, { force_iconic = false })
      local rn = skep:get_component('stonehearth:renewable_resource_node')
      assert(rn, 'no renewable resource node on the skep')
      fx.rn = rn
      rn._aoc_v580_cell = true
      out.has_loot_table = rn._json.resource_loot_table and 1 or 0
      out.resource = tostring(rn._json.resource)
      local input = radiant.entities.create_entity(INPUT, { owner = 'player_1' })
      fx.input = input
      radiant.terrain.place_entity(input, _ground(origin, 3, 0), { force_iconic = false })
      local st = input:get_component('stonehearth:storage')
      assert(st, 'no storage on the input container')
      assert(input:get_component('stonehearth_ace:input'), 'no input component on the container')
      local output = skep:add_component('stonehearth_ace:output')
      output:add_input(input)
      out.has_input = output:has_any_input(true) and 1 or 0
      out.capacity0 = st:get_capacity()
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

-- The mixed attempt: capacity 1, up to six real rolls until the loot roll is non-empty.
function CELL.mixed()
   local ok, r = pcall(function()
      local out = { attempts = 0 }
      local last
      for i = 1, 6 do
         out.attempts = i
         last = _attempt(1)
         -- a mixed outcome delivered exactly one item and attempted more (base refused or loot refused)
         if last.delivered >= 1 and (last.d_partial >= 1 or (last.rep == 0 and last.d_refusal == 0)) then break end
         if last.ok == 0 then break end
      end
      for k, v in pairs(last or {}) do out[k] = v end
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.refused()
   local ok, r = pcall(function() return _attempt(0) end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.full()
   local ok, r = pcall(function() return _attempt(32) end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.cleanup()
   local out = {}
   pcall(function()
      out.items_destroyed = _empty_storage()
      if fx.input then radiant.entities.destroy_entity(fx.input) end
      if fx.skep then radiant.entities.destroy_entity(fx.skep) end
      out.destroyed = 2
   end)
   fx = {}
   out.ok = true; out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v580_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 86ac872a
