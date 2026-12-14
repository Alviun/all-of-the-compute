--[[
   V-952 read-only sleep census (gate v952_census, default off; server; no product change): where a citizen's time goes
   from "ready to sleep" to waking, in game seconds (gs; 3600 per game hour):
     ready    ACE GoToSleep:_rethink turns ready (goto_sleep_action.lua:69-133: sleepiness reached the threshold)
     bed      sleep_in_bed_adjacent:run starts (the citizen stands at its bed)
     asleep   the observer's started_sleeping_time (set inside run after the yawn, sleep_in_bed_adjacent_action.lua:16-29)
     woke     SleepinessObserver:finish_sleeping, with the desired duration (_sv.sleep_duration)
   Rows: V952SLEEP per finished sleep while the first 60 last (ready->bed, bed->asleep, slept, desired, short = woken
   before the desired duration); V952SSUM every 60 real seconds. Only finish_sleeping and the bed action's run are
   wrapped (V-568 pins the live start_sleeping); GoToSleep's _rethink is wrapped on ACE's goto_sleep base action.
]]

local V952C = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v952c'))
local _installed = false
local _c = { sleeps = 0, ready_to_bed = 0, bed_to_asleep = 0, slept = 0, desired = 0, short = 0, ground = 0, rows = 0,
   matched = 0, ready_max = 0, phantom = 0, phantom_rest = 0, prows = 0, unslept = 0, unslept_rest = 0, urows = 0 }
V952C.counters = _c
local _st = {}   -- citizen id -> { ready = gs, bed = gs }

local function now() return stonehearth.calendar:get_elapsed_time() end

local function _install()
   local f = radiant.mods.load_script('stonehearth:actions:goto_sleep')
   local GS = type(f) == 'table' and rawget(f, '_base_action')
   assert(type(GS) == 'table' and type(GS._rethink) == 'function', 'ACE GoToSleep._rethink missing')
   local old_rethink = GS._rethink
   GS._rethink = function(self, ...)
      local was = self._ready
      local r = { old_rethink(self, ...) }
      pcall(function()
         if not was and self._ready and self._entity and self._entity:is_valid() then
            local id = self._entity:get_id()
            local s = _st[id]
            if not s or not s.ready then _st[id] = { ready = now() } end
         end
      end)
      return unpack(r)
   end
   local Adj = radiant.mods.require('stonehearth.ai.actions.sleeping.sleep_in_bed_adjacent_action')
   assert(type(Adj) == 'table' and type(Adj.run) == 'function', 'SleepInBedAdjacent.run missing')
   local old_run = Adj.run
   Adj.run = function(self, ai, entity, args)
      pcall(function()
         local id = entity:get_id()
         local s = _st[id] or {}
         _st[id] = s
         s.bed = now()
      end)
      return old_run(self, ai, entity, args)
   end
   local SO = radiant.mods.require('stonehearth.ai.observers.sleepiness_observer')
   assert(type(SO) == 'table' and type(SO.finish_sleeping) == 'function', 'SleepinessObserver.finish_sleeping missing')
   local old_finish = SO.finish_sleeping
   SO.finish_sleeping = function(self, ...)
      local ph, un
      pcall(function()
         local e = self._sv.entity
         local a, want = self._sv.started_sleeping_time, self._sv.sleep_duration
         if not (e and e:is_valid()) then return end
         if not (a and want) then
            -- no start time: the citizen never slept, or V-958 cleared it after the last sleep; a stop without a sleep
            local er = e:get_component('stonehearth:expendable_resources')
            un = { id = e:get_id(), er = er, before = er and er:get_value('sleepiness') }
            return
         end
         local id = e:get_id()
         local s = _st[id] or {}
         local t = now()
         local slept = t - a
         _c.sleeps = _c.sleeps + 1
         _c.slept = _c.slept + slept
         _c.desired = _c.desired + want
         if slept < want - 1 then _c.short = _c.short + 1 end
         if not self._sv.bed then _c.ground = _c.ground + 1 end
         local r2b, b2a = -1, -1
         if s.ready and s.bed and s.bed >= s.ready then
            r2b = s.bed - s.ready
            _c.ready_to_bed = _c.ready_to_bed + r2b
            if r2b > _c.ready_max then _c.ready_max = r2b end
            _c.matched = _c.matched + 1
         end
         if s.bed and a >= s.bed then
            b2a = a - s.bed
            _c.bed_to_asleep = _c.bed_to_asleep + b2a
         end
         local asleep = self._sv.asleep == true
         if _c.rows < 60 then
            _c.rows = _c.rows + 1
            log:always('V952SLEEP citizen=%d ready_to_bed_gs=%.0f bed_to_asleep_gs=%.0f slept_gs=%.0f desired_gs=%.0f short=%d bed=%d asleep=%d',
               id, r2b, b2a, slept, want, (slept < want - 1) and 1 or 0, self._sv.bed and 1 or 0, asleep and 1 or 0)
         end
         -- ACE sets _sv.asleep in start_sleeping and clears it in finish_sleeping: without it this is a stop before
         -- the citizen fell asleep, measured from the previous sleep's start (never cleared)
         if not asleep then
            local er = e:get_component('stonehearth:expendable_resources')
            ph = { id = id, er = er, before = er and er:get_value('sleepiness'), gap = slept, want = want }
         end
         _st[id] = nil
      end)
      local r = { old_finish(self, ...) }
      if ph then
         pcall(function()
            local after = ph.er and ph.er:get_value('sleepiness')
            _c.phantom = _c.phantom + 1
            if ph.before and after then _c.phantom_rest = _c.phantom_rest + (ph.before - after) end
            if _c.prows < 40 then
               _c.prows = _c.prows + 1
               log:always('V952PHANTOM citizen=%d since_last_start_gs=%.0f desired_gs=%.0f sleepiness_before=%s after=%s',
                  ph.id, ph.gap, ph.want, tostring(ph.before), tostring(after))
            end
         end)
      end
      if un then
         pcall(function()
            local after = un.er and un.er:get_value('sleepiness')
            _c.unslept = _c.unslept + 1
            if un.before and after then _c.unslept_rest = _c.unslept_rest + (un.before - after) end
            if _c.urows < 40 then
               _c.urows = _c.urows + 1
               log:always('V952UNSLEPT citizen=%d sleepiness_before=%s after=%s', un.id, tostring(un.before), tostring(after))
            end
         end)
      end
      return unpack(r)
   end
   radiant.set_realtime_interval('aoc v952 sleep census', 60000, function()
      pcall(function()
         local n, m = math.max(1, _c.sleeps), math.max(1, _c.matched)
         log:always('V952SSUM sleeps=%d matched=%d ready_to_bed_mean_gs=%.0f ready_to_bed_max_gs=%.0f bed_to_asleep_mean_gs=%.0f slept_mean_gs=%.0f desired_mean_gs=%.0f short=%d ground=%d phantom=%d phantom_rest=%d unslept=%d unslept_rest=%d',
            _c.sleeps, _c.matched, _c.ready_to_bed / m, _c.ready_max, _c.bed_to_asleep / m, _c.slept / n, _c.desired / n, _c.short, _c.ground,
            _c.phantom, _c.phantom_rest, _c.unslept, _c.unslept_rest)
      end)
   end)
end

function V952C.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v952_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH v952_census %s', ok and 'INSTALLED (read-only: ready, bed, asleep and waking times per sleep)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V952C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d162104c
