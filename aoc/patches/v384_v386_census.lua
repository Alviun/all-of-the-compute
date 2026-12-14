--[[
   V-384 / V-386 censuses (gates v384_census client / v386_census
   server, default OFF). Read-only; stock bodies untouched.

   V-384 (client): the new-world path can run _monitor_time twice and
   overwrite the single _clock_trace handle without destroying the
   first (sound_service.lua:60-85 + the game_screen re-entry; destroy
   :40-58 never rips the clock handle). Count creates, overwrites
   (= the leak) and whether a handle existed at overwrite time.

   V-386 (server): generate_start_location_command answers without
   pending state and every generate_tiles spawns a new background task
   while _run_async overwrites the single _job
   (world_generation_service.lua:477-483). Count command entries,
   overlapping in-flight commands and _job overwrites while a previous
   job handle exists.
]]

local VWG = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v384v386'))
local _installed_c = false
local _installed_s = false
local _c = {
   -- v384
   monitor_calls = 0, clock_creates = 0, clock_overwrites = 0,
   -- v386
   gen_cmds = 0, gen_overlaps = 0, job_sets = 0, job_overwrites = 0,
   err = 0,
}
VWG.counters = _c

local _gen_inflight = 0

local function _install_v384()
   local Sound = radiant.mods.require('stonehearth.services.client.sound.sound_service')
   assert(type(Sound) == 'table', 'Sound saknas')
   assert(rawget(Sound, '_sperf_v384') == nil, 'already censused')
   local old = Sound._monitor_time
   assert(type(old) == 'function', '_monitor_time saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('sound_service', 1, true)
      and d.linedefined == 76 and d.lastlinedefined == 86,
      '_monitor_time driftad: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   Sound._sperf_v384 = true
   -- The handle is assigned inside an ASYNC .done() callback, so both
   -- the call site and any polling watcher can miss the overwrite (two
   -- responses can land between two polls -- mega-J saw calls=2 but
   -- only one distinct handle). This is a line-locked census REPLICA
   -- of the 11-line stock body (sound_service.lua:76-86, asserted
   -- above): identical calls, identical trace and callback, with the
   -- assignment itself counted. Behaviour is unchanged.
   Sound._monitor_time = function(self)
      _c.monitor_calls = _c.monitor_calls + 1
      _radiant.call('stonehearth:get_clock_object')
         :done(function(o)
               local clock = o.clock_object
               pcall(function()
                  _c.clock_creates = _c.clock_creates + 1
                  if self._clock_trace ~= nil then
                     -- The stock line below overwrites a LIVE handle
                     -- that nothing destroys: the leak V-384 claims.
                     _c.clock_overwrites = _c.clock_overwrites + 1
                     log:always('V384CENSUS OVERWRITE: levande clockhandle skrivs over (%d totalt)',
                        _c.clock_overwrites)
                  end
               end)
               self._clock_trace = clock:trace('music service')
                                          :on_changed(function()
                                                self:_on_time_changed(clock:get_data())
                                             end)
                                          :push_object_state()
            end)
   end
end

local function _install_v386()
   local GC = radiant.mods.require('stonehearth.services.server.game_creation.game_creation_service')
   assert(type(GC) == 'table', 'GameCreationService saknas')
   assert(rawget(GC, '_sperf_v386') == nil, 'already censused')
   local gcmd = GC.generate_start_location_command
   assert(type(gcmd) == 'function', 'generate_start_location_command saknas')
   GC._sperf_v386 = true
   GC.generate_start_location_command = function(self, ...)
      pcall(function()
         _c.gen_cmds = _c.gen_cmds + 1
         if _gen_inflight > 0 then
            _c.gen_overlaps = _c.gen_overlaps + 1
            log:always('V386CENSUS OVERLAP: generate_start_location under aktiv generation (%d totalt)',
               _c.gen_overlaps)
         end
         _gen_inflight = _gen_inflight + 1
         -- The command answers immediately; in-flight ends when the
         -- job field settles. Decay the marker on a bounded timer as
         -- the observable proxy for the async window.
         radiant.set_realtime_timer('sperf v386 window', 30000, function()
            _gen_inflight = math.max(0, _gen_inflight - 1)
         end)
      end)
      return gcmd(self, ...)
   end

   local WG = radiant.mods.require('stonehearth.services.server.world_generation.world_generation_service')
   assert(type(WG) == 'table', 'WorldGenerationService saknas')
   local ra = WG._run_async
   assert(type(ra) == 'function', '_run_async saknas')
   local dr = debug.getinfo(ra, 'S')
   assert(dr.short_src:find('world_generation_service', 1, true)
      and dr.linedefined == 477 and dr.lastlinedefined == 483,
      '_run_async driftad: ' .. tostring(dr.linedefined))
   WG._run_async = function(self, ...)
      pcall(function()
         _c.job_sets = _c.job_sets + 1
         if self._async and self._job ~= nil then
            _c.job_overwrites = _c.job_overwrites + 1
            log:always('V386CENSUS JOB-OVERWRITE: _job levde vid ny _run_async (%d totalt)',
               _c.job_overwrites)
         end
      end)
      return ra(self, ...)
   end
end

-- Silence is not disproof (CLAUDE.md): publish the counters on a
-- recurring line so a zero-overwrite run is EVIDENCE, not an absence.
local function _summary(tag)
   log:always('%s monitor_calls=%d distinct_handles=%d overwrites=%d gen_cmds=%d gen_overlaps=%d job_sets=%d job_overwrites=%d',
      tag, _c.monitor_calls, _c.clock_creates, _c.clock_overwrites,
      _c.gen_cmds, _c.gen_overlaps, _c.job_sets, _c.job_overwrites)
end

function VWG.install(ctx)
   if ctx == 'client' and not _installed_c then
      _installed_c = true
      if radiant.util.get_config('v384_census', false) == true then
         local ok, err = pcall(_install_v384)
         log:always('PATCH v384_census %s%s',
            ok and 'INSTALLED (clocktrace-overwritecensus)' or 'SKIPPED',
            ok and '' or (' err=' .. tostring(err)))
         if ok then
            radiant.set_realtime_interval('v384 census summary', 60000, function()
               _summary('V384CENSUS SUMMARY')
            end)
         end
      end
      return
   end
   if ctx == 'server' and not _installed_s then
      _installed_s = true
      if radiant.util.get_config('v386_census', false) == true then
         local ok, err = pcall(_install_v386)
         log:always('PATCH v386_census %s%s',
            ok and 'INSTALLED (worldgen inflight/job-overwritecensus)' or 'SKIPPED',
            ok and '' or (' err=' .. tostring(err)))
         if ok then
            pcall(function()
               require('lib.perf_counters').register('v386', _c)
            end)
            radiant.set_realtime_interval('v386 census summary', 60000, function()
               _summary('V386CENSUS SUMMARY')
            end)
         end
      end
   end
end

return VWG
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 95b98b64
