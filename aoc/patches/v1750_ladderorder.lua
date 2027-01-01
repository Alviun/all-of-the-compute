--[[
   V-1750 A lower order on a ladder the player already has does not keep that ladder standing (gate v1750_fix, default
   on; kill switch mods.aoc.v1750_fix=false; server; MPGate first).

   The game's LadderBuilder:add_point (services/server/build/ladder_builder.lua:166-189) puts the new request in the
   ladder's list and only then asserts that a player's request is not lower than the one before. The order fails, but
   the request stays without an owner: when the player takes the ladder away it is torn down to that height and stands
   there for good. Buildings, scaffolding and mining zones never ask as the player.

   Fix: such an order is answered before anything is stored, with the empty request the ladder manager gives for the
   orders it ignores (ladder_manager.lua:request_ladder_to). Everything else goes to the game's own body.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1750'))
local _installed = false
local _c = { calls = 0, ignored = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false   -- holds the receipt while a game test orders ladders
V.CLASS = 'stonehearth.services.server.build.ladder_builder'
V.EMPTY = 'stonehearth:build:ladder_builder:destructor'
V.PIN = { 'stonehearth/services/server/build/ladder_builder.lua', 166, 189, '51d8ec2b:1227' }

function V._make(old)
   return function(self, to, options, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, to, options, ...)
      end
      _c.calls = _c.calls + 1
      local held = options and options.user_removable and self._sv.user_extension_handle
      if held and to.y < held:get_climb_to().y then
         _c.ignored = _c.ignored + 1
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V1750 DELIVERED #1 a lower ladder order was ignored; the higher ladder can still be taken down') end)
         end
         return radiant.create_controller(V.EMPTY)
      end
      return old(self, to, options, ...)
   end
end

function V._install(C)
   assert(type(C) == 'table', 'LadderBuilder missing')
   assert(rawget(C, '_aoc_v1750') == nil, 'already patched')
   local old = rawget(C, 'add_point')
   local ok, why = TIG._matches(old, V.PIN)
   assert(ok, 'add_point is not the pinned body: ' .. tostring(why))
   rawset(C, '_aoc_v1750', true)
   rawset(C, 'add_point', V._make(old))
   V.original = old
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1750_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1750_fix', true) == false then
      log:always('PATCH v1750_fix SKIPPED (kill switch mods.aoc.v1750_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1750', _c) end) end
   log:always('PATCH v1750_fix %s', ok and 'INSTALLED (a lower ladder order no longer keeps the player\'s higher ladder from being taken down)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 32100d1e
