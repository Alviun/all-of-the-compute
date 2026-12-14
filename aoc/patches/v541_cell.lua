--[[
   V-541 harness fixture (route aoc:drive_v541 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). One synchronous RPC on disposable REAL ACE mechanical entities (a gear box: resistance + power sites,
   a wooden water wheel: produces + power sites) driving the live S10b gate over the ACE _update_component_info into
   the real ComponentInfo:
     1. publish once (values committed / memoized)
     2. change the power value and publish with a cell-scoped fault on THIS entity's ComponentInfo instance
        (set_component_detail throws at the chosen call: the site), the error is caught here
     3. publish again with identical values: the fix republishes (setter calls > 0), the shipped S10b memo set before
        the failed publication suppresses it (0 calls)
     4. a further identical publish: deduplicated again in both legs
   The instance override is removed and the entities destroyed before the RPC returns.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v541_cell'))

local CASES = {
   { key = 'gearbox_resistance', uri = 'stonehearth_ace:gizmos:axles:gear_box', fail_at = 1 },
   { key = 'gearbox_power', uri = 'stonehearth_ace:gizmos:axles:gear_box', fail_at = 2 },
   { key = 'wheel_produces', uri = 'stonehearth_ace:gizmos:sources:water_wheel_wooden', fail_at = 1 },
   { key = 'wheel_power', uri = 'stonehearth_ace:gizmos:sources:water_wheel_wooden', fail_at = 2 },
}

function CELL.run(arg)
   local out = { ok_n = 0 }
   local V130 = require 'patches.v130_wins'
   local made = {}
   local ok, err = pcall(function()
      local MC = radiant.mods.require('stonehearth_ace.components.mechanical.mechanical_component')
      out.v541_live_n = rawget(MC, '_aoc_v541') == true and 1 or 0
      out.s10b_live_n = rawget(MC, '_sperf_old__update_component_info') ~= nil and 1 or 0
      V130._v541_cell_active = true
      local okC, eC = pcall(function()
         for _, case in ipairs(CASES) do
            local e = radiant.entities.create_entity(case.uri, { owner = 'player_1' })
            made[#made + 1] = e
            local mech = e:get_component('stonehearth_ace:mechanical')
            assert(mech, case.uri .. ' has no mechanical component')
            local ci = e:add_component('stonehearth_ace:component_info')
            local real = ci.set_component_detail
            local calls, fail_at = 0, nil
            rawset(ci, 'set_component_detail', function(self, ...)
               calls = calls + 1
               if fail_at and calls == fail_at then error('cell fault at publication site ' .. calls, 0) end
               return real(self, ...)
            end)
            mech:_update_component_info()                  -- 1. first publication
            mech:_update_component_info()                  --    identical: memo hit both legs
            local base_calls = calls
            mech._sv.power_percentage = (mech._sv.power_percentage or 0) + 0.25
            calls, fail_at = 0, case.fail_at
            local okF = pcall(mech._update_component_info, mech)   -- 2. changed values, a fault at the site
            fail_at = nil
            calls = 0
            mech:_update_component_info()                  -- 3. identical retry
            local retry_calls = calls
            calls = 0
            mech:_update_component_info()                  -- 4. identical again
            out[case.key .. '_first'] = base_calls
            out[case.key .. '_fault_raised'] = okF and 0 or 1
            out[case.key .. '_retry_calls'] = retry_calls
            out[case.key .. '_again_calls'] = calls
            rawset(ci, 'set_component_detail', nil)
            out[case.key .. '_override_removed'] = rawget(ci, 'set_component_detail') == nil and 1 or 0
         end
      end)
      V130._v541_cell_active = false
      if not okC then error(eC, 0) end
      local c = V130._v541
      out.v541_cell_retried = c.cell_retried
      out.v541_cell_faults = c.cell_faults
      out.v541_retried = c.retried
      out.ok_n = 1
   end)
   V130._v541_cell_active = false
   if not ok then out.err = tostring(err) end
   out.destroyed_n = 0
   for _, e in ipairs(made) do
      pcall(function()
         if e:is_valid() then
            radiant.entities.destroy_entity(e)
            if not e:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
         end
      end)
   end
   log:always('V541CELL run ok=%d err=%s', out.ok_n, tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v541_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f5426d6e
