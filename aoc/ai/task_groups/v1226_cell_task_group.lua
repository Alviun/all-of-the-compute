-- Cell-only task group (tools/cells/v1226.ps1, aoc:drive_v1960 carry_*): one worker runs the carry between two
-- crates as a single task. Nothing instantiates it in ordinary play.
local V1226CellTaskGroup = class()
V1226CellTaskGroup.name = 'aoc v1226 cell'
V1226CellTaskGroup.does = 'stonehearth:top'
V1226CellTaskGroup.priority = {0.4, 0.9}

return stonehearth.ai:create_task_group(V1226CellTaskGroup)
         :declare_multiple_tasks('aoc:v1226_carry', 0.85)
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 476302db
