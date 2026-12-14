--[[
   Harness-only peaceful world (gate mods.aoc.harness_peaceful, default off; refused unless mods.aoc.drive_rpc is on, so
   a player's game can never carry it). For paired performance legs on a loaded save, where a raid that kills the town
   in one leg makes the pair meaningless. tools/cells_boot.ps1 -Peaceful also passes mods.stonehearth.game_master.enabled
   =false, which keeps GameMasterService:start (game_master_service.lua:34-43) from starting any game master, so no new
   raids, merchants or immigration begin.
   Here, once player_1's population exists, every other population is set neutral to player_1 through
   PlayerService:set_amenity (player_service.lua:351-371: an explicit pair amenity wins over every computed one, and it
   clears the amenity cache and notifies both populations), and player_1 is set neutral to everyone. Populations that
   appear later are pacified on the next pass (every 60 s real time). Logs `HARNESS PEACEFUL`. Never saved by the
   harness (perf legs load and never save).
]]

local HP = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('harness_peaceful'))
local _installed = false
local _done = {}
local _c = { passes = 0, pacified = 0, err = 0 }
HP.counters = _c

local function _pass()
   local P, POP = stonehearth.player, stonehearth.population
   if not (P and POP and POP:get_population('player_1')) then return false end
   local n = 0
   for pid in pairs(POP:get_all_populations() or {}) do
      if pid ~= 'player_1' and not _done[pid] then
         P:set_amenity('player_1', pid, 'neutral')
         _done[pid] = true
         n = n + 1
      end
   end
   if _c.passes == 0 then P:set_neutral_to_everyone('player_1', true) end
   _c.passes = _c.passes + 1
   _c.pacified = _c.pacified + n
   if n > 0 or _c.passes == 1 then
      local gm = stonehearth.game_master
      log:always('HARNESS PEACEFUL pass=%d newly_neutral=%d total_neutral=%d game_master_enabled=%s', _c.passes, n, _c.pacified,
         tostring(gm and gm.is_enabled and gm:is_enabled()))
   end
   return true
end

function HP.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('harness_peaceful', false) ~= true then return end
   if radiant.util.get_config('drive_rpc', false) ~= true then
      log:always('HARNESS PEACEFUL SKIPPED (harness only: needs mods.aoc.drive_rpc)')
      return
   end
   log:always('HARNESS PEACEFUL ARMED')
   local loop
   loop = radiant.on_game_loop('aoc harness peaceful', function()
      local ok, done = pcall(_pass)
      if not ok then
         _c.err = _c.err + 1
         if _c.err <= 3 then log:always('HARNESS PEACEFUL err=%s', tostring(done)) end
      end
      if (ok and done) or _c.err > 20 then
         loop:destroy()
         HP._repass = radiant.set_realtime_interval('aoc harness peaceful', 60000, function()
            local ok2, e2 = pcall(_pass)
            if not ok2 then _c.err = _c.err + 1 end
         end)
      end
   end)
end

return HP
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 33b1dd09
