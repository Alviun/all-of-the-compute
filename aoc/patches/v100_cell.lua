--[[
   V-100 census on demand (route aoc:drive_v100 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only, read-only).
     state   every building of stonehearth.building's map: count, undo ops total/max
             per building_status, ops on FINISHED / BUILDING buildings, plus the
             V100 counters and the installed bodies (patches/v100_opstack.lua)
]]

local CELL = {}

function CELL.state()
   local V100 = require 'patches.v100_opstack'
   local c = V100.counters or {}
   local out = { ok = true, ok_n = 1, buildings = 0, ops_total = 0, ops_max = 0,
                 finished = 0, finished_ops = 0, finished_with_ops = 0,
                 building = 0, building_ops = 0, building_with_ops = 0, other = 0, other_ops = 0,
                 starts = c.starts or 0, instabuilds = c.instabuilds or 0, restores = c.restores or 0,
                 cleared = c.cleared or 0, ops_dropped = c.ops_dropped or 0,
                 cell_cleared = c.cell_cleared or 0, delivered = c.delivered or 0, fix_err = c.err or 0,
                 fix_installed = 0, bodies = '' }
   local B = radiant.mods.require('stonehearth.components.building2.building')
   out.fix_installed = (rawget(B, '_aoc_v100') ~= nil) and 1 or 0
   local s = V100.sources or {}
   out.bodies = tostring(s.start) .. '/' .. tostring(s.instabuild) .. '/' .. tostring(s.activate)
   local BS = stonehearth.constants.building.building_status
   local svc = stonehearth.building
   for _, b in svc._sv.buildings:each() do
      if b and b:is_valid() then
         local bc = b:get_component('stonehearth:build2:building')
         local ops = bc and bc._sv and bc._sv._op_stack
         if type(ops) == 'table' then
            local k = #ops
            out.buildings = out.buildings + 1
            out.ops_total = out.ops_total + k
            if k > out.ops_max then out.ops_max = k end
            local st = bc._sv.building_status
            if st == BS.FINISHED then
               out.finished = out.finished + 1
               out.finished_ops = out.finished_ops + k
               if k > 0 then out.finished_with_ops = out.finished_with_ops + 1 end
            elseif st == BS.BUILDING then
               out.building = out.building + 1
               out.building_ops = out.building_ops + k
               if k > 0 then out.building_with_ops = out.building_with_ops + 1 end
            else
               out.other = out.other + 1
               out.other_ops = out.other_ops + k
            end
         end
      end
   end
   return out
end

function CELL.drive(cmd, arg)
   assert(cmd == 'state', 'unknown command')
   return CELL.state(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 222649aa
