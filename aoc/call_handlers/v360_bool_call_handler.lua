--[[
   V-360 boolean read-back endpoint (manifest function v360_bool_read, endpoint server).
   The reply is { json = <one json_full string> } and carries no boolean of its own, so
   the engine's degraded encoder cannot punch a hole into it. Faults resolve as 'fault'.
]]

local V360BoolHandler = class()
local RF = require 'lib.runtime_fault'

local function _mod()
   -- plain require in a Lua closure, NOT a tail call: env.lua resolves the owning mod from
   -- this frame, and a tail call erases it.
   local m = require('patches.v360_bool_fix')
   return m
end

-- items = [ { u = 'object://game/N', e = <entity id>, c = <component key>, p = [ path, ... ] } ]
function V360BoolHandler:v360_bool_read(session, response, items)
   local ok, err = pcall(function()
      local M = _mod()
      response:resolve({ json = M.read_json(items) })
   end)
   if not ok then
      RF.once('v360_bool.handler', err)
      response:resolve({ json = '{"s":"fault","v":1}' })
   end
end

return V360BoolHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 35571542
