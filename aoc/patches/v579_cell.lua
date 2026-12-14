--[[
   V-579 host cell on demand (route aoc:drive_v579 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). A disposable medium boulder (real
   stonehearth:boulder:medium_1: resource node, durability 6) gets a real stonehearth_ace:output
   component with one real input container (auto_craft output storage: storage +
   stonehearth_ace:input) as its input; the real spawn_resource runs on the automatic no-spill path
   (harvester nil, spill false) exactly as auto_request_harvest :96 invokes it.
     refused  input capacity 0: total refusal -- fix: nil and the durability untouched; shipped: nil
              and the durability consumed anyway (the defect)
     success  input capacity 32: delivered -- fix: an explicit truthy result and one durability
              consumed; shipped: nil (the automatic caller never sees success) and one consumed
   result   counters and the boulder's durability; cleanup destroys items, container and boulder.
   Provenance: the node component carries _aoc_v579_cell.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local NODE = 'stonehearth:boulder:medium_1'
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
   local V = require 'patches.v579_autoharvest'
   local c = V.counters
   local before = { refusals = c.total_refusals, full = c.full, partial = c.partial, zero = c.zero_roll, delegated = c.delegated_manual, settled = c.settled + c.cell_settled }
   local dur0 = fx.rn._sv.durability
   local loc = radiant.entities.get_world_grid_location(fx.node)
   local ok, res = pcall(function() return fx.rn:spawn_resource(nil, loc, 'player_1', false) end)
   local delivered = st:get_num_items()
   return {
      ok = ok and 1 or 0, err = ok and '' or tostring(res),
      result = (ok and res ~= nil) and 1 or 0, result_kind = ok and type(res) or '',
      delivered = delivered, durability_before = dur0, durability_after = fx.rn._sv.durability,
      node_valid = fx.node:is_valid() and 1 or 0,
      d_refusal = c.total_refusals - before.refusals, d_full = c.full - before.full, d_partial = c.partial - before.partial,
      d_zero = c.zero_roll - before.zero, d_delegated = c.delegated_manual - before.delegated, d_settled = (c.settled + c.cell_settled) - before.settled,
      last = V._last and (tostring(V._last.status) .. ':' .. tostring(V._last.requested) .. '/' .. tostring(V._last.delivered)) or '',
   }
end

function CELL.probe()
   local V = require 'patches.v579_autoharvest'
   local ok, r = pcall(function()
      local out = {}
      local C = require 'stonehearth.components.resource_node.resource_node_component'
      local d = debug.getinfo(C.spawn_resource, 'S')
      out.wrapper_n = d.short_src:find('v579_autoharvest', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('ace_resource_node_component', 1, true) and 1 or 0
      local origin = _ground(_origin(), 30, 22)
      local node = radiant.entities.create_entity(NODE, { owner = 'player_1' })
      fx.node = node
      radiant.terrain.place_entity(node, origin)
      local rn = node:get_component('stonehearth:resource_node')
      assert(rn, 'no resource node on the boulder')
      fx.rn = rn
      rn._aoc_v579_cell = true
      local json = radiant.entities.get_json(rn) or {}
      out.resource = tostring(json.resource)
      out.durability = rn._sv.durability
      out.has_loot_table = json.resource_loot_table and 1 or 0
      local input = radiant.entities.create_entity(INPUT, { owner = 'player_1' })
      fx.input = input
      radiant.terrain.place_entity(input, _ground(origin, 3, 0), { force_iconic = false })
      assert(input:get_component('stonehearth:storage'), 'no storage on the input container')
      assert(input:get_component('stonehearth_ace:input'), 'no input component on the container')
      local output = node:add_component('stonehearth_ace:output')
      output:add_input(input)
      out.has_input = output:has_any_input(true) and 1 or 0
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

function CELL.success()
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
      if fx.node and fx.node:is_valid() then radiant.entities.destroy_entity(fx.node) end
      out.destroyed = 2
   end)
   fx = {}
   out.ok = true; out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v579_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cba1e4c7
