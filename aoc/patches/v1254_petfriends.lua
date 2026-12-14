--[[
   V-1254 (gate v1254_fix, default on; kill switch mods.aoc.v1254_fix=false; server). pet_lib.get_friends_nearby
   (stonehearth/ai/lib/pet_lib.lua:4-54) runs each time a bored pet thinks about visiting a friend. For every citizen
   of every friendly player it asks is_entity_suspended (a buff lookup) and, when told to, the conversation
   component, and only then reads the citizen's position and tests the distance. The whole chain was 0.58 % of the
   server thread's work on the 105-citizen town (2026-11-20).

   Here the distance is tested first and the two lookups only for citizens inside the range. All of them read
   without changing anything, a citizen outside the range is never listed, and the list is filled in the same
   iteration order, so the list, the count and the random choice made from it are the same. A citizen without a mob
   component goes through stock's own order (stock would add the component). MP runs stock.
   One bounded `V1254 DELIVERED #1` outside a cell.

   V-1334 (kill switch v1334_fix, default on; row v1334_petfriends): both distance tests use the engine's
   distance_to_squared when the pet's and the citizen's positions are one class verified by
   patches/v1334_merchant.lua's distance_forms() (the same value without the temporary difference point); any other
   pair keeps the subtraction. One bounded `V1334 DELIVERED #1 pet friends` outside a cell.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1254'))
local _installed = false
local _on = false
local _c = { calls = 0, citizens = 0, out_of_range = 0, listed = 0, stock_order = 0, delivered = 0, v1334_points = 0, v1334_delivered = 0 }
local _forms = nil   -- V-1334: { [point metatable] = distance_to_squared } while v1334_fix is on
V.counters = _c
V._cell_active = false

local function _guard(fn, file, from, to, name)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true) and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src) .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

-- V-1334: the squared distance through the engine for two values of one verified class, else the subtraction
local function _dist2(a, b)
   local mt = _forms and getmetatable(a)
   local f = mt and _forms[mt]
   if f and rawequal(getmetatable(b), mt) then
      _c.v1334_points = _c.v1334_points + 1
      return f(a, b)
   end
   return (a - b):length_squared()
end

-- stock's body for one citizen (pet_lib.lua:20-46), used when the citizen has no mob component yet
local function _stock_one(citizen, id, pet_id, pet_location, range_squared, check_if_busy, is_entity_suspended)
   if not is_entity_suspended(citizen) then
      if citizen:is_valid() and id ~= pet_id then
         local pass = true
         if check_if_busy then
            local conversation_component = citizen:get_component('stonehearth:conversation')
            pass = conversation_component and conversation_component:is_available()
         end
         local citizen_location = citizen:add_component('mob'):get_world_location()
         if not citizen_location then
            pass = false
         end
         if pass then
            local distance_squared = _dist2(pet_location, citizen_location)
            if distance_squared > range_squared then
               pass = false
            end
         end
         return pass and true or false
      end
   end
   return false
end

