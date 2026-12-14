--[[
   V-583 harness fixture (route aoc:drive_v583 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). One synchronous RPC on a disposable REAL TimeTracker controller (radiant:controllers:time_tracker,
   epoch 100) with its opt-in timer stats table set directly (no realtime dump interval); REAL native
   NonPersistentTimers through set_timer (repeating passed as false: the native constructor takes a bool, nil has no
   overload), fired by set_now:
     1. one timer due at 10, set_now(50): its first fire and the callback count
     2. a second timer due at 60, set_now(120): the second fire on the existing row
     3. a fresh tracker, a timer due at 150 in bucket 1, set_now(120): the first misfire on a new row
   plus explicit-amount calls on a plain table. The trackers and timers are dropped in the same RPC.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v583_cell'))

local function V()
   local m = require 'patches.v583_inc2d'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function row(stats)
   local key, r = next(stats)
   return key, r or {}
end

function CELL.run()
   local out = { ok_n = 0 }
   local Vm = V()
   out.fix_live_n = rawget(radiant, '_aoc_v583') == true and 1 or 0
   local c0 = Vm.counters.cell_rows
   local made = {}
   Vm._cell_active = true
   local ok, err = pcall(function()
      local tr = radiant.create_controller('radiant:controllers:time_tracker', 'v583 cell', 100)
      made[#made + 1] = tr
      tr._timer_stats = {}
      local n = 0
      made[#made + 1] = tr:set_timer('v583 cell a', 10, function() n = n + 1 end, false)
      tr:set_now(50)
      local key, r = row(tr._timer_stats)
      out.reason = tostring(key)
      out.first_fire = r.fire_count or -1
      out.callbacks_first = n
      made[#made + 1] = tr:set_timer('v583 cell b', 10, function() n = n + 1 end, false)
      tr:set_now(120)
      out.second_fire = r.fire_count or -1
      out.callbacks_second = n
      local tr2 = radiant.create_controller('radiant:controllers:time_tracker', 'v583 cell misfire', 100)
      made[#made + 1] = tr2
      tr2._timer_stats = {}
      made[#made + 1] = tr2:set_timer('v583 cell c', 150, function() n = n + 1 end, false)
      tr2:set_now(120)
      local _, r2 = row(tr2._timer_stats)
      out.first_misfire = r2.misfire_count or -1
      out.callbacks_misfire = n
      -- explicit amounts on a plain table
      local e = {}
      radiant.inc2d(e, 'z', 'k', 0); radiant.inc2d(e, 'n', 'k', -2); radiant.inc2d(e, 'f', 'k', 0.5); radiant.inc2d(e, 's', 'k', 7)
      out.explicit_ok_n = (e.z.k == 0 and e.n.k == -2 and e.f.k == 0.5 and e.s.k == 7) and 1 or 0
   end)
   Vm._cell_active = false
   out.cell_rows = Vm.counters.cell_rows - c0
   out.new_default_rows = Vm.counters.new_default_rows
   out.delivered = Vm.counters.delivered
   out.dropped = 0
   for i = #made, 1, -1 do
      if pcall(function() made[i]:destroy() end) then out.dropped = out.dropped + 1 end
   end
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V583CELL run ok=%d first_fire=%s second_fire=%s first_misfire=%s err=%s', out.ok_n, tostring(out.first_fire), tostring(out.second_fire), tostring(out.first_misfire), tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v583_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 24eb3f50
