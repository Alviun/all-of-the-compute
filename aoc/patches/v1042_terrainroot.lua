--[[
   V-1042 The two terrain helpers find the root's key with a key test instead of a walk over the whole entity map
   (gate v1042_fix, default on; kill switch mods.aoc.v1042_fix=false; server and client; on the server MP runs the
   original via lib.mp_gate).

   radiant.terrain.cube_intersects_terrain and region_intersects_terrain (radiant/modules/terrain.lua 246-254 and
   256-264) ask the engine for the entities in a cube or a region and then walk every entry only to learn whether the
   root entity is among them. For a plain table without a metatable the answer is rawget(map, root id) ~= nil (a false
   value still counts as present, as pairs yields it); any other map form keeps the original loop on the same returned
   object, so the native query still runs exactly once (CR-346, tools/tests/underlag/v1042_terrainroot.test.lua).
   One bounded receipt per VM the first time the key test answers.
]]

local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1042'))
local _installed = {}
local _c = { key_tests = 0, walks = 0, mp = 0 }
V.counters = _c
V._cell_active = false
V.orig = {}
V.PINS = {
   cube_intersects_terrain = { 'radiant/modules/terrain.lua', 246, 254, '6a34ec1d:530' },
   region_intersects_terrain = { 'radiant/modules/terrain.lua', 256, 264, 'b9390e13:534' },
}
local _delivered = false
local function _receipt()
   if _delivered or V._cell_active then return end
   _delivered = true
   pcall(function() log:always('V1042 DELIVERED #1 a terrain test read the root\'s key instead of walking the entity map') end)
end

-- gate(): true when the original has to run (the multiplayer latch on the server; never on the client)
function V._cube(orig, gate)
   return function(cube, nav_grid_index)
      if gate() then
         _c.mp = _c.mp + 1
         return orig(cube, nav_grid_index)
      end
      local entities = _physics:get_entities_in_cube(cube, nav_grid_index or 0)
      if type(entities) == 'table' and getmetatable(entities) == nil then
         _c.key_tests = _c.key_tests + 1
         _receipt()
         return rawget(entities, radiant._root_entity_id) ~= nil   -- V-1042: a key test, not a walk
      end
      _c.walks = _c.walks + 1
      for id, _ in pairs(entities) do
         if id == radiant._root_entity_id then
            return true
         end
      end
      return false
   end
end

function V._region(orig, gate)
   return function(region, nav_grid_index)
      if gate() then
         _c.mp = _c.mp + 1
         return orig(region, nav_grid_index)
      end
      local entities = _physics:get_entities_in_region(region, nav_grid_index or 0)
      if type(entities) == 'table' and getmetatable(entities) == nil then
         _c.key_tests = _c.key_tests + 1
         _receipt()
         return rawget(entities, radiant._root_entity_id) ~= nil   -- V-1042: a key test, not a walk
      end
      _c.walks = _c.walks + 1
      for id, _ in pairs(entities) do
         if id == radiant._root_entity_id then
            return true
         end
      end
      return false
   end
end

function V.install(ctx)
   if _installed[ctx] or (ctx ~= 'server' and ctx ~= 'client') then return end
   _installed[ctx] = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1042_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1042_fix', true) == false then
      log:always('PATCH v1042_fix SKIPPED (kill switch mods.aoc.v1042_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local T = rawget(radiant, 'terrain')
      assert(type(T) == 'table', 'radiant.terrain missing')
      local cube, region = rawget(T, 'cube_intersects_terrain'), rawget(T, 'region_intersects_terrain')
      local a, wa = TIG._matches(cube, V.PINS.cube_intersects_terrain)
      assert(a, 'cube_intersects_terrain is not the pinned body: ' .. tostring(wa))
      local b, wb = TIG._matches(region, V.PINS.region_intersects_terrain)
      assert(b, 'region_intersects_terrain is not the pinned body: ' .. tostring(wb))
      local gate = function() return false end
      if ctx == 'server' then
         local MPGate = require('lib.mp_gate')
         gate = function() return MPGate.latched() end
      end
      V.orig.cube, V.orig.region = cube, region
      T.cube_intersects_terrain = V._cube(cube, gate)
      T.region_intersects_terrain = V._region(region, gate)
   end)
   if ok then
      log:always('PATCH v1042_fix INSTALLED (%s: the two terrain helpers test the root\'s key instead of walking the entity map)', ctx)
   else
      log:always('PATCH v1042_fix SKIPPED err=%s', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1042', _c) end)
end

-- tests only
function V._reset()
   _installed = {}
   V.orig = {}
   _delivered = false
   for k in pairs(_c) do _c[k] = 0 end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 17a2c5f2
