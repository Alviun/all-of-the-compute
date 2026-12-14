--[[
   V-1227 World generation's unplaced flora (gates v1227_fix and v1227_sweep, both default on; kill switches
   mods.aoc.v1227_fix=false / mods.aoc.v1227_sweep=false; server; MP runs stock via lib.mp_gate).

   Landscaper:place_flora (landscaper.lua:722-739) creates every tree, bush, plant and boulder, gives it a random
   facing and places it only when radiant.terrain.is_standable(entity, location) is true; otherwise the entity is
   neither placed nor destroyed and stays in the object store, and so in every save, for the town's whole life
   (Sumter save: 48 small oaks among 8 681 entities, CR-483).

   fix    a wrapper on the pinned place_flora: while it runs, the entities is_standable turns down are noted (only the
          entity passed to it, so entities made inside create_entity are never touched); after the call each noted
          entity that is still valid, unparented and unowned is destroyed. Every call, rng draw and placement happens
          as before, so the generated world is the same.
   sweep  once per load, after the game has loaded: entities with a resource node (stonehearth:resource_node or
          stonehearth:renewable_resource_node), no parent, no owner, no entity forms and no AI are the leftovers of
          earlier world generations and are destroyed.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1227'))

local CLASS = 'stonehearth.services.server.world_generation.landscaper'
V.PIN = { 'stonehearth/services/server/world_generation/landscaper.lua', 722, 739, 'ba22c55e:1272' }

local _installed, _wrapped, _sweep_on = false, false, false
local _c = { calls = 0, turned_down = 0, destroyed = 0, kept = 0, mp = 0, swept = 0, sweeps = 0, sweep_faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local function _deliver(what)
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1227 DELIVERED #1 %s', what) end)
   end
end

local function _loose(e)
   if not (e and e:is_valid()) then return false end
   local mob = e:get_component('mob')
   if mob and mob:get_parent() then return false end
   return radiant.entities.get_player_id(e) == ''
end

function V._wrap(orig)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      _c.calls = _c.calls + 1
      local T = radiant.terrain
      local stock = T.is_standable
      local noted = {}
      local probe = function(a, b, ...)
         local r = stock(a, b, ...)
         if not r and a ~= nil and b ~= nil then noted[#noted + 1] = a end   -- the entity form is_standable(entity, location)
         return r
      end
      T.is_standable = probe
      local ok, err = pcall(orig, self, ...)
      if T.is_standable == probe then T.is_standable = stock end
      _c.turned_down = _c.turned_down + #noted
      local n = 0
      for _, e in ipairs(noted) do
         local okl, loose = pcall(_loose, e)
         if okl and loose then
            radiant.entities.destroy_entity(e)
            n = n + 1
         else
            _c.kept = _c.kept + 1
         end
      end
      _c.destroyed = _c.destroyed + n
      if n > 0 then _deliver('world generation destroyed the flora it could not place instead of leaving it in the save') end
      if not ok then error(err, 0) end
   end
end

-- a leftover of an earlier world generation: a resource node out of the world, owned by nobody, without entity forms
-- (a player's moved plant keeps its forms) and without AI (no creature)
function V._leftover(e)
   if not _loose(e) then return false end
   if not (e:get_component('stonehearth:resource_node') or e:get_component('stonehearth:renewable_resource_node')) then return false end
   if e:get_component('stonehearth:entity_forms') or e:get_component('stonehearth:ai') then return false end
   return true
end

function V.sweep()
   if MPGate.latched() then return 0 end
   _c.sweeps = _c.sweeps + 1
   local found = {}
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      if V._leftover(e) then found[#found + 1] = e end
   end
   for _, e in ipairs(found) do
      if not pcall(radiant.entities.destroy_entity, e) then _c.sweep_faults = _c.sweep_faults + 1 end
   end
   _c.swept = _c.swept + #found
   if #found > 0 then
      pcall(function() log:always('V1227 SWEEP removed %d flora entities an earlier world generation left out of the world', #found) end)
      _deliver('the load removed flora an earlier world generation had left out of the world')
   end
   return #found
end

function V._install(L)
   assert(type(L) == 'table', 'Landscaper missing')
   assert(rawget(L, '_aoc_v1227') == nil, 'already patched')
   local ok, why = TIG._matches(rawget(L, 'place_flora'), V.PIN)
   assert(ok, 'place_flora is not the pinned stock body: ' .. tostring(why))
   L._aoc_v1227 = true
   L.place_flora = V._wrap(rawget(L, 'place_flora'))
end

function V.state()
   local out = { installed = _wrapped and 1 or 0, sweep_on = _sweep_on and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1227_fix SKIPPED (patches disabled -- baseline mode)')
      log:always('PATCH v1227_sweep SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1227_fix', true) == false then
      log:always('PATCH v1227_fix SKIPPED (kill switch mods.aoc.v1227_fix=false)')
   else
      local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
      _wrapped = ok
      if ok then
         log:always('PATCH v1227_fix INSTALLED (world generation destroys the flora it could not place; MP runs stock)')
      else
         log:always('PATCH v1227_fix SKIPPED err=%s', tostring(err))
      end
   end
   if radiant.util.get_config('v1227_sweep', true) == false then
      log:always('PATCH v1227_sweep SKIPPED (kill switch mods.aoc.v1227_sweep=false)')
   else
      _sweep_on = true
      radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
         local ok, err = pcall(V.sweep)
         if not ok then
            _c.sweep_faults = _c.sweep_faults + 1
            pcall(function() log:always('V1227 SWEEP fault %s', tostring(err)) end)
         end
      end)
      log:always('PATCH v1227_sweep INSTALLED (once per load: flora an earlier world generation left out of the world is removed)')
   end
   pcall(function() require('lib.perf_counters').register('v1227', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b72e4065
