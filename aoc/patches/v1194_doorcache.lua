--[[
   V-1194 v1194_fix (default on; kill switch mods.aoc.v1194_fix=false): a door's filter cache no longer forgets a
   visitor's answer every time the visitor moves.

   Every door's movement_guard_shape gets a FilterResultCache from stonehearth.ai:create_filter_result_cache, which
   always sets INVALIDATE_ON_MOVE + INVALIDATE_ON_PLAYER_ID_CHANGED (ai_service.lua:650). So the path search re-runs
   the door's Lua filter for a visitor at every step. A door's answer does not depend on where the visitor stands:
   hostility (player ids), size (allow_critters, allow_larger) and, with ACE, whether a pasture animal follows its
   shepherd (ace_door_component.lua:34-57). The events that change those answers already clear the cache: a player id
   change (the cache's own flag), diplomacy (the door's stonehearth:amenity:sync_changed listener clears it), a pasture
   tag put on or taken off (_trigger_equipment_changed -> reconsider_entity, equipment_component.lua:273-277; ACE
   :159, :192). Only shepherded:get_following() changes without one.
   Proposed for ACE by Cyber (2026-11-16) with an engine-side measurement on a 105+ hearthling town: door Lua in A*
   from 15.8 steps per tick to 0.13, about 1.3 ms to 0.02 ms per tick.

   Fix: a wrapper on the door's pinned _get_filter_cache (ACE's, or stock's without ACE). For that call the AI
   service instance answers create_filter_result_cache with a door cache made the service's way (same filter
   function, same reconsider listener, a table with .cache) but flagged INVALIDATE_ON_PLAYER_ID_CHANGED only. The
   door creates its caches once per owner and flags (DOOR_FILTERS), so every later call returns the cache it has.
   A wrapper on ShepherdedAnimalComponent.set_following asks stonehearth.ai:reconsider_entity for the animal after
   the body, so the door's answer for it follows the follow state.
   A loaded save's doors make their caches when they activate, after AOC's install (AOC's rows of the same load come
   "before _pre_activate"); a door cache made before an install would keep the stock flags.
   v1194_count (default off; cells): door filter calls are counted (counters.filter_calls); with v1194_fix=false it
   installs only that count, the caches keeping the stock flags, so a control leg counts the same thing.
]]

local MPGate = require 'lib.mp_gate'

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1194'))

local _installed = false
local _fix, _count = false, false
-- a door cache without the move flag was made in this session: such a cache keeps its entries until a door retires it,
-- so the follow reconsider stays on for it after a multiplayer latch or a switch-off (G-1332)
local _nomove = false
local _c = { door_calls = 0, caches = 0, caches_stock_flags = 0, filter_calls = 0, follow_reconsidered = 0, faults = 0, delivered = 0 }
G.counters = _c
G._cell_active = false

G.PIN_DOOR_ACE = { 'stonehearth_ace/monkey_patches/ace_door_component.lua', 98, 105, 'eac963e2:482' }
G.PIN_DOOR_STOCK = { 'stonehearth/components/door/door_component.lua', 133, 140, 'c0a5be59:482' }
G.PIN_FOLLOW_ACE = { 'stonehearth_ace/monkey_patches/ace_shepherded_animal_component.lua', 5, 17, 'f6493b5c:416' }
G.PIN_FOLLOW_STOCK = { 'stonehearth/components/shepherd_pasture/shepherded_animal_component.lua', 172, 179, '42ccff75:458' }

G._deps = {
   doors = function()
      local bounds = radiant.terrain.get_terrain_component():get_bounds()
      return radiant.terrain.get_entities_in_cube(bounds, function(e) return e:get_component('stonehearth:door') ~= nil end)
   end,
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   frc = function() return _radiant.sim.FilterResultCache end,
   ai = function() return stonehearth.ai end,
}

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = G._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _row(...)
   local args = { ... }
   pcall(function() log:always(unpack(args)) end)
end

-- A door cache made the way AiService:create_filter_result_cache makes one (ai_service.lua:645-700), without the
-- move flag when the fix is on. The door keeps the returned table for good and reads only .cache.
function G._door_cache(ai, filter_fn, description)
   local FRC = G._deps.frc()
   local fn = filter_fn
   if _count then
      fn = function(entity)
         _c.filter_calls = _c.filter_calls + 1
         return filter_fn(entity)
      end
   end
   local flags = FRC.INVALIDATE_ON_PLAYER_ID_CHANGED
   if not _fix then
      flags = FRC.INVALIDATE_ON_MOVE + FRC.INVALIDATE_ON_PLAYER_ID_CHANGED
      _c.caches_stock_flags = _c.caches_stock_flags + 1
   end
   local cache = FRC(flags)
   if _fix then _nomove = true end
   cache:set_filter_fn(description, fn)
   local listener = ai:on_reconsider_entity('frc invalidator for ' .. description, function(msg)
         local e = msg.entity
         if e:is_valid() then
            cache:clear_cache_entry(e:get_id())
         end
      end)
   _c.caches = _c.caches + 1
   if _fix and not G._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      _row('V1194 DELIVERED #1 a door filter cache was made without the move flag (%s): a visitor\'s answer is kept until its player, diplomacy, gear or follow state changes', tostring(description))
   end
   return { cache = cache, listener = listener, filter_fn = filter_fn }
