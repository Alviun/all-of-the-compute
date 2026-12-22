--[[
   V-1657 A young herd animal without a pasture can grow up (gate v1657_fix, default on; kill switch
   mods.aoc.v1657_fix=false; server; MPGate first; ACE only).

   When an animal grows, ACE looks up the pasture on the tag it wears and asks that pasture for its component without
   checking that there is one (transform_lib.lua:60-63). An animal can wear the tag of a pasture that is gone: the
   shepherd's count was wrong (V-1551), its release stopped half-way and the pasture was removed under it. Then the
   growth stops at a script error after its timer was already taken away, so the lamb, calf or chick stays young until
   the next load, where the same thing happens again (e1451e9d, the players' most common error in 1.0.0.3).

   Fix: for the length of that one call the tag of such an animal answers with a pasture that has no component, which is
   what ACE's code handles as "no pasture". The animal grows up and, without a tag, a shepherd can fetch it again. An
   animal whose pasture stands is not touched, and the tag answers as before when the call is over, also after a fault.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1657'))
local _installed = false
local _c = { grown = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.TAG = 'stonehearth:pasture_equipment:tag'

local NO_PASTURE = { get_component = function() return nil end, is_valid = function() return false end }
local function none() return NO_PASTURE end

-- the tag's component when the animal wears the tag of a pasture that does not exist
function V.orphan(entity)
   local equipment = entity:get_component('stonehearth:equipment')
   local tag = equipment and equipment:has_item_type(V.TAG)
   local shepherded = tag and tag:get_component('stonehearth:shepherded_animal')
   if not shepherded or rawget(shepherded, 'get_pasture') ~= nil then return nil end
   local pasture = shepherded:get_pasture()
   if pasture and pasture:is_valid() then return nil end
   return shepherded
end

function V._install(L)
   assert(type(L) == 'table', 'transform_lib missing')
   assert(rawget(L, '_aoc_v1657') == nil, 'already patched')
   local orig = L.transform
   assert(type(orig) == 'function', 'transform missing')
   L._aoc_v1657 = true
   L.transform = function(entity, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(entity, ...)
      end
      local found, tag = pcall(V.orphan, entity)
      if not found then _c.faults = _c.faults + 1 end
      if not found or not tag then return orig(entity, ...) end
      local name = tostring(entity)
      rawset(tag, 'get_pasture', none)
      -- V301-EXEMPT: raised again unchanged below, after the tag answers for itself again.
      local ok, result = pcall(orig, entity, ...)
      rawset(tag, 'get_pasture', nil)
      if not ok then error(result, 0) end
      if result ~= false then
         _c.grown = _c.grown + 1
         if _c.delivered == 0 and not V._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V1657 DELIVERED #1 %s had the tag of a pasture that is gone; it grew up instead of stopping at an error', name) end)
         end
      end
      return result
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1657_fix', true) == false then
      log:always('PATCH v1657_fix SKIPPED (kill switch mods.aoc.v1657_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth_ace.lib.transform.transform_lib')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1657', _c) end) end
   log:always('PATCH v1657_fix %s', ok and 'INSTALLED (a young animal whose pasture is gone can grow up)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9bcdd502
