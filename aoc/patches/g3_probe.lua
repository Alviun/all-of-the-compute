-- Diagnostic for mining destination recomputes that escape the gameloop gate.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('g3probe'))

local G3Probe = {}

local _c = {
   pub_calls = 0,       -- public calls through the delta path
   pub_suppressed = 0,  -- unchanged non-forced calls skipped by the gate
   pub_executed = 0,    -- calls that still perform a full recompute
   pub_forced = 0,      -- force_update=true; retained for completeness
   full_recomputes = 0, -- all _update_destination calls, including mine_point
}

function G3Probe.install(ctx)
   if ctx ~= 'server' then
      return
   end
   -- Preserve the config caller frame.
   local enabled = radiant.util.get_config('g3_probe', false)
   if enabled ~= true then
      return
   end

   local MiningZone = radiant.mods.require('stonehearth.components.mining_zone.mining_zone_component')
   assert(type(MiningZone.update_destination) == 'function', 'update_destination missing')
   assert(type(MiningZone._update_destination) == 'function', '_update_destination missing')
   assert(rawget(MiningZone, '_sperf_probe_old_update_destination') == nil, 'already probed')

   -- Measure public throttling without changing delegation.
   MiningZone._sperf_probe_old_update_destination = MiningZone.update_destination
   MiningZone.update_destination = function(self, force_update)
      local now = radiant.gamestate.now()
      local last = rawget(self, '_last_update')  -- Field used at mining_zone_component.lua:410/:438.
      local suppressed = (not force_update) and (last == now)
      _c.pub_calls = _c.pub_calls + 1
      if force_update then
         _c.pub_forced = _c.pub_forced + 1
      elseif suppressed then
         _c.pub_suppressed = _c.pub_suppressed + 1
      else
         _c.pub_executed = _c.pub_executed + 1
      end
      log:always('G3PROBE call zone=%s now=%s last=%s suppressed=%s forced=%s',
         tostring(self._entity and self._entity:get_id()), tostring(now),
         tostring(last), tostring(suppressed), tostring(force_update))
      return self:_sperf_probe_old_update_destination(force_update)
   end

   -- Count every full recompute, including direct mine-point calls.
   MiningZone._sperf_probe_old__update_destination = MiningZone._update_destination
   MiningZone._update_destination = function(self)
      _c.full_recomputes = _c.full_recomputes + 1
      return self:_sperf_probe_old__update_destination()
   end

   local function _summary(tag)
      log:always('G3PROBE %s pub_calls=%d executed=%d suppressed=%d forced=%d full_recomputes=%d',
         tag, _c.pub_calls, _c.pub_executed, _c.pub_suppressed, _c.pub_forced, _c.full_recomputes)
   end

   -- Snapshot counters at benchmark start for an exact window delta.
   local _c0 = nil
   local function _snap()
      local t = {}
      for k, v in pairs(_c) do t[k] = v end
      return t
   end

   -- Report cumulative totals every 60 seconds and once at benchmark end.
   local ticks = 0
   local done_reported = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf g3probe summary', 5000, function()
      if done_reported then
         return
      end
      ticks = ticks + 1
      if ticks % 12 == 0 then
         _summary('SUMMARY')
      end
      local sp = rawget(_G, 'aoc')
      if not _c0 and sp and sp.benchmark_window_t0 then
         _c0 = _snap()
      end
      if sp and sp.benchmark_done then
         done_reported = true
         _summary('FINAL')
         if _c0 then
            log:always('G3PROBE FINAL_WINDOW pub_calls=%d executed=%d suppressed=%d forced=%d full_recomputes=%d',
               _c.pub_calls - _c0.pub_calls, _c.pub_executed - _c0.pub_executed,
               _c.pub_suppressed - _c0.pub_suppressed, _c.pub_forced - _c0.pub_forced,
               _c.full_recomputes - _c0.full_recomputes)
         end
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)

   log:always('G3PROBE INSTALLED')
end

return G3Probe
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9557e6cd
