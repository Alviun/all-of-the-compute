--[[
   Shared in-session registry for smoke fixtures (G-694 farm-UI smoke).
   Benchmark setup code records entities of interest here; read-only call
   handlers expose them to the driving probe. Never persisted, never
   touched in normal play (populated only behind explicit smoke gates).
]]

local M = {
   farms = {}
}

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2784d371
