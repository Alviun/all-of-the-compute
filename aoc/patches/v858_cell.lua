--[[
   V-858 research cell, server half (route aoc:drive_v858, gated by mods.aoc.drive_rpc; harness only). The client's
   "update animation" is 13-18 % of its main thread on 0.93 and runs per animated render entity every frame with no
   visibility test found (research/REA_ANIMATION_2026-10-22). The open question is whether a render entity hidden
   through its visibility override skips that update. This half lists the entities to hide: every entity with an AI
   component (citizens, animals, monsters), up to MAX ids; the client half (patches/v1858_cell.lua) hides them.
     ids   the ids as a comma-separated string, with counts by player
]]

local CELL = {}
local MAX = 3000

function CELL.ids()
   local ids, by = {}, {}
   for id, e in pairs(_radiant.sim.get_all_entities()) do
      if #ids >= MAX then break end
      if e and e:is_valid() and e:get_component('stonehearth:ai') then
         ids[#ids + 1] = tostring(e:get_id())
         local p = tostring(e:get_player_id())
         by[p] = (by[p] or 0) + 1
      end
   end
   local players = {}
   for p, n in pairs(by) do players[#players + 1] = p .. '=' .. n end
   table.sort(players)
   return { ok_n = 1, count = #ids, ids = table.concat(ids, ','), players = table.concat(players, ' ') }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v858_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 944d0f82
