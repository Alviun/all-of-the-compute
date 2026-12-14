--[[
   V-763 title-screen endpoints (client; lib/crashguard.lua owns the records and the decision).
     aoc:crashguard_status(arch, force32, os64)   which notice to show (arch: engine build architecture; force32: 1
                                                  when the game's force_32_bit setting is on; os64: 1/0/-1 for 64-bit,
                                                  32-bit or unknown Windows)
     aoc:crashguard_ack(what, choice, id)         stores the player's answer or marks the session's exit; the setting
                                                  itself is written by the UI through the game's own radiant:set_config
   Replies carry numbers and strings only (no Lua booleans, V-446).
]]

local CG = require 'lib.crashguard'

local CrashGuardHandler = class()

function CrashGuardHandler:crashguard_status(session, response, arch, force32, os64)
   local ok, out = pcall(CG.status, arch, force32, os64)
   if not ok then
      response:resolve({ ok_n = 0, err = tostring(out) })
      return
   end
   out.ok_n = 1
   response:resolve(out)
end

function CrashGuardHandler:crashguard_ack(session, response, what, choice, id)
   local ok, r = pcall(CG.ack, tostring(what), tostring(choice), id)
   response:resolve({ ok_n = (ok and r) and 1 or 0 })
end

return CrashGuardHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 366cdc11
