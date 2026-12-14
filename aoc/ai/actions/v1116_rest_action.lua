-- V-1116 (patches/v1116_fishrest.lua): a fish out of view rests. A top-level action above idle (0) and below dying
-- (1.0) that suspends the AI until the patch removes the action again, the way the game's own be_away_from_town
-- action does for a citizen that has left the map. The idle action it stops ends its own effects.
local V1116Rest = radiant.class()

V1116Rest.name = 'aoc rest out of view'
V1116Rest.does = 'stonehearth:top'
V1116Rest.args = {}
V1116Rest.priority = 0.5

function V1116Rest:run(ai, entity, args)
   ai:suspend('aoc v1116: out of view')
end

return V1116Rest
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c1e02505