local function _friends_nearby(pet, range, check_if_busy)
   local pet_location = pet:add_component('mob'):get_world_location()
   if not pet_location then
      return {}, 0
   end

   local friends = {}
   local num_friends = 0
   local range_squared = range * range
   local player_id = radiant.entities.get_player_id(pet)
   local pet_id = pet:get_id()
   local is_entity_suspended = radiant.entities.is_entity_suspended
   local seen, far = 0, 0
   -- V-1334: the pet's class and its distance_to_squared, once per call
   local pmt = _forms and getmetatable(pet_location)
   local dist = pmt and _forms[pmt]
   local saved = 0

   local friendly_players = stonehearth.player:get_friendly_players(player_id)
   for friendly_id, _ in pairs(friendly_players) do
      local pop = stonehearth.population:get_population(friendly_id)
      local citizens = pop:get_citizens()
      for id, citizen in citizens:each() do
         seen = seen + 1
         local pass = false
         local mob = citizen:is_valid() and citizen:get_component('mob')
         if mob then
            if id ~= pet_id then
               local citizen_location = mob:get_world_location()
               if citizen_location then
                  local d2
                  if dist and rawequal(getmetatable(citizen_location), pmt) then
                     d2 = dist(pet_location, citizen_location)
                     saved = saved + 1
                  else
                     d2 = (pet_location - citizen_location):length_squared()
                  end
                  if d2 > range_squared then
                     far = far + 1      -- outside the range: stock's lookups would have changed nothing
                  elseif not is_entity_suspended(citizen) then
                     pass = true
                     if check_if_busy then
                        local conversation_component = citizen:get_component('stonehearth:conversation')
                        pass = conversation_component and conversation_component:is_available()
                     end
                  end
               end
            end
         else
            _c.stock_order = _c.stock_order + 1
            pass = _stock_one(citizen, id, pet_id, pet_location, range_squared, check_if_busy, is_entity_suspended)
         end
         if pass then
            table.insert(friends, citizen)
            num_friends = num_friends + 1
         end
      end
   end
   _c.citizens = _c.citizens + seen
   _c.out_of_range = _c.out_of_range + far
   _c.listed = _c.listed + num_friends
   if saved > 0 then
      _c.v1334_points = _c.v1334_points + saved
      if _c.v1334_delivered == 0 and not V._cell_active then
         _c.v1334_delivered = 1
         pcall(function() log:always('V1334 DELIVERED #1 pet friends: a pet compared %d citizen distances squared without difference points', saved) end)
      end
   end
   if far > 0 and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1254 DELIVERED #1 a pet looked for friends: %d of %d citizens were outside its range and took no suspension lookup', far, seen)
   end
   return friends, num_friends
end
V._friends_nearby = _friends_nearby

function V.set(on) _on = on == true end
function V.is_on() return _on end

function V.state()
   return { on = _on and 1 or 0, calls = _c.calls, citizens = _c.citizens, out_of_range = _c.out_of_range,
            listed = _c.listed, stock_order = _c.stock_order, delivered = _c.delivered,
            v1334 = _forms and 1 or 0, v1334_points = _c.v1334_points, v1334_delivered = _c.v1334_delivered }
end

function V._reset()
   _installed, _on, _forms = false, false, nil
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1254_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1254_fix', true) == false then
      log:always('PATCH v1254_fix SKIPPED (kill switch mods.aoc.v1254_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local L = radiant.mods.require('stonehearth.ai.lib.pet_lib')
      assert(type(L) == 'table', 'pet_lib missing')
      assert(rawget(L, '_aoc_v1254') == nil, 'already installed')
      _guard(L.get_friends_nearby, 'pet_lib', 4, 54, 'get_friends_nearby')
      local stock = L.get_friends_nearby
      L._aoc_v1254 = stock
      L.get_friends_nearby = function(pet, range, check_if_busy)
         if MPGate.latched() or not _on then
            return stock(pet, range, check_if_busy)
         end
         _c.calls = _c.calls + 1
         return _friends_nearby(pet, range, check_if_busy)
      end
   end)
   if not ok then
      log:always('PATCH v1254_fix SKIPPED err=%s', tostring(err))
      return
   end
   _on = true
   pcall(function() require('lib.perf_counters').register('v1254', _c) end)
   log:always('PATCH v1254_fix INSTALLED (a pet looking for friends tests the distance before the suspension lookup; MP runs stock)')
   V._install_v1334()
end

-- V-1334 inside V-1254's body: read at install, after V-1254 installed
function V._install_v1334()
   _forms = nil
   if radiant.util.get_config('v1334_fix', true) == false then
      log:always('PATCH v1334_petfriends SKIPPED (kill switch mods.aoc.v1334_fix=false)')
      return
   end
   local ok, forms, why = pcall(function() return require('patches.v1334_merchant').distance_forms() end)
   if ok and forms then
      _forms = forms
      log:always('PATCH v1334_petfriends INSTALLED (a pet looking for friends compares distances squared by the engine, no difference point)')
   else
      log:always('PATCH v1334_petfriends SKIPPED err=%s', tostring(ok and why or forms))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0ed6e0f0
