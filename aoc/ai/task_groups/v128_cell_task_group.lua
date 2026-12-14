local V128CellTaskGroup = class()
V128CellTaskGroup.name = 'sperf v128 cell'
V128CellTaskGroup.does = 'stonehearth:top'
V128CellTaskGroup.priority = {0.4, 0.9}

return stonehearth.ai:create_task_group(V128CellTaskGroup)
         :declare_multiple_tasks('stonehearth:goto_location', 0.85)
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c8695ce4
