--[[
   V-622 host cell on demand (route aoc:drive_v622 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). Two REAL WorkerPermitManager instances (the live
   class, the real calendar timers, a disposable transient entity as the project so the shipped
   reconsider call has a real target) with four slots each, filled by four worker ids: worker A
   finishes (end_working arms the four-second grace timer), then an outsider is denied before the
   deadline -- through is_work_available on the first manager and begin_working on the second.
     setup    builds both, records whether an expire timer exists after each denial
     result   after the grace passed WITHOUT any further call: whether A's permit expired by the
              timer's own callback (fix: the re-armed timer fires with now == deadline and the
              replica's <= releases it -- G-914 oracle: permits released by that sweep, the wake
              transition, now/deadline at nanosecond print precision) or is still stale (control);
              then the outsider's own query (its sweep releases the stale permit in the control
              leg -- the caller, not a wake) and the module counters
     cleanup  destroys both managers (stops timers) and the transient entity
   No AI, no mining zone: the permit manager is the exact stock seam and the calendar timer the
   real wake mechanism.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local SLOTS = 4

local fx = {}

local function _worker(id)
   return { get_id = function() return id end }
end

local function _fill(m, base)
   local granted = 0
   for i = 1, SLOTS do
      if m:begin_working(_worker(base + i)) == true then granted = granted + 1 end
   end
   return granted
end

