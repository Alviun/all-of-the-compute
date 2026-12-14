--[[
   The three places where AOC's item search code tells V-1250 (aoc/patches/v1250_restsearch.lua) what it needs to
   know. They do nothing until that module installs and puts its own functions here, so the modules that own the
   item search paths (v130_wins: the item finder component, v879_leaseonce: ItemSearch._start_item_finder) depend on
   nothing but this table.
     note(search, location, options)        the component made a search with a native finder at this source
     started(search, found, reappraise)     the search set its callbacks on its finder and started it
     exhausted(search)                      the finder reported the world exhausted (once per search)
]]

local SR = {}

local function _nothing() end

SR.note = _nothing
SR.started = _nothing
SR.exhausted = _nothing

function SR.reset()
   SR.note, SR.started, SR.exhausted = _nothing, _nothing, _nothing
end

return SR
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 701c0191
