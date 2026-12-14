--[[
   V-970: the step AOC puts in place of the town inventory wait in ACE's herbalist tending (aoc/patches/v970_tendcap.lua).
   Tending creates no item, so it does not wait for the town item cap. Always ready. _aoc_v970 is set by the patch at
   install.
]]

local V970TendReady = radiant.class()

V970TendReady.name = 'aoc tend without the inventory wait'
V970TendReady.does = 'aoc:v970:tend_ready'
V970TendReady.args = {}
V970TendReady.priority = 0

function V970TendReady:start_thinking(ai, entity, args)
   local api = V970TendReady._aoc_v970
   if api then pcall(api.on_ready, entity) end
   ai:set_think_output()
end

return V970TendReady
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1eb8a53c
