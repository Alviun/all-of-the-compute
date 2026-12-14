--[[
   V-581 (gate v581_fix, default on; kill switch mods.aoc.v581_fix=false; server). radiant/lib/util.lua shuffle_list
   (:51-57) draws every swap partner from the whole list (get_int(1, size)) instead of from the part not yet placed, so
   permutations are not equally likely (three items: 4, 5, 5, 4, 5, 4 of 27 draw sequences).
   Alviun's decision (G1080): a uniform Fisher-Yates shuffle, accepting that future world generation and traveler routes
   come out differently. Fix: a call with an explicit rng (world generation's landmark tiles, world_generation_service
   :282; a traveler's itinerary, traveler_component :78) draws partner i from 1..i, the same number of draws in the same
   order on the same rng. A call without an rng (social and animal_social) runs the original with its own rng: the
   default rng is per thread in the engine, so the original's captured one is not replaced by another.
]]

local V581 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v581'))
local _installed = false
local _c = { uniform = 0, original = 0 }
V581.counters = _c
V581.PIN = { 'lib/util.lua', 51, 57 }

function V581.wrap(orig)
   return function(list, opt_rng, ...)
      if not opt_rng then
         _c.original = _c.original + 1
         return orig(list, opt_rng, ...)
      end
      _c.uniform = _c.uniform + 1
      local size = #list
      for i = size, 1, -1 do
         local rand = opt_rng:get_int(1, i)
         list[i], list[rand] = list[rand], list[i]
      end
   end
end

function V581.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v581_fix', true) == false then
      log:always('PATCH v581_fix SKIPPED (kill switch mods.aoc.v581_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local U = radiant.util
      assert(type(U) == 'table' and type(U.shuffle_list) == 'function', 'radiant.util.shuffle_list missing')
      assert(rawget(U, '_aoc_v581') == nil, 'already patched')
      local d = debug.getinfo(U.shuffle_list, 'S')
      local src = tostring(d.source):gsub('\\', '/')
      assert(src:find(V581.PIN[1], 1, true) and d.linedefined == V581.PIN[2] and d.lastlinedefined == V581.PIN[3],
         'shuffle_list is not the stock body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
      U._aoc_v581 = true
      U.shuffle_list = V581.wrap(U.shuffle_list)
   end)
   if not ok then
      log:always('PATCH v581_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v581_fix INSTALLED (a shuffle with its own rng is uniform: world generation landmarks, traveler routes)')
end

return V581
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f170a9a6
