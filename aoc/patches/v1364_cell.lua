--[[
   V-1364 cell (tools/cells/v1364.ps1; route aoc:drive_v1960 command 'v1364' with { op = ... }; the dispatcher refuses
   it without mods.aoc.drive_rpc, and this test module is not read in a player's game). Server, reads only.
     census   every entity's stonehearth_ace:component_info: how many there are, how many hold force_update raw in _sv
              (and its values), how many hold components, whether ACE's class carries the V-1364 wrapper, and the
              module's counters (created, loaded, mp, delivered; blank, stock, dropped, kept), and how many are empty
]]

local CELL = {}

function CELL.census()
   local out = { ok_n = 1, comps = 0, with_field = 0, zero = 0, nonzero = 0, with_components = 0, details = 0, empty = 0 }
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      if e:is_valid() then
         local c = e:get_component('stonehearth_ace:component_info')
         local sv = c and c._sv
         if type(sv) == 'table' then
            out.comps = out.comps + 1
            local v = rawget(sv, 'force_update')
            if v ~= nil then
               out.with_field = out.with_field + 1
               if v == 0 then out.zero = out.zero + 1 else out.nonzero = out.nonzero + 1 end
            end
            local comps = rawget(sv, 'components')
            if type(comps) == 'table' then
               out.with_components = out.with_components + 1
               for _ in pairs(comps) do out.details = out.details + 1 end
               if next(comps) == nil then out.empty = out.empty + 1 end
            end
         end
      end
   end
   local okc, C = pcall(function()
      local K = radiant.mods.require('stonehearth_ace.components.component_info.component_info_component')
      return K
   end)
   out.patched = (okc and type(C) == 'table' and rawget(C, '_aoc_v1364') == true) and 1 or 0
   local okm, M = pcall(function()
      local V = require 'patches.v1364_forceupdate'   -- not a tail call: env.lua resolves the mod from this frame
      return V
   end)
   local k = okm and type(M) == 'table' and M.counters or {}
   out.created, out.loaded, out.mp, out.delivered = k.created or -1, k.loaded or -1, k.mp or -1, k.delivered or -1
   out.blank, out.stock, out.dropped, out.kept = k.blank or -1, k.stock or -1, k.dropped or -1, k.kept or -1
   out.now = radiant.gamestate.now()
   return out
end

function CELL.drive(arg)
   local op = tostring(arg and arg.op or '')
   local f = CELL[op]
   assert(type(f) == 'function' and op ~= 'drive' and op:sub(1, 1) ~= '_', 'v1364_cell: unknown op ' .. op)
   local r = f(arg)
   r.op = op
   return r
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d3ad391c
