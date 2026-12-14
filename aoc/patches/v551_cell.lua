--[[
   V-551 census cell (route aoc:drive_v551 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   read-only, harness only). One synchronous RPC 'probe' on the live world with the v551 census installed:
     - constructor identity: radiant.mods.load_script of both carrying aliases (rawequal = one cached factory for the
       file) and of 'stonehearth:actions:pickup_item_on_table_adjacent' (a different file: the identity instrument's
       positive control must read distinct);
     - every player_1 citizen's AI component: refcounts of both URIs (ReferenceCounter:get_ref_count), the census's
       live native acknowledgements per key and whether both keys carry the same entry, the live frames registered
       for the target activity and for all activities (AIComponent._all_execution_frames, read only);
     - the census counters (acks, frames per activity class, constructions).
   Nothing is written. tools/cells/v551.ps1 judges only the instruments; the measured values are recorded.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v551_cell'))

local ADJ = 'stonehearth:actions:pickup_item_on_table_adjacent'

local function V()
   local m = require 'patches.v551_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function count(t)
   local n = 0
   if type(t) == 'table' then for _ in pairs(t) do n = n + 1 end end
   return n
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      out.nonce = tostring(radiant.util.get_config('v551_nonce', 'none'))
      local AIC = radiant.mods.require('stonehearth.components.ai.ai_component')
      out.census_live_n = (type(AIC) == 'table' and rawget(AIC, '_aoc_v551') == true) and 1 or 0
      local la = radiant.mods.load_script(Vm.KEY_A)
      local lb = radiant.mods.load_script(Vm.KEY_B)
      local lc = radiant.mods.load_script(ADJ)
      out.same_ctor_n = rawequal(la, lb) and 1 or 0
      out.adjacent_distinct_n = (lc ~= nil and not rawequal(la, lc)) and 1 or 0
      out.ctor_does = tostring(type(la) == 'table' and la.does or 'none')
      out.ctor_b_does = tostring(type(lb) == 'table' and lb.does or 'none')

      local pop = stonehearth.population:get_population('player_1')
      assert(pop, 'no player_1 population')
      local sampled, refs_both, acked_both, same_entry, live_target, live_total, no_snapshot = 0, 0, 0, 0, 0, 0, 0
      local ref_a_sum, ref_b_sum = 0, 0
      for _, cit in pop:get_citizens():each() do
         local ai = cit and cit:is_valid() and cit:get_component('stonehearth:ai')
         if ai then
            sampled = sampled + 1
            local ra = ai._ref_counts and ai._ref_counts:get_ref_count(Vm.KEY_A) or 0
            local rb = ai._ref_counts and ai._ref_counts:get_ref_count(Vm.KEY_B) or 0
            ref_a_sum, ref_b_sum = ref_a_sum + ra, ref_b_sum + rb
            if ra > 0 and rb > 0 then refs_both = refs_both + 1 end
            local snap = Vm.snapshot_ai(ai)
            if snap == nil then
               no_snapshot = no_snapshot + 1
            elseif snap.a > 0 and snap.b > 0 then
               acked_both = acked_both + 1
               same_entry = same_entry + snap.same_entry
            end
            local frames = ai._all_execution_frames
            if type(frames) == 'table' then
               live_target = live_target + count(frames[Vm.ACTIVITY])
               for _, per in pairs(frames) do live_total = live_total + count(per) end
            end
         end
      end
      out.sampled, out.refs_both, out.acked_both, out.acked_same_entry, out.no_snapshot = sampled, refs_both, acked_both, same_entry, no_snapshot
      out.ref_a_sum, out.ref_b_sum = ref_a_sum, ref_b_sum
      out.live_frames_target, out.live_frames_total = live_target, live_total
      for k, v in pairs(Vm.counters) do out['c_' .. k] = v end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V551CELL probe ok=%d nonce=%s live=%s same_ctor=%s sampled=%s refs_both=%s acked_both=%s same_entry=%s frames[target_live=%s total_live=%s target=%s top=%s other=%s] constructions=%s err=%s',
      out.ok_n, tostring(out.nonce), tostring(out.census_live_n), tostring(out.same_ctor_n), tostring(out.sampled), tostring(out.refs_both),
      tostring(out.acked_both), tostring(out.acked_same_entry), tostring(out.live_frames_target), tostring(out.live_frames_total),
      tostring(out.c_frames_target), tostring(out.c_frames_top), tostring(out.c_frames_other), tostring(out.c_constructions), out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v551_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0322121f
