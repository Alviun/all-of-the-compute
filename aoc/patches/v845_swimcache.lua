--[[
   V-845 (gate v845_fix, default on, kill switch mods.aoc.v845_fix=false; SP-only via lib.mp_gate). The swimming check
   cost 1.2 % of Ottoman's server thread after R-168's chunk gate: every step inside a chunk that holds water runs
   SwimmingService:_is_swimming (swimming_service.lua:127-161), a native get_entities_in_cube over every entity in the
   mob's column cube and a scan for a water component.

   Fix: V-168's gate (v168_gate.lua) hands its not-skipped calls to this query. The water components the stock cube query
   finds are cached per cube (mob height, x, z, y); the swimming answer is computed live from them exactly as stock does
   (water_level > location.y + height * 0.5), so a level that rises or falls without a region change is seen at once. The
   whole cache is dropped whenever V-168's generation moves: any traced water region or transform change, a water body
   attached (activate, set_region) or detached (destroy). A cache miss runs the same cube query as stock. Stock runs when
   V-168 is not trusted, in MP, for a mob shape other than stock's unit column, and after any fault.
   Bounded: at most MAX_CELLS cached cubes, then the cache starts over. v845_shadow (diagnostic, default off) also asks
   stock for every cached answer and counts any difference.
]]

local MPGate = require 'lib.mp_gate'

local V845 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v845'))
local _installed = false
local _c = { hits = 0, misses = 0, clears = 0, stock = 0, faults = 0, mp = 0, delivered = 0, shadow = 0, mismatch = 0 }
V845.counters = _c
V845.MAX_CELLS = 30000

local _cache, _cells, _gen = {}, 0, nil

V845._deps = {
   cubes = function(cube) return radiant.terrain.get_entities_in_cube(cube) end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
}

local function _clear(gen)
   _cache, _cells, _gen = {}, 0, gen
   _c.clears = _c.clears + 1
end
V845._clear = _clear

-- the water components the stock query finds for this cube (swimming_service.lua:144-158), in its iteration order
local function _waters(cube)
   local list = {}
   for _, e in pairs(V845._deps.cubes(cube)) do
      local wc = e:get_component('stonehearth:water')
      if wc then list[#list + 1] = wc end
   end
   return list
end

-- returns the answer, or nil when stock must answer. loc, shape, mn, mx: what V-168's probe read for a unit column in this
-- same call (it has checked the entity and the column's x and z), or nil
local function _cached(self, entity, location, gate, loc, shape, mn, mx)
   if mx then
      if mn.y ~= 0 then return nil end
   else
      if not entity or not entity:is_valid() then return nil end
      loc = location or V845._deps.location(entity)
      if not loc then return nil end
      shape = self._cached_mob_shapes and self._cached_mob_shapes[entity:get_id()]
      if not shape then return nil end
      mn, mx = shape.min, shape.max
      -- stock's shape is Cube3(Point3.zero), a unit column, with max.y raised to the mob height (swimming_service.lua:91-101)
      if mn.x ~= 0 or mn.y ~= 0 or mn.z ~= 0 or mx.x ~= 1 or mx.z ~= 1 then return nil end
   end
   local gen = gate.generation
   if gen ~= _gen then _clear(gen) end
   local h = mx.y
   local by_h = _cache[h]
   if not by_h then by_h = {}; _cache[h] = by_h end
   local by_x = by_h[loc.x]
   if not by_x then by_x = {}; by_h[loc.x] = by_x end
   local by_z = by_x[loc.z]
   if not by_z then by_z = {}; by_x[loc.z] = by_z end
   local list = by_z[loc.y]
   if list then
      _c.hits = _c.hits + 1
   else
      _c.misses = _c.misses + 1
      list = _waters(shape:translated(loc))
      by_z[loc.y] = list
      _cells = _cells + 1
      if _cells > V845.MAX_CELLS then _clear(gen) end
   end
   local swim_level = loc.y + h * 0.5
   for i = 1, #list do
      if list[i]:get_water_level() > swim_level then return true end
   end
   return false
end

function V845._make_query(gate)
   return function(self, entity, location, stock, loc, shape, mn, mx)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return stock(self, entity, location)
      end
      if not gate._is_trusted() then
         _c.stock = _c.stock + 1
         return stock(self, entity, location)
      end
      local ok, r = pcall(_cached, self, entity, location, gate, loc, shape, mn, mx)
      if not ok then
         _c.faults = _c.faults + 1
         _clear(nil)
         return stock(self, entity, location)
      end
      if r == nil then
         _c.stock = _c.stock + 1
         return stock(self, entity, location)
      end
      if V845.shadow then
         -- diagnostic parity: the stock answer for the same call, compared, never returned
         _c.shadow = _c.shadow + 1
         if stock(self, entity, location) ~= r then _c.mismatch = _c.mismatch + 1 end
      end
      if _c.delivered == 0 and _c.hits > 0 then
         _c.delivered = 1
         pcall(function() log:always('V845 DELIVERED #1 a swimming check was answered from the cached water of its cell') end)
      end
      return r
   end
end

function V845.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v845_fix', true) == false then
      log:always('PATCH v845_fix SKIPPED (kill switch mods.aoc.v845_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local gate = require 'patches.v168_gate'
      assert(type(gate.set_query) == 'function' and type(gate._is_trusted) == 'function', 'V-168 gate has no query seam')
      assert(gate.generation ~= nil, 'V-168 gate keeps no generation')
      assert(gate.is_active and gate.is_active(), 'V-168 gate is not installed')
      gate.set_query(V845._make_query(gate))
   end)
   if not ok then
      log:always('PATCH v845_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v845', _c) end)
   log:always('PATCH v845_fix INSTALLED (swimming checks reuse the water components their cell held at the last V-168 generation; levels read live; MP keeps stock)')
   -- v845_shadow (diagnostic, default off): every cached answer is also asked of stock and compared; one row a minute
   V845.shadow = radiant.util.get_config('v845_shadow', false) == true
   if V845.shadow then
      radiant.set_realtime_interval('aoc v845 shadow', 60000, function()
         pcall(function()
            log:always('V845SHADOW hits=%d misses=%d clears=%d stock=%d faults=%d shadow=%d mismatch=%d', _c.hits, _c.misses,
               _c.clears, _c.stock, _c.faults, _c.shadow, _c.mismatch)
         end)
      end)
   end
end

return V845
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8574f7db
