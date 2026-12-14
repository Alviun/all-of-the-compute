--[[
   V-582 (gate v582_fix, default on; kill switch mods.aoc.v582_fix=false; SP only via lib.mp_gate; Alviun approved a
   random order of the random-priority scenarios through the index's own RNG, G1081). ScenarioIndex:_sort_scenarios
   (world_generation/scenario_index.lua:62-105) sorts the ordered scenarios and means to shuffle the ones whose category
   has priority 'random' with `radiant.util.shuffle(shuffled_scenarios, self._rng)` (:99). That function takes one
   argument, draws from the default RNG and returns a new table, which is discarded, so the random-priority scenarios
   stay in the order they were selected in, every world.

   Fix: a pass-through on _sort_scenarios (pinned span and body hash). The original runs unchanged (sorted part, its
   ignored shuffle and its draws included); then the trailing random-priority part of its result, exactly the entries
   the body appended last, is shuffled in place with the index's own RNG (Fisher-Yates, i = n..2, j = rng:get_int(1, i);
   n of 0 or 1 draws nothing). The sorted part, categories, comparator and objects are unchanged; a result that does not
   end in exactly those entries is returned as it is.
]]

local MPGate = require 'lib.mp_gate'

local V582 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v582'))
local _installed = false
local _c = { sorts = 0, shuffled = 0, draws = 0, kept = 0, mp = 0, delivered = 0 }
V582.counters = _c
V582._cell_active = false

local CLASS = 'stonehearth.services.server.world_generation.scenario_index'
local SRC = 'world_generation/scenario_index.lua'
-- stonehearth release-949 scenario_index.lua: span and string.dump body hash (V-630's body_hash form)
local PIN = { 62, 105, '152a8578:1657' }

function V582._wrap(orig)
   return function(self, scenarios)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, scenarios)
      end
      local result = orig(self, scenarios)
      _c.sorts = _c.sorts + 1
      local rng = rawget(self, '_rng')
      local categories = rawget(self, '_categories')
      if type(result) ~= 'table' or type(scenarios) ~= 'table' or not rng or type(categories) ~= 'table' then
         _c.kept = _c.kept + 1
         return result
      end
      local n = 0
      for _, s in ipairs(scenarios) do
         local cat = categories[s.category]
         if cat and cat.priority == 'random' then n = n + 1 end
      end
      local total = #result
      if n < 2 or total ~= #scenarios then
         _c.kept = _c.kept + 1
         return result
      end
      local first = total - n + 1
      for i = first, total do
         local cat = categories[result[i].category]
         if not (cat and cat.priority == 'random') then
            _c.kept = _c.kept + 1
            return result
         end
      end
      for i = n, 2, -1 do
         local j = rng:get_int(1, i)
         _c.draws = _c.draws + 1
         local a, b = first + i - 1, first + j - 1
         result[a], result[b] = result[b], result[a]
      end
      _c.shuffled = _c.shuffled + 1
      if _c.delivered == 0 and not V582._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V582 DELIVERED #1 %d random-priority scenarios shuffled with the scenario index RNG', n) end)
      end
      return result
   end
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'ScenarioIndex missing')
   assert(rawget(C, '_aoc_v582') == nil, 'already patched')
   local orig = rawget(C, '_sort_scenarios')
   assert(type(orig) == 'function', '_sort_scenarios missing')
   local d = debug.getinfo(orig, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == PIN[1] and d.lastlinedefined == PIN[2],
      '_sort_scenarios drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(orig)
   assert(h == PIN[3], '_sort_scenarios body differs: read ' .. tostring(h or why) .. ' pinned ' .. PIN[3])
   rawset(C, '_aoc_v582', true)
   rawset(C, '_sort_scenarios', V582._wrap(orig))
end

function V582.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v582_fix', true) == false then
      log:always('PATCH v582_fix SKIPPED (kill switch mods.aoc.v582_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v582_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v582', _c) end)
   log:always('PATCH v582_fix INSTALLED (random-priority world scenarios are shuffled with the scenario index RNG; MP keeps stock)')
end

return V582
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7cc395ac
