--[[
   V-1417 a young wild turkey grows up (v1417_fix, default on; kill switch mods.aoc.v1417_fix=false; server;
   lib.mp_gate first; ACE only). Alviun 2026-12-12: «du kan göra 1322 och 1417 lösta».

   ACE 0.9.6.22 added wild turkey nests (scenarios/static/turkey_nest/turkey_nest.json:26-27 places
   stonehearth_ace:turkey:wild:young). The young's JSON (entities/critters/turkey/turkey_wild_young.json) carries
   stonehearth:evolve_data (next stage stonehearth_ace:turkey:wild, 8d+4d) but no stonehearth:evolve component, so
   nothing ever times its growth and it stays young for good. ACE's other wild young (deer_young, moomoo_wild_young,
   duck_young) declare the component; the turkey's is an omission.

   Fix: a wrapper on the pinned TrivialDeathComponent:activate (stonehearth/components/incapacitation/
   trivial_death_component.lua:3-5), which every young wild turkey runs when it is created and when a save is loaded
   (the critter mixin gives it the component). After the body, an entity of exactly that uri without
   stonehearth:evolve but with its evolve_data gets the component; ACE's own AceEvolveComponent then reads the data
   and sets its persistent timer, and evolves it through its own transform as it does a deer. A young that has the
   component (a later ACE, or one this fix gave it before a save) is left alone. Every other entity: the body only.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1417'))

local _installed = false
local _c = { added = 0, had = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.URIS = { ['stonehearth_ace:turkey:wild:young'] = true }
V.PIN = { 'stonehearth/components/incapacitation/trivial_death_component.lua', 3, 5, 'a92ca045:321' }
V.CLASS = 'stonehearth.components.incapacitation.trivial_death_component'

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   evolve_data = function(entity) return radiant.entities.get_entity_data(entity, 'stonehearth:evolve_data') end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

-- true when the entity got its evolve component here
function V.give(entity)
   if not V.URIS[entity:get_uri()] then return false end
   if entity:get_component('stonehearth:evolve') then
      _c.had = _c.had + 1
      return false
   end
   local data = V._deps.evolve_data(entity)
   if type(data) ~= 'table' or type(data.next_stage) ~= 'string' then return false end
   entity:add_component('stonehearth:evolve')
   _c.added = _c.added + 1
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1417 DELIVERED #1 a young wild turkey got the growth its data names (%s)', tostring(data.next_stage)) end)
   end
   return true
end

function V.wrap_activate(orig)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      orig(self, ...)
      local ok = pcall(V.give, self._entity)
      if not ok then _c.faults = _c.faults + 1 end
   end
end

function V._install(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1417') == nil, 'TrivialDeathComponent missing or already patched')
   local ok, why = _pinned(rawget(C, 'activate'), V.PIN)
   assert(ok, 'activate is not the pinned body: ' .. tostring(why))
   rawset(C, '_aoc_v1417', true)
   C.activate = V.wrap_activate(rawget(C, 'activate'))
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1417_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1417_fix', true) == false then
      log:always('PATCH v1417_fix SKIPPED (kill switch mods.aoc.v1417_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1417_fix SKIPPED (ACE not present)')   -- the wild turkey is ACE's
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS)) end)
   if not ok then
      log:always('PATCH v1417_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1417', _c) end)
   log:always('PATCH v1417_fix INSTALLED (a young wild turkey without its evolve component gets it when it is created or loaded and grows up as its data says)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a9d165d8
