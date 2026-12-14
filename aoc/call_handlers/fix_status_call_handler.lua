--[[
   Advanced Settings fix status (lib/fix_status.lua owns the rows). Read-only.
     aoc:get_fix_status          the server VM's PATCH rows (a loaded game only)
     aoc:get_fix_status_client   the client VM's PATCH rows
]]

local FS = require 'lib.fix_status'

local FixStatusHandler = class()

function FixStatusHandler:get_fix_status(session, response)
   local ok, out = pcall(FS.snapshot, 'server')
   response:resolve(ok and out or { side = 'server', on = '0', err = tostring(out) })
end

function FixStatusHandler:get_fix_status_client(session, response)
   local ok, out = pcall(FS.snapshot, 'client')
   response:resolve(ok and out or { side = 'client', on = '0', err = tostring(out) })
end

return FixStatusHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9fd70ab2