function CELL.setup()
   local V = require 'patches.v622_permitwake'
   -- The cell flag is raised only around the cell's own two denied calls: the village's mining
   -- zones query their managers all the time and must keep their natural provenance.
   local ok, r = pcall(function()
      local out = {}
      local WPM = radiant.mods.require('stonehearth.lib.worker.worker_permit_manager')
      local d = debug.getinfo(WPM.is_work_available, 'S')
      out.wrapper_n = d.short_src:find('v622_permitwake', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('worker_permit_manager', 1, true) and 1 or 0
      local project = radiant.entities.create_entity('stonehearth:object:transient', { debug_text = 'aoc v622 cell project' })
      fx.project = project
      pcall(function() radiant.terrain.place_entity_at_exact_location(project, Point3(0, 0, 0)) end)
      out.grace_game_s = stonehearth.calendar:realtime_to_game_seconds(4)
      -- Query branch. The instance's sweep is observed (harness only): when the timer callback
      -- runs, the calendar `now` it compares against and the valid count it returns are recorded,
      -- so an exact now == deadline fire (strict "< now" in :36 expires nothing) is visible.
      local m1 = WPM(project, SLOTS)
      fx.m1 = m1
      local function observe(m, tag)
         local real_sweep = m._expire_work_permits
         m.sweeps = {}
         m._expire_work_permits = function(self)
            local now = stonehearth.calendar:get_elapsed_time()
            local valid, old = real_sweep(self)
            self.sweeps[#self.sweeps + 1] = { now = now, valid = valid, old = old }
            return valid, old
         end
      end
      observe(m1, 'm1')
      out.m1_granted = _fill(m1, 900100)
      m1:end_working(_worker(900101))
      out.m1_timer_after_end = m1._expire_timer and 1 or 0
      out.m1_permit_a_expire = m1._work_permits[900101] and m1._work_permits[900101].expire_time or -1
      out.m1_query_now = stonehearth.calendar:get_elapsed_time()
      fx.m1_a_expire = out.m1_permit_a_expire
      V._cell_active = true
      out.m1_query = m1:is_work_available(_worker(900199)) and 1 or 0
      V._cell_active = false
      out.m1_timer_after_query = m1._expire_timer and 1 or 0
      -- Acquire branch.
      local m2 = WPM(project, SLOTS)
      fx.m2 = m2
      observe(m2, 'm2')
      out.game_speed_step = nil
      pcall(function() out.game_speed = stonehearth.game_speed:get_game_speed() end)
      out.m2_granted = _fill(m2, 900200)
      m2:end_working(_worker(900201))
      out.m2_timer_after_end = m2._expire_timer and 1 or 0
      fx.m2_a_expire = m2._work_permits[900201] and m2._work_permits[900201].expire_time or -1
      V._cell_active = true
      out.m2_acquire = m2:begin_working(_worker(900299)) and 1 or 0
      V._cell_active = false
      out.m2_timer_after_acquire = m2._expire_timer and 1 or 0
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.result()
   local V = require 'patches.v622_permitwake'
   local ok, r = pcall(function()
      local out = { now = stonehearth.calendar:get_elapsed_time() }
      -- Read the tables directly: any manager call would itself run the sweep.
      out.m1_permit_a_present = (fx.m1 and fx.m1._work_permits[900101]) and 1 or 0
      out.m2_permit_a_present = (fx.m2 and fx.m2._work_permits[900201]) and 1 or 0
      out.m1_timer_now = (fx.m1 and fx.m1._expire_timer) and 1 or 0
      out.m2_timer_now = (fx.m2 and fx.m2._expire_timer) and 1 or 0
      out.m1_permits_n = 0
      for _ in pairs(fx.m1 and fx.m1._work_permits or {}) do out.m1_permits_n = out.m1_permits_n + 1 end
      -- The sweeps the timer callbacks ran after setup (setup's own sweeps are the first three per
      -- manager: fill's last acquire, end_working, the denied call).
      for _, k in ipairs({ 'm1', 'm2' }) do
         local m = fx[k]
         local sw = m and m.sweeps or {}
         out[k .. '_sweeps_total'] = #sw
         local late = sw[#sw]
         if #sw > 6 and late then
            -- Sweeps 1-6 are setup's own (four acquires, end_working, the denied call); the
            -- seventh is the timer callback.
            out[k .. '_timer_sweep_now'] = late.now
            out[k .. '_timer_sweep_now_str'] = string.format('%.9f', late.now)
            out[k .. '_timer_sweep_valid'] = late.valid
            -- G-914 oracles: how many permits that sweep released and whether it was the
            -- "maxed out -> available" wake that reconsiders the project.
            out[k .. '_timer_sweep_expired'] = (late.old or 0) - (late.valid or 0)
            out[k .. '_timer_sweep_released_wake'] = ((late.old or 0) == SLOTS and (late.valid or 0) < SLOTS) and 1 or 0
            local a_expire = fx[k .. '_a_expire'] or -1
            out[k .. '_a_expire'] = a_expire
            out[k .. '_a_expire_str'] = string.format('%.9f', a_expire)
            if a_expire and a_expire > 0 then
               out[k .. '_fire_minus_expire'] = late.now - a_expire
               out[k .. '_fire_minus_expire_str'] = string.format('%.9f', late.now - a_expire)
               out[k .. '_fire_equals_expire'] = (late.now == a_expire) and 1 or 0
               out[k .. '_fire_before_or_at_expire'] = (late.now <= a_expire) and 1 or 0
            end
         else
            out[k .. '_timer_sweep_now'] = -1
         end
      end
      out.now_str = string.format('%.9f', out.now)
      -- The admission oracle, read AFTER the presence fields above: the call sweeps on its own,
      -- so the control leg's stale permit is released here by the caller, not by any wake.
      V._cell_active = true
      out.m1_outsider_admitted_after = (fx.m1 and fx.m1:is_work_available(_worker(900199))) and 1 or 0
      out.m2_outsider_admitted_after = (fx.m2 and fx.m2:is_work_available(_worker(900299))) and 1 or 0
      V._cell_active = false
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   local c = V.counters
   r.ok = true; r.ok_n = 1
   r.queries = c.queries; r.acquires = c.acquires; r.denied = c.denied; r.rearmed = c.rearmed
   r.cell_rearmed = c.cell_rearmed; r.no_future_expiry = c.no_future_expiry; r.already_armed = c.already_armed
   r.delivered = c.delivered; r.delegated_mp = c.delegated_mp
   r.sweeps = c.sweeps or 0; r.boundary_expiries = c.boundary_expiries or 0; r.cell_boundary_expiries = c.cell_boundary_expiries or 0
   return r
end

function CELL.cleanup()
   local V = require 'patches.v622_permitwake'
   local out = { destroyed_n = 0 }
   for _, k in ipairs({ 'm1', 'm2' }) do
      local m = fx[k]
      if m then
         local okd = pcall(function() m:destroy() end)
         if okd then out.destroyed_n = out.destroyed_n + 1 end
      end
   end
   pcall(function()
      if fx.project and fx.project:is_valid() then
         radiant.entities.destroy_entity(fx.project)
         if not fx.project:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
      end
   end)
   fx = {}
   V._cell_active = false
   out.ok = true; out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local fn = cmd and CELL[cmd]
   assert(cmd ~= 'drive' and type(fn) == 'function', 'unknown command')
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fec6db55
