--[[
   V-611 (gate v611_fix, default on; kill switch mods.aoc.v611_fix=false; server; MP-purpose).
   The thunderstorm and titanstorm pick the citizen a lightning strike seeks (thunderstorm.lua:114-140,
   titanstorm.lua:379-405; ACE's thunderstorm keeps the stock picker): one draw from 1..all player citizens, then a walk
   over the player populations. When the number lies past a population it subtracts that population's count and still
   counts down through the same population's citizens, so with several players a strike meant for a later town lands in
   an earlier one (towns of 2 and 3: draws 3-5 give A1, A2, A1 instead of B1, B2, B3).
   Fix (both bodies pinned): the same single draw on the same default rng, then a population past the number is skipped
   whole and the number is counted down only through the population it falls in. One player (single-player) picks
   exactly as before; NPC populations stay excluded.
]]

local V611 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v611'))
local _installed = false
local rng = _radiant.math.get_default_rng()
local _c = { picks = 0 }
V611.counters = _c
V611.TARGETS = {
   { path = 'stonehearth.data.weather.thunderstorm.thunderstorm', file = 'data/weather/thunderstorm/thunderstorm.lua', lines = { 114, 140 } },
   { path = 'stonehearth.data.weather.titanstorm.titanstorm', file = 'data/weather/titanstorm/titanstorm.lua', lines = { 379, 405 } },
}

function V611.select(self)
   local pops = stonehearth.population:get_all_populations()
   local total_citizens = 0
   for _, pop in pairs(pops) do
      if not pop:is_npc() then
         total_citizens = total_citizens + pop:get_citizen_count()
      end
   end
   local n = rng:get_int(1, total_citizens)
   _c.picks = _c.picks + 1
   for _, pop in pairs(pops) do
      if not pop:is_npc() then
         local count = pop:get_citizen_count()
         if n > count then
            n = n - count
         else
            for _, citizen in pop:get_citizens():each() do
               n = n - 1
               if n == 0 then
                  return citizen
               end
            end
         end
      end
   end
   return nil
end

local function _pin(fn, t)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:find(t.file, 1, true) and d.linedefined == t.lines[1] and d.lastlinedefined == t.lines[2],
      t.path .. ' picker is not the stock body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

function V611.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v611_fix', true) == false then
      log:always('PATCH v611_fix SKIPPED (kill switch mods.aoc.v611_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local classes = {}
      for _, t in ipairs(V611.TARGETS) do
         local C = radiant.mods.require(t.path)
         assert(type(C) == 'table' and type(C._select_random_player_character) == 'function', t.path .. ' picker missing')
         assert(rawget(C, '_aoc_v611') == nil, t.path .. ' already patched')
         _pin(C._select_random_player_character, t)
         classes[#classes + 1] = C
      end
      for _, C in ipairs(classes) do
         C._aoc_v611 = true
         C._select_random_player_character = V611.select
      end
   end)
   if not ok then
      log:always('PATCH v611_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v611_fix INSTALLED (a storm\'s lightning seeks a citizen of every player town in proportion; thunderstorm and titanstorm)')
end

return V611
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d6321cd8
