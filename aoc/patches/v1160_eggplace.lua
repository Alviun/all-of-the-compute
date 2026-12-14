--[[
   V-1160 (gate v1160_fix, default on; kill switch mods.aoc.v1160_fix=false; server; MP runs ACE's own body).
   ACE's Firstbloom EggHunt:_create_egg (egg_hunt_encounter.lua:101-164) creates an egg and then picks its place in
   one of three ways. Two of them start from a location that can be missing: a random citizen who is not in the world
   (:114-118) and the town's landing location (:126-127). `adjusted_location = location and find_placement_point(...)`
   is then nil. ACE 0.9.6.21b handed that nil to radiant.terrain.find_closest_standable_point_to and the hunt's start
   ended in an engine error; since 0.9.6.22 the body skips the try (:140) and loops. What is left: the egg created
   for the skipped try is neither placed nor destroyed. The next pass overwrites the only reference to it, so every
   such try leaves one entity outside the world for the rest of the game.

   Fix: a pass-through on _create_egg, outermost (installed after V-842, whose wrapper it also covers). While the body
   runs, radiant.entities.create_entity is the game's own function behind one check, for the egg URIs of this call
   only: when the body asks for its next egg and the egg of the try before is still valid and not in the world, that
   egg is destroyed first. An egg the body placed, destroyed itself (water, spacing) or returned is never touched, nor
   is any entity of another URI. Errors of the body pass on untouched and create_entity is put back before the
   wrapper returns, whatever happened.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1160'))
local _installed = false
local _c = { eggs = 0, no_place = 0, placed_after = 0, given_up = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local MODULE = 'stonehearth_ace.services.server.game_master.controllers.encounters.firstbloom.egg_hunt_encounter'
local SRC = 'egg_hunt_encounter.lua'
-- ACE 0.9.6.22 egg_hunt_encounter.lua: span and string.dump body hash of _create_egg (as V-842 pins it)
local PIN = { 101, 164, '0032700e:3723' }

-- the URIs the body can create an egg from (:108, :121-123, :130-132)
local function _egg_uris(uri, hidden_uris)
   local set = {}
   if type(uri) == 'string' then set[uri] = true end
   if type(hidden_uris) == 'table' then
      for _, key in ipairs({ 'town', 'wild' }) do
         local list = hidden_uris[key]
         if type(list) == 'table' then
            for _, u in pairs(list) do
               if type(u) == 'string' then set[u] = true end
            end
         end
      end
   end
   return set
end

local function _left_without_place(egg)
   return egg ~= nil and egg.is_valid ~= nil and egg:is_valid() and radiant.entities.get_world_grid_location(egg) == nil
end

-- the game's function behind the check; state.missed counts the eggs removed
function V._track(real, uris, state)
   return function(ref, ...)
      if not uris[ref] then
         return real(ref, ...)
      end
      local before = state.egg
      state.egg = nil
      if _left_without_place(before) then
         pcall(radiant.entities.destroy_entity, before)
         state.missed = state.missed + 1
      end
      local egg = real(ref, ...)
      state.egg = egg
      return egg
   end
end

function V._wrap(prev)
   return function(self, uri, hidden_uris)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return prev(self, uri, hidden_uris)
      end
      _c.eggs = _c.eggs + 1
      local entities = radiant.entities
      local real = entities.create_entity
      local state = { egg = nil, missed = 0 }
      local tracked = V._track(real, _egg_uris(uri, hidden_uris), state)
      entities.create_entity = tracked
      local ok, res = pcall(prev, self, uri, hidden_uris)
      if entities.create_entity == tracked then
         entities.create_entity = real
      end
      if state.missed > 0 then
         _c.no_place = _c.no_place + state.missed
         if ok then
            _c.placed_after = _c.placed_after + 1
         end
         if _c.delivered == 0 and not V._cell_active then
            _c.delivered = 1
            pcall(function()
               log:always('V1160 DELIVERED #1 a Firstbloom egg whose place could not be found was removed before the event picked a new spot')
            end)
         end
      end
      if not ok then
         error(res, 0)
      end
      return res
   end
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

local function _install()
   local C = radiant.mods.require(MODULE)
   assert(type(C) == 'table', 'EggHunt missing')
   assert(rawget(C, '_aoc_v1160') == nil, 'already patched')
   local prev = rawget(C, '_create_egg')
   assert(type(prev) == 'function', '_create_egg missing')
   if rawget(C, '_aoc_v842') ~= true then
      -- V-842 is off or skipped: the function is ACE's own body and must be the pinned one
      local d = debug.getinfo(prev, 'S')
      assert(_basename(d.short_src) == SRC and d.linedefined == PIN[1] and d.lastlinedefined == PIN[2],
         '_create_egg drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
      local h, why = require('patches.v630_legacylist').body_hash(prev)
      assert(h == PIN[3], '_create_egg body differs: read ' .. tostring(h or why) .. ' pinned ' .. PIN[3])
   end
   local E = radiant.entities
   assert(type(E) == 'table' and type(E.create_entity) == 'function' and type(E.destroy_entity) == 'function'
      and type(E.get_world_grid_location) == 'function', 'radiant.entities create/destroy/get_world_grid_location missing')
   rawset(C, '_aoc_v1160', true)
   rawset(C, '_create_egg', V._wrap(prev))
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1160_fix', true) == false then
      log:always('PATCH v1160_fix SKIPPED (kill switch mods.aoc.v1160_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v1160_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1160', _c) end)
   log:always('PATCH v1160_fix INSTALLED (a Firstbloom egg whose place cannot be found is removed when the event picks a new spot; MP keeps ACE\'s own)')
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file acf3ad63
