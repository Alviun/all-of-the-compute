--[[
   V-1699 The spot under a lowered chandelier stayed out of bounds after the chain was taken away (gate v1699_fix, default
   on; kill switch mods.aoc.v1699_fix=false; server; MPGate first; ACE only).

   A chandelier on a chain, a chimney or a hanging cocoon gives the space it hangs in to a helper entity: a collision region
   and a region hearthlings keep out of (movement_modifier_shape with nav_preference_modifier -1). The branch that shortens
   one extension to nothing clears both (extensible_object_component.lua:221-232). "Remove extension", picking the object up
   and taking its building down go through _clear_all_extensions (:292-328) instead, which clears the collision and forgets
   the other: hearthlings keep walking around an empty spot, and when the object is placed again the spot comes along.

   Fix: after ACE's own clean-up, a helper without any collision left gives up its keep-out region too, as ACE does in the
   other branch. The same once when a save is loaded, for spots that were left behind before. A region that is already
   empty is not written: each write wakes the path finder.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1699'))
local _installed = false
local _c = { cleared = 0, on_load = 0, faults = 0 }
V.counters = _c

-- the helpers of one object that hold no space any more but are still walked around
function V.sweep(comp)
   local n = 0
   for _, child in pairs(comp._sv._child_entities or {}) do
      if child:is_valid() then
         local body, avoid = child:get_component('region_collision_shape'), child:get_component('movement_modifier_shape')
         body, avoid = body and body:get_region(), avoid and avoid:get_region()
         if body and avoid and body:get():empty() and not avoid:get():empty() then
            avoid:modify(function(cursor) cursor:clear() end)
            n = n + 1
         end
      end
   end
   return n
end

local function swept(comp, counter)
   local ok, n = pcall(V.sweep, comp)
   if not ok then _c.faults = _c.faults + 1; return end
   if n > 0 then
      if _c.cleared + _c.on_load == 0 then
         log:always('DELIVERED v1699: hearthlings may walk again where an extension was taken away')
      end
      _c[counter] = _c[counter] + n
   end
end

function V._install(E)
   local clear, ready = E._clear_all_extensions, E.post_activate
   assert(type(clear) == 'function' and type(ready) == 'function', 'extensible object without its clean-up')
   E._clear_all_extensions = function(self, ...)
      if MPGate.latched() then return clear(self, ...) end
      clear(self, ...)
      swept(self, 'cleared')
   end
   E.post_activate = function(self, ...)
      if MPGate.latched() then return ready(self, ...) end
      ready(self, ...)
      if not self._is_create then swept(self, 'on_load') end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1699_fix', true) == false then
      log:always('PATCH v1699_fix SKIPPED (kill switch mods.aoc.v1699_fix=false)')
      return
   end
   if not rawget(_G, 'stonehearth_ace') then
      log:always('PATCH v1699_fix SKIPPED (needs ACE)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth_ace.components.extensible_object.extensible_object_component'))
      pcall(function() require('lib.perf_counters').register('v1699', _c) end)
   end)
   log:always('PATCH v1699_fix %s', ok and 'INSTALLED (a removed extension leaves no spot that is walked around)' or 'SKIPPED err=' .. tostring(err))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9554bdfe
