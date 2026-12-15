--[[
   V-1112 (patches/v1112_algaesway.lua): the client's camera report.
     aoc:v1112_camera(x, y, z, fx, fy, fz [, lx, ly, lz, tx, ty])
        position and view direction, and since V-1119 the camera's left vector and the tangents of half its
        horizontal and vertical field of view; reply { engaged = 1 | 0, fast = 1 | 0 }
   engaged: the reports are wanted; fast: a module that judges figures reads them (V-1119), so they are wanted often.
   The sender's player id goes with the report: in a multiplayer session V-1119 judges against every player's camera
   (V-1473).
   The reply carries numbers only (no Lua booleans, V-446).
]]

local V1112Handler = class()

function V1112Handler:v1112_camera(session, response, x, y, z, fx, fy, fz, lx, ly, lz, tx, ty)
   local ok, engaged = pcall(function()
      local V = require 'patches.v1112_algaesway'
      return V.on_camera(tonumber(x), tonumber(y), tonumber(z), tonumber(fx), tonumber(fy), tonumber(fz),
         tonumber(lx), tonumber(ly), tonumber(lz), tonumber(tx), tonumber(ty), session and session.player_id)
   end)
   local okf, fast = pcall(function()
      local F = require 'patches.v1119_figurehold'
      return F.active()
   end)
   response:resolve({ engaged = (ok and engaged == 1) and 1 or 0, fast = (ok and engaged == 1 and okf and fast == true) and 1 or 0 })
end

return V1112Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a2615290
