--[[
   V-702 fix/control cell (route aoc:drive_v702 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). One synchronous RPC on disposable REAL TimeTracker controllers
   (radiant:controllers:time_tracker, epoch 10) with REAL native NonPersistentTimers through set_timer. The same script
   runs twice: through the live class's set_now (the V-702 replica when v702_fix is installed, stock otherwise) and
   through the pinned original called directly; both traces (fire order, now, callback effects, requeue, tracker state)
   must be identical. The script: one-shot timers in three buckets, an interval, a callback that destroys a later timer,
   one that adds a timer during dispatch, one that runs set_now on a second disposable tracker (cross-tracker
   nesting), and one walked once before it is due. No callback raises (an error would be a reported script error in the session). The fix module's cell
   flag is up for the RPC, so its frame reuse is booked as cell_reused, never as the product receipt.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v702_cell'))

local function _fix()
   local m = require 'patches.v702_dispatch'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function _script(set_now, out_trace)
   local made = {}
   local function T(s) out_trace[#out_trace + 1] = s end
   local function mk(name)
      local tr = radiant.create_controller('radiant:controllers:time_tracker', 'v702 cell ' .. name, 10)
      made[#made + 1] = tr
      return tr
   end
   local a, b = mk('a'), mk('b')
   local later
   a:set_timer('v702 a1', 5, function() T('a1') end, false)
   a:set_timer('v702 a2', 5, function() T('a2 destroys a5'); later:destroy() end, false)
   a:set_timer('v702 a3', 15, function() T('a3 adds a6'); a:set_timer('v702 a6', 1, function() T('a6') end, false) end, false)
   a:set_timer('v702 a4', 15, function() T('a4 nests b'); set_now(b, 40); T('a4 back') end, false)
   later = a:set_timer('v702 a5', 25, function() T('a5 must not fire') end, false)
   local n = 0
   a:set_timer('v702 a7', 10, function() n = n + 1; T('a7 #' .. n) end, true)
   -- bucket 2, not due when set_now(20) walks it and due at 31 (the V-702 addendum's not-due visit)
   a:set_timer('v702 a8', 28, function() T('a8') end, false)
   b:set_timer('v702 b1', 3, function() T('b1') end, false)
   b:set_timer('v702 b2', 30, function() T('b2') end, false)
   local function state(tr)
      local sv = tr._sv
      local q = 0
      for _, bucket in pairs(sv._buckets) do q = q + #bucket end
      return string.format('now=%s lbp=%s q=%d next=%s bpi=%.6f', tostring(sv._now), tostring(sv._last_bucket_processed), q,
         tostring(sv._next_timers ~= nil), sv._buckets_per_interval)
   end
   for _, now in ipairs({ 6, 20, 31, 55 }) do
      set_now(a, now)
      T('a@' .. now .. ' ' .. state(a) .. ' | b ' .. state(b))
   end
   return made
end

function CELL.run()
   local out = { ok_n = 0 }
   local F = _fix()
   local d = F._debug()
   local gs = type(radiant._sv) == 'table' and radiant._sv.game_state_time_tracker or nil
   local TT = gs and getmetatable(gs) or nil
   out.live_is_fix_n = (type(TT) == 'table' and rawget(TT, 'set_now') == F._set_now) and 1 or 0
   local orig = d.orig or (type(TT) == 'table' and rawget(TT, 'set_now'))
   local c0 = { fallback = F.counters.fallback, cell_reused = F.counters.cell_reused, delivered = F.counters.delivered,
                not_due = F.counters.not_due or 0 }
   local made = {}
   F._cell_active = true
   local ok, err = pcall(function()
      assert(type(orig) == 'function', 'no original set_now')
      local live, ref = {}, {}
      local m1 = _script(function(tr, now) return tr:set_now(now) end, live)
      local m2 = _script(function(tr, now) return orig(tr, now) end, ref)
      for _, m in ipairs({ m1, m2 }) do for _, x in ipairs(m) do made[#made + 1] = x end end
      local a, b = table.concat(live, ' ; '), table.concat(ref, ' ; ')
      out.lines = #live
      out.identical_n = (a == b) and 1 or 0
      out.trace = a:sub(1, 600)
      if a ~= b then out.ref = b:sub(1, 600) end
      out.fired_a5_n = a:find('a5 must not fire', 1, true) and 1 or 0
   end)
   F._cell_active = false
   local d2 = F._debug()
   out.free = d2.orig ~= nil and d2.free or -1   -- -1: the fix never armed
   out.frames_total = F.FRAMES
   out.d_fallback = F.counters.fallback - c0.fallback
   out.d_cell_reused = F.counters.cell_reused - c0.cell_reused
   out.d_delivered = F.counters.delivered - c0.delivered
   out.d_not_due = (F.counters.not_due or 0) - c0.not_due   -- addendum 2026-12-09: timers listed again without a second is_active
   out.delivered = F.counters.delivered
   out.always = d2.always == nil and -1 or (d2.always and 1 or 0)
   out.dropped = 0
   for i = #made, 1, -1 do
      if pcall(function() made[i]:destroy() end) then out.dropped = out.dropped + 1 end
   end
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V702CELL run ok=%d live_is_fix=%d identical=%s lines=%s free=%s cell_reused=+%d fallback=+%d err=%s', out.ok_n,
      out.live_is_fix_n, tostring(out.identical_n), tostring(out.lines), tostring(out.free), out.d_cell_reused, out.d_fallback, tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v702_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e5b42f80
