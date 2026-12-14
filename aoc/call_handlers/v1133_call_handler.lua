--[[
   V-1133 title-screen endpoint (client; patches/v1133_menucap.lua owns the limit).
     aoc:menucap_title(alive)   the title page's word: 1 while the title screen is on the page, 0 when it is gone
     aoc:menucap_state()        counters for the test cell
   Replies carry numbers only (no Lua booleans, V-446).
]]

local V1133 = require 'patches.v1133_menucap'

local MenuCapHandler = class()

function MenuCapHandler:menucap_title(session, response, alive)
   local ok, out = pcall(V1133.title, alive)
   if not ok then
      response:resolve({ ok_n = 0, err = tostring(out) })
      return
   end
   response:resolve(out)
end

function MenuCapHandler:menucap_state(session, response)
   local out = V1133.state()
   out.ok_n = 1
   response:resolve(out)
end

return MenuCapHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 671c5c2c
