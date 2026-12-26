--[[
   V-1675 Someone who loves snow also loves it in sunshine (gate v1675_fix, default on; kill switch mods.aoc.v1675_fix=false;
   server; MPGate first; ACE only).

   ACE's chionophile trait swaps every thought about cold weather for its own ("loves cold and snowy days", 9 in place of 2
   to 6). Two of its twenty-six names are turned around: sunny_snow_positive and sunny_snow_negative, where the thoughts are
   called snow_sunny_positive and snow_sunny_negative (chionophile_trait.json; stonehearth/data/happiness/thoughts.json,
   weather/snow/snow_sunny.json). On a sunny day with snow the snow lover therefore thinks what everybody else thinks (3).

   Fix: a trait that swaps the turned-around name swaps the real one as well, through the same script and in the same table,
   so that losing the trait takes it away again. Responses are not saved, so towns that already have a snow lover get it too.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1675'))
local PRE = 'stonehearth:thoughts:weather:'
local _installed = false
local _c = { added = 0, faults = 0, delivered = 0 }
V.counters = _c
V.NAMES = { [PRE .. 'sunny_snow_positive'] = PRE .. 'snow_sunny_positive', [PRE .. 'sunny_snow_negative'] = PRE .. 'snow_sunny_negative' }

function V._complete(self)
   local map, ids = self._thought_replacement_map, self._replaced_thought_ids
   local thoughts
   for wrong, right in pairs(V.NAMES) do
      if map[wrong] and not map[right] and not ids[right] then
         thoughts = thoughts or self._sv._entity:get_component('stonehearth:thoughts')
         if not thoughts then return end
         ids[right] = thoughts:add_thought_response(right, map[wrong])
         _c.added = _c.added + 1
      end
   end
   if thoughts and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1675 DELIVERED #1 a snow lover loves sunny snow days too')
   end
end

function V._install(C)
   local orig = C.activate
   assert(type(orig) == 'function' and rawget(C, '_aoc_v1675') == nil, 'activate missing or already patched')
   C._aoc_v1675 = true
   C.activate = function(self, ...)
      orig(self, ...)
      if MPGate.latched() then return end
      if not pcall(V._complete, self) then _c.faults = _c.faults + 1 end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1675_fix', true) == false then
      log:always('PATCH v1675_fix SKIPPED (kill switch mods.aoc.v1675_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.data.traits.replace_thought.replace_thought_trait_script')) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1675', _c) end) end
   log:always('PATCH v1675_fix %s', ok and 'INSTALLED (a snow lover loves sunny snow days too)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0a6ebbb9
