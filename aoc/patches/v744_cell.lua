--[[
   V-744 harness fixture (route aoc:drive_v744 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only) on the diagnostic res_probe: both legs run with res_probe=true (its listen wrapper and method cache
   live), the control leg also with res_probe_strong_cache=true (the former strong per-method cache). 100 owners, each
   with its own method closure that captures it, listen through radiant.events.listen(log, EVENT, owner, method) on one
   disposable oak log (never placed), plus two owners sharing one method on the same event. One trigger reaches every
   registration; every handle is destroyed. Two RPC steps so the engine can drain the retired registrations between:
     setup   register, trigger, destroy (hits, registrations, destroyed)
     check   two full collects, then the weak census of the 100 owners (fix 0, control 100); destroys the log
]]

local CELL = {}
local EVENT = 'aoc:v744:ping'
local S = { owners = setmetatable({}, { __mode = 'k' }), log = nil }

function CELL.setup()
   local out = { probe_n = rawget(_G, '__aoc_res_probe_server') and 1 or 0 }
   local e = radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = 'player_1' })
   S.log = e
   local hits = { n = 0 }
   local handles = {}
   for i = 1, 100 do
      local owner = { i = i }
      local method = function(self) hits.n = hits.n + 1; return owner.i end
      S.owners[owner] = true
      handles[#handles + 1] = radiant.events.listen(e, EVENT, owner, method)
   end
   local shared = function(self) hits.n = hits.n + 1 end
   handles[#handles + 1] = radiant.events.listen(e, EVENT, { shared = 1 }, shared)
   handles[#handles + 1] = radiant.events.listen(e, EVENT, { shared = 2 }, shared)
   radiant.events.trigger(e, EVENT, {})
   out.hits = hits.n
   out.registrations = #handles
   local destroyed = 0
   for _, h in ipairs(handles) do
      if h and h.destroy then h:destroy(); destroyed = destroyed + 1 end
   end
   out.destroyed = destroyed
   return out
end

function CELL.check()
   collectgarbage('collect')
   collectgarbage('collect')
   local n = 0
   for _ in pairs(S.owners) do n = n + 1 end
   local out = { retained = n, strong_n = radiant.util.get_config('res_probe_strong_cache', false) == true and 1 or 0 }
   if S.log and S.log:is_valid() then radiant.entities.destroy_entity(S.log) end
   S.log = nil
   return out
end

function CELL.drive(cmd, arg)
   if cmd == 'setup' then return CELL.setup() end
   if cmd == 'check' then return CELL.check() end
   error('unknown v744 cell command ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file acea3dcd
