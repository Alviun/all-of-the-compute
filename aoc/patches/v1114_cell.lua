-- Route shim: cell_dispatch_handler maps aoc:drive_v1114 (pseudo-id 1114) to patches.v1114_cell; the V-114 multilink
-- fixture lives in patches/v114multi_cell.lua.
local CELL = require 'patches.v114multi_cell'   -- not a tail call: env.lua resolves the requiring mod from this frame
return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a3d66cdb
