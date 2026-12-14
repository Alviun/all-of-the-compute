-- V-856 (patches/v856_herdrest.lua): a pasture animal out of view rests. A top-level action above idle, which only a
-- priority over 0.05 stops (measured 2026-12-14: 0.02 and 0.04 left the idle loop running, 0.06 stopped it), and below
-- following a shepherd (0.1), fighting (0.5), leaving the world (0.6), compelled behaviour such as eating, grazing and
-- sleeping (0.7) and dying; conversations take over from it when they want to (above 0.06 in their 0.05-0.3 range). It
-- suspends the AI until one of those takes over or the patch removes the action again.
local V856Rest = radiant.class()

V856Rest.name = 'aoc pasture animal rests out of view'
V856Rest.does = 'stonehearth:top'
V856Rest.args = {}
V856Rest.priority = 0.06

function V856Rest:run(ai, entity, args)
   ai:suspend('aoc v856: out of view')
end

return V856Rest
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fbab2ffd
