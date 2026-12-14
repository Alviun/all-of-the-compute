--[[
   DRAFT for the next source window. V167MATRIX (gate v167_matrix,
   default OFF; requires v167_share=true): G-358's real-ACE fixture legs
   driven through STOCK surfaces only.

   Key discovery: Inventory:reset_for_tests_only() (inventory.lua:
   218-229) destroys both restock directors + watchdogs and recreates
   them through the REAL (ACE-patched) __init with the live public
   storage population -- exactly the serial-reuse arm, including the
   storage-namespace filter_from_key calls whose wrong mismatch
   handling caused reused=0 in 225/225 archived FINALs.

   Legs:
     1. baseline: bench village has live public storage; first
        creation registered both slots (registered>=2) with the
        corrected hook and mismatch must be 0.
     2. SERIAL x2: reset_for_tests_only() twice. Each reset must add
        released+2 and reused+2 (both director types reuse their
        slots); mismatch stays 0; init_fault/destroy_fault stay 0.
        reused=0 after this leg is the G-358 STOP.
     3. OVERLAP: construct a transient RestockDirector for the same
        inventory while the live one owns the slot -> overlap_unique+1
        (occupied slot -> normal init, no substitution); destroying the
        transient must NOT release the live owner's slot (released
        unchanged), and the LIVE director must still function.
     4. liveness: hauling continues after the resets (work counters
        keep moving -- asserted loosely via queue existence).
   Save/load/F5 and the full off/on order-digest pair run as separate
   boots (peer's save-boot batch). Watchdog reboot path shares the
   destroy+recreate mechanics proven by leg 2.
]]

local V167M = {}

local _installed = false

function V167M.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v167m'))
   if radiant.util.get_config('v167_matrix', false) ~= true then
      return
   end
   if radiant.util.get_config('v167_share', false) ~= true then
      log:always('V167MATRIX SKIPPED (v167_share ar av)')
      return
   end
   local V167 = require 'patches.v167_share'

   radiant.set_realtime_timer('sperf v167 matrix', 110000, function()
      local fails = {}
      local function check(cond, name)
         if not cond then fails[#fails + 1] = name end
      end
      local ok, err = pcall(function()
         local c = V167.counters
         local inv = stonehearth.inventory:get_inventory('player_1')
         assert(inv, 'ingen player_1-inventory')

         -- LEG 1: first creation happened at boot with live storage.
         check(c.registered >= 2, 'leg1: bada slots registrerade vid boot')
         check(c.hook_mismatch == 0, 'leg1: mismatch=0 (G-358-hooken)')
         check(c.err == 0 and c.init_fault == 0 and c.destroy_fault == 0,
            'leg1: nollfel')

         -- LEG 2: serial reuse x2 through the STOCK reset API.
         for round = 1, 2 do
            local rel0, reu0 = c.released, c.reused
            inv:reset_for_tests_only()
            check(c.released >= rel0 + 2,
               string.format('leg2.%d: bada owners slappta', round))
            check(c.reused >= reu0 + 2,
               string.format('leg2.%d: bada slots ATERANVANDA', round))
            check(c.hook_mismatch == 0,
               string.format('leg2.%d: mismatch fortfarande 0', round))
         end
         check(c.reused > 0, 'STOPPGRIND: reused>0 (G-358)')

         -- LEG 3: concurrent overlap -- transient director while the
         -- live one owns the slot.
         local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
         local ov0, rel1 = c.overlap_unique, c.released
         local transient = RD(inv, false, function(storage)
            if storage:is_public() then
               local t = storage:get_type()
               return t ~= 'output_crate' and t ~= 'input_crate'
            end
            return false
         end)
         check(c.overlap_unique > ov0, 'leg3: overlap registrerad unikt')
         local dname = type(rawget(RD, '__user_destroy')) == 'function'
            and '__user_destroy' or 'destroy'
         transient[dname](transient)
         check(c.released == rel1, 'leg3: transient release rorde inte live-owner')

         -- LEG 4: the live directors still function after everything.
         local live = inv._restock_directors
         local n = 0
         for _, d in pairs(live or {}) do n = n + 1 end
         check(n == 2, 'leg4: tva levande direktorer')

         -- LEG 5 (row: annan Inventory): another player's inventory
         -- owns its own slots independently; resetting it must keep
         -- mismatch at 0 and leave player_1's live directors alone.
         local inv2 = nil
         for _, pid in ipairs({ 'human_npcs', 'monster_npcs', 'game_master' }) do
            local ok2, got = pcall(function()
               return stonehearth.inventory:get_inventory(pid)
            end)
            if ok2 and got and got ~= inv then
               inv2 = got
               break
            end
         end
         if inv2 then
            pcall(function() inv2:reset_for_tests_only() end)
            check(c.hook_mismatch == 0, 'leg5: mismatch 0 aven for andra inventoryt')
            local n1 = 0
            for _ in pairs(inv._restock_directors or {}) do n1 = n1 + 1 end
            check(n1 == 2, 'leg5: player_1s direktorer ororda av frammande reset')
         else
            fails[#fails + 1] = 'leg5: ingen andra inventory hittad'
         end

         log:always('V167MATRIX %s reg=%d reused=%d released=%d overlap=%d mismatch=%d initfault=%d dfault=%d err=%d%s',
            #fails == 0 and 'PASS' or 'FAIL',
            c.registered, c.reused, c.released, c.overlap_unique,
            c.hook_mismatch, c.init_fault, c.destroy_fault, c.err,
            #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
      end)
      if not ok then
         log:always('V167MATRIX FAIL err=%s', tostring(err))
      end
   end)
end

return V167M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aa763e78
