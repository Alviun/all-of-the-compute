-- V-1140 (patches/v1140_wildrest.lua): a wild animal out of view rests. A top-level action above idle (0) and free
-- time (0.05-0.1) and below fleeing and fighting (0.5), leaving the world (0.6), compelled behaviour such as eating
-- and sleeping (0.7) and dying (1.0). It suspends the AI, the way the game's own be_away_from_town action does for a
-- citizen that has left the map, until one of those takes over or the patch removes the action again.
local V1140Rest = radiant.class()

V1140Rest.name = 'aoc wild animal rests out of view'
V1140Rest.does = 'stonehearth:top'
V1140Rest.args = {}
V1140Rest.priority = 0.3

function V1140Rest:run(ai, entity, args)
   ai:suspend('aoc v1140: out of view')
end

return V1140Rest
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e2bd7536