end

function G.wrap_door(orig)
   return function(self, ...)
      if MPGate.latched() then return orig(self, ...) end
      _c.door_calls = _c.door_calls + 1
      local ai = G._deps.ai()
      if type(ai) ~= 'table' or rawget(ai, 'create_filter_result_cache') ~= nil then
         _c.faults = _c.faults + 1
         return orig(self, ...)
      end
      -- for this call only: the door's own caches come from G._door_cache; the service is restored before returning
      rawset(ai, 'create_filter_result_cache', function(svc, filter_fn, description)
         return G._door_cache(svc, filter_fn, description)
      end)
      local r = { pcall(orig, self, ...) }
      rawset(ai, 'create_filter_result_cache', nil)
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2)
   end
end

function G.wrap_follow(orig)
   return function(self, should_follow, shepherd, ...)
      local r = { orig(self, should_follow, shepherd, ...) }
      if _nomove or (_fix and not MPGate.latched()) then
         local ok = pcall(function()
            local animal = self._sv and self._sv.animal
            if animal and animal:is_valid() then
               G._deps.ai():reconsider_entity(animal, 'aoc v1194 follow status changed')
               _c.follow_reconsidered = _c.follow_reconsidered + 1
            end
         end)
         if not ok then _c.faults = _c.faults + 1 end
      end
      return unpack(r)
   end
end

-- D: the live door class; returns which body was pinned
function G.install_door(D)
   assert(type(D) == 'table' and rawget(D, '_aoc_v1194') == nil, 'class missing or already patched')
   local orig = D._get_filter_cache
   local which = 'ace'
   local ok, why = _pinned(orig, G.PIN_DOOR_ACE)
   if not ok then
      which = 'stock'
      ok = _pinned(orig, G.PIN_DOOR_STOCK)
   end
   assert(ok, '_get_filter_cache is neither the pinned ACE body nor the pinned stock body: ' .. tostring(why))
   local FRC = G._deps.frc()
   assert(FRC and FRC.INVALIDATE_ON_MOVE and FRC.INVALIDATE_ON_PLAYER_ID_CHANGED, 'FilterResultCache flags missing')
   rawset(D, '_aoc_v1194', true)
   D._get_filter_cache = G.wrap_door(orig)
   return which
end

function G.install_follow(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1194') == nil, 'class missing or already patched')
   local orig = C.set_following
   local which = 'ace'
   local ok, why = _pinned(orig, G.PIN_FOLLOW_ACE)
   if not ok then
      which = 'stock'
      ok = _pinned(orig, G.PIN_FOLLOW_STOCK)
   end
   assert(ok, 'set_following is neither the pinned ACE body nor the pinned stock body: ' .. tostring(why))
   rawset(C, '_aoc_v1194', true)
   C.set_following = G.wrap_follow(orig)
   return which
end

function G.state()
   local s = { fix = _fix and 1 or 0, count = _count and 1 or 0 }
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function G._set(fix, count)
   _fix, _count = fix == true, count == true
end
-- tests: whether a cache without the move flag exists
function G._set_nomove(v) _nomove = v == true end

function G._reset()
   _installed, _fix, _count = false, false, false
   for k in pairs(_c) do _c[k] = 0 end
end

function G.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1194_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   _fix = radiant.util.get_config('v1194_fix', true) ~= false
   _count = radiant.util.get_config('v1194_count', false) == true
   if not _fix then
      log:always('PATCH v1194_fix SKIPPED (kill switch mods.aoc.v1194_fix=false)')
      if not _count then return end
   end
   local ok, err = pcall(function()
      local which = G.install_door(radiant.mods.require('stonehearth.components.door.door_component'))
      local which2 = G.install_follow(radiant.mods.require('stonehearth.components.shepherd_pasture.shepherded_animal_component'))
      return which .. ' door, ' .. which2 .. ' set_following'
   end)
   if not ok then
      log:always('PATCH v1194_fix SKIPPED err=%s', tostring(err))
      _fix, _count = false, false
      return
   end
   if _fix then
      log:always('PATCH v1194_fix INSTALLED (door filter caches keep a visitor answer until its player, diplomacy, gear or follow state changes; body: %s%s)', tostring(err), _count and '; counting filter calls' or '')
   else
      log:always('V1194 count-only installed (stock flags kept; counting door filter calls; body: %s)', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1194', _c) end)
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3c76a49a
