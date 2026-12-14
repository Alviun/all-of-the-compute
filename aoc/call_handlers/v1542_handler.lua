-- V-1542: the client's server watch (aoc/patches/v1542_stallwatch.lua) asks this every 10 s of real time; it answers at
-- once, so an answer that takes long means the server's loop was not running.
local V1542Handler = class()

function V1542Handler:v1542_alive(session, response)
   response:resolve({ ok = 1 })
end

return V1542Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d77cfb42
