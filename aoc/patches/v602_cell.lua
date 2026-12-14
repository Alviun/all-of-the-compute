--[[
   V-602 real carrier on demand (route aoc:drive_v602 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). The LIVE CreateEntity action class (the one the AI instantiates) and the LIVE
   RunToLocation._origin_region object (through the compound factory's _base_action) are driven directly with a
   stub ai: a first request in one contract (exact = both regions set to the origin region, adjacent = neither) is
   thought and stopped so its real transient proxy returns to a pool, then a second request in the other contract is
   thought. The served proxy's REAL destination component tells which contract it was created under (exact = a
   destination region of exactly the zero point). Control leg: the shipped URI-only pool hands the first proxy to
   the second request (same entity, wrong contract) -- the finding's counterexample on the delivered class. Fix leg:
   a different proxy created under the requested contract; a same-mode repeat reuses. Cleanup destroys the proxies
   (a destroyed pooled member is skipped exactly as stock skips invalid ones).
     real_probe{first,second,dx,dz}   two requests, both contracts read back
     real_cleanup                     destroy the cell's proxies, provenance off
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local TRANSIENT = 'stonehearth:object:transient'
local fx = { entities = {} }

local function _module()
   local V = require 'patches.v602_typed_pool'
   assert(type(V) == 'table', 'v602 module missing')
   return V
end

local function _counters(out)
   local V = _module()
   local c = V.counters
   out.v602_module_n = c and 1 or 0
   if c then for k, v in pairs(c) do out['v602_' .. k] = v end end
   local e, a = V._pool_sizes()
   out.pool_exact = e
   out.pool_adjacent = a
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

local function _classes()
   local CE = radiant.mods.require('stonehearth.ai.actions.create_entity_action')
   local F = radiant.mods.require('stonehearth.ai.actions.run_to_location_action')
   assert(type(CE) == 'table' and type(F) == 'table' and type(F._base_action) == 'table', 'live action classes missing')
   local origin = F._base_action._origin_region
   assert(origin ~= nil, 'RunToLocation._origin_region missing')
   return CE, origin
end

local function _ai()
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v602_cell'))
   return { get_log = function() return log end, set_think_output = function(self, o) self.out = o end }
end

local function _options(mode, origin)
   if mode == 'exact' then
      return { cached = true, debug_text = 'v602 cell exact', destination_region = origin, adjacent_region = origin }
   end
   return { cached = true, debug_text = 'v602 cell adjacent' }
end

-- The contract the served proxy carries in the world: exact = a destination region of exactly the zero point.
local function _describe(e)
   local d = { valid_n = (e and e:is_valid()) and 1 or 0, has_dest_n = 0, region_area = -1, adjacent_area = -1, exact_n = 0, uri = e and tostring(e:get_uri()) or '' }
   local dest = e and e:get_component('destination')
   if dest then
      d.has_dest_n = 1
      local ok = pcall(function()
         local region = dest:get_region() and dest:get_region():get()
         local adjacent = dest:get_adjacent() and dest:get_adjacent():get()
         d.region_area = region and region:get_area() or -1
         d.adjacent_area = adjacent and adjacent:get_area() or -1
         d.exact_n = (region and region:get_area() == 1 and region:contains(Point3.zero)) and 1 or 0
      end)
      if not ok then d.read_err = 1 end
   end
   return d
end

function CELL.real_probe(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local first = tostring(arg and arg.first or 'exact')
      local second = tostring(arg and arg.second or 'adjacent')
      assert((first == 'exact' or first == 'adjacent') and (second == 'exact' or second == 'adjacent'), 'modes must be exact|adjacent')
      local V = _module()
      local CE, origin = _classes()
      out.wrapped_n = rawget(CE, '_aoc_v602') and 1 or 0
      local o = _origin()
      local loc
      pcall(function() loc = radiant.terrain.get_point_on_terrain(Point3(o.x + (tonumber(arg and arg.dx) or 10), 0, o.z + (tonumber(arg and arg.dz) or 10))) end)
      assert(loc, 'no terrain point')
      V._cell_active = true
      local A, aiA = CE(), _ai()
      A:start_thinking(aiA, nil, { uri = TRANSIENT, options = _options(first, origin), rotation = 0, location = loc })
      local e1 = aiA.out and aiA.out.entity
      assert(e1 and e1:is_valid(), 'first request produced no proxy')
      fx.entities[#fx.entities + 1] = e1
      out.first = first
      out.first_id = e1:get_id()
      out.first_desc = _describe(e1)
      A:stop_thinking()                       -- back to a pool (typed under the fix, URI-only in stock)
      local B, aiB = CE(), _ai()
      B:start_thinking(aiB, nil, { uri = TRANSIENT, options = _options(second, origin), rotation = 0, location = loc })
      local e2 = aiB.out and aiB.out.entity
      assert(e2 and e2:is_valid(), 'second request produced no proxy')
      if e2 ~= e1 then fx.entities[#fx.entities + 1] = e2 end
      out.second = second
      out.second_id = e2:get_id()
      out.second_desc = _describe(e2)
      out.same_entity_n = (e2 == e1) and 1 or 0
      out.second_contract_ok_n = ((second == 'exact') == (out.second_desc.exact_n == 1)) and 1 or 0
      out.first_contract_ok_n = ((first == 'exact') == (out.first_desc.exact_n == 1)) and 1 or 0
      B:stop_thinking()
      V._cell_active = false
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_cleanup()
   local out = { ok_n = 0, destroyed = 0, left_pooled = 0, consumed = 0 }
   pcall(function()
      -- The probes' stop_thinking returned the proxies to the game's proxy cache (shipped _entity_cache / the fix's
      -- typed pools); real CreateEntity instances take them from there and hold them. Destroying them here made
      -- those holders' _destroy_proxy_entity call get_id() on an invalid entity (batch214: 3/5 error blocks plus
      -- native AI CHECK cascades on unit restock). Pooled proxies belong to the game: leave them, only count.
      for _, e in ipairs(fx.entities) do
         if e:is_valid() then out.left_pooled = out.left_pooled + 1 else out.consumed = out.consumed + 1 end
      end
      local okm, V = pcall(_module)
      if okm and V then V._cell_active = false end
      _counters(out)
   end)
   fx = { entities = {} }
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v602_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8f5f958a
