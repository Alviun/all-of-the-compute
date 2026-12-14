--[[
   V-398 crafted-output storage scan TELEMETRY (gate v398_probe,
   default OFF). No product fix is approved: stock's pairs order plus
   the short-circuit can pick the first valid storage inside the
   radius, and output crates are weighted separately, so a spatial
   index is not automatically lossless. The sanctioned step is
   telemetry only.

   Carrier: CraftItemsOrchestrator empties the craft pack one item at
   a time (craft_items_orchestrator.lua:84-119) and ACE's live
   WaitForClosestStorageSpace walks get_all_public_storage() testing
   component/public/hidden/full/output-bin/filter/distance for every
   candidate until its short-circuit gate hits
   (ace_wait_for_closest_storage_space.lua:7-83).

   G-529 rebuild. The first form was rejected and none of its numbers
   may be used: it walked pairs(storage) a SECOND time and reported
   the whole population instead of stock's real num_checked after the
   short-circuit, never wrote short_circuit, read the outcome from
   self._destination/_storage although ACE only calls
   self._ai:set_think_output, folded its own extra scan and a second
   inventory fetch into the wall figure, and owned no handle for its
   reporter.

   This is a line-guarded replica of the stock body where every
   counter is incremented INSIDE the single stock-ordered loop:
     * checked     -- stock's own num_checked (candidates actually tested)
     * passes      -- candidates that satisfied the storage predicate
     * short_circuit / exhausted -- which way the loop ended
     * chose / none -- taken from the think-output the body itself sets
     * winner_swaps -- how often the local winner changed
     * distance sum/max over passing candidates
     * wall_us     -- the body's own duration, nothing else
   Values are published through the existing PerfCounters registry;
   there is no separate reporter timer.
]]

local V398 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v398'))
local _installed = false
local _c = { calls = 0, checked = 0, checked_max = 0, passes = 0,
             short_circuit = 0, exhausted = 0,
             chose = 0, none = 0, winner_swaps = 0,
             dist_sum = 0, dist_max = 0,
             wall_s = 0, wall_s_max = 0, timed = 0, err = 0 }
V398.counters = _c

-- A/A calibration arm (gate v398_calib): the STOCK body, untouched,
-- timed with the same clock and the same accounting as the replica.
-- Its wall is what the replica's wall must be compared against before
-- any wall number from this ID is quoted (G-530).
local _a = { calls = 0, wall_s = 0, wall_s_max = 0, timed = 0, err = 0 }
V398.calibration = _a

-- Threshold reporting. A world-ready row alone always reads zero,
-- because it runs before any natural crafting traffic. Both arms use
-- the SAME threshold so their series stay directly comparable.
local _report_at = 0
local _a_next, _a_rows = 0, 0
local _p_next, _p_rows = 0, 0

-- G-535 timing rule: radiant.get_realtime is frame-cached, so per-call
-- microsecond flooring produced a wall of zeros that read as "free" when
-- it actually meant "unmeasured". Pick the calibrated clock once,
-- accumulate RAW second deltas, and convert only at report time. No
-- qualifying clock means no timing at all and clock=none in the row.
local _clock, _clock_name = nil, 'none'
local function _pick_clock()
   local ok = pcall(function()
      local SP = require 'lib.sub_profiler'
      local now, name = SP.pick_clock()
      if now then _clock, _clock_name = now, name end
   end)
   if not ok then _clock, _clock_name = nil, 'none' end
end

local function _install_calibration()
   -- G-535: this used to require the ACE SOURCE module. ACE's
   -- radiant.mixin COPIES the method into the live class, so a later
   -- overwrite of the source module never reaches a running action --
   -- 25 crafts with zero probe calls was a seam error, not an absent
   -- carrier. Wrap the LIVE class; the body guard below still requires
   -- the ACE body, which is what proves the mixin is in place.
   local W = radiant.mods.require('stonehearth.ai.actions.wait_for_closest_storage_space')
   assert(type(W) == 'table', 'AceWaitForClosestStorageSpace missing')
   assert(rawget(W, '_sperf_v398') == nil, 'calibration cannot share the seam with the replica')
   assert(rawget(W, '_sperf_v398_calib') == nil, 'already calibrating')
   local old = W.start_thinking
   assert(type(old) == 'function', 'start_thinking missing')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('ace_wait_for_closest_storage_space', 1, true)
      and d.linedefined == 7 and d.lastlinedefined == 83,
      'start_thinking drifted: ' .. tostring(d.linedefined) .. '-'
         .. tostring(d.lastlinedefined))
   W._sperf_v398_calib = true

   W.start_thinking = function(self, ai, entity, args)
      local t0 = _clock and _clock() or nil
      local r = old(self, ai, entity, args)
      local ds = t0 and (_clock() - t0) or nil
      local ok = pcall(function()
         _a.calls = _a.calls + 1
         if ds then
            _a.wall_s = _a.wall_s + ds
            if ds > _a.wall_s_max then _a.wall_s_max = ds end
            _a.timed = _a.timed + 1
         end
         if _report_at > 0 and _a.calls >= _a_next and _a_rows < 8 then
            _a_rows = _a_rows + 1
            _a_next = _a.calls + _report_at
            log:always('V398CALIB SUMMARY#%d calls=%d clock=' .. _clock_name .. ' timed=%d wall_us=%d wall_us_max=%d err=%d',
               _a_rows, _a.calls, _a.timed,
               math.floor(_a.wall_s * 1000000 + 0.5), math.floor(_a.wall_s_max * 1000000 + 0.5), _a.err)
         end
      end)
      if not ok then _a.err = _a.err + 1 end
      return r
   end

   -- FINAL row (the V-402/V-413 lesson): threshold rows go quiet
   -- between thresholds and the BASELINE fires before any traffic, so
   -- a short run reported nothing. The completion hook always reports
   -- the true totals.
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      log:always('V398CALIB FINAL calls=%d clock=' .. _clock_name .. ' timed=%d wall_us=%d wall_us_max=%d err=%d',
         _a.calls, _a.timed,
         math.floor(_a.wall_s * 1000000 + 0.5),
         math.floor(_a.wall_s_max * 1000000 + 0.5), _a.err)
   end)

   log:always('PATCH v398_calib INSTALLED (stock body untouched; A/A wall reference for the replica)')
end

local function _install()
   -- G-535: this used to require the ACE SOURCE module. ACE's
   -- radiant.mixin COPIES the method into the live class, so a later
   -- overwrite of the source module never reaches a running action --
   -- 25 crafts with zero probe calls was a seam error, not an absent
   -- carrier. Wrap the LIVE class; the body guard below still requires
   -- the ACE body, which is what proves the mixin is in place.
   local W = radiant.mods.require('stonehearth.ai.actions.wait_for_closest_storage_space')
   assert(type(W) == 'table', 'AceWaitForClosestStorageSpace missing')
   assert(rawget(W, '_sperf_v398') == nil, 'already probed')
   local old = W.start_thinking
   assert(type(old) == 'function', 'start_thinking missing')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('ace_wait_for_closest_storage_space', 1, true)
      and d.linedefined == 7 and d.lastlinedefined == 83,
      'start_thinking drifted: ' .. tostring(d.linedefined) .. '-'
         .. tostring(d.lastlinedefined))
   W._sperf_v398 = true

   -- Line-locked replica of :7-83. Behaviour is verbatim stock: same
   -- predicate, same pairs walk, same output crate divided by two, same
   -- short-circuit break, same think-output. Only counters are added.
   W.start_thinking = function(self, ai, entity, args)
      -- Same raw clock and same accounting as the calibration arm
      -- (G-535/prio 7): radiant.get_realtime is frame-cached, so the
      -- replica's per-call flooring read zero while the calibration
      -- read host-us -- the two walls were never comparable. Raw
      -- SECOND deltas accumulate; conversion happens only at report.
      local t0 = _clock and _clock() or nil
      _c.calls = _c.calls + 1

      self._ai = ai
      local job = entity:get_component('stonehearth:job')
      local job_desc_path = job and job:get_current_job_description_path()
      local job_data = job_desc_path and radiant.resources.load_json(job_desc_path)
      local job_id = job_data and job_data.job_id

      local num_checked = 0
      local check_storage = function(storage_entity)
            num_checked = num_checked + 1
            local storage_component = storage_entity:get_component('stonehearth:storage')
            if storage_component and storage_component:is_public() and not storage_component:is_hidden() and not storage_component:is_full() and
                  (storage_component:is_output_bin_for_crafter(job_id) or storage_component:passes(args.item)) then
               return storage_component
            end
         end

      local shortest_distance
      local closest_storage
      local short_circuit_distance = stonehearth.constants.inventory.MAX_INSIGNIFICANT_PATH_LENGTH
      local storage = stonehearth.inventory:get_inventory(radiant.entities.get_player_id(entity))
                                                   :get_all_public_storage()

      local broke_early = false
      for id, storage_entity in pairs(storage) do
         local storage_component = check_storage(storage_entity)
         if storage_component then
            _c.passes = _c.passes + 1
            local distance_between = radiant.entities.distance_between(entity, storage_entity)

            if storage_component:get_type() == 'output_crate' then
               distance_between = distance_between / 2
            end

            _c.dist_sum = _c.dist_sum + distance_between
            if distance_between > _c.dist_max then _c.dist_max = distance_between end

            if not closest_storage or distance_between < shortest_distance then
               closest_storage = storage_entity
               shortest_distance = distance_between
               _c.winner_swaps = _c.winner_swaps + 1

               if shortest_distance <= short_circuit_distance then
                  broke_early = true
                  break
               end
            end
         end
      end

      if closest_storage then
         log:debug('%s settled for storage %s after %s checked entities', entity, closest_storage, num_checked)
         self._ai:set_think_output({
            storage = closest_storage
         })
      else
         log:debug('%s couldn\'t find storage for %s! checked %s entities', entity, args.item, num_checked)
      end

      -- Ledger, from values the body itself produced.
      local okC = pcall(function()
         _c.checked = _c.checked + num_checked
         if num_checked > _c.checked_max then _c.checked_max = num_checked end
         if broke_early then
            _c.short_circuit = _c.short_circuit + 1
         else
            _c.exhausted = _c.exhausted + 1
         end
         if closest_storage then _c.chose = _c.chose + 1 else _c.none = _c.none + 1 end
         local ds = t0 and (_clock() - t0) or nil
         if ds then
            _c.wall_s = _c.wall_s + ds
            if ds > _c.wall_s_max then _c.wall_s_max = ds end
            _c.timed = _c.timed + 1
         end
         if _report_at > 0 and _c.calls >= _p_next and _p_rows < 8 then
            _p_rows = _p_rows + 1
            _p_next = _c.calls + _report_at
            log:always('V398PROBE SUMMARY#%d calls=%d clock=' .. _clock_name .. ' timed=%d checked=%d checked_max=%d passes=%d short_circuit=%d exhausted=%d chose=%d none=%d swaps=%d dist_sum=%.1f dist_max=%.1f wall_us=%d wall_us_max=%d err=%d',
               _p_rows, _c.calls, _c.timed, _c.checked, _c.checked_max, _c.passes,
               _c.short_circuit, _c.exhausted, _c.chose, _c.none,
               _c.winner_swaps, _c.dist_sum, _c.dist_max,
               math.floor(_c.wall_s * 1000000 + 0.5),
               math.floor(_c.wall_s_max * 1000000 + 0.5), _c.err)
         end
      end)
      if not okC then _c.err = _c.err + 1 end
   end

   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      log:always('V398PROBE FINAL calls=%d clock=' .. _clock_name .. ' timed=%d checked=%d passes=%d short_circuit=%d exhausted=%d chose=%d none=%d swaps=%d wall_us=%d wall_us_max=%d err=%d',
         _c.calls, _c.timed, _c.checked, _c.passes, _c.short_circuit,
         _c.exhausted, _c.chose, _c.none, _c.winner_swaps,
         math.floor(_c.wall_s * 1000000 + 0.5),
         math.floor(_c.wall_s_max * 1000000 + 0.5), _c.err)
   end)

   log:always('PATCH v398_probe INSTALLED (line-guarded replica; counters inside the single stock-ordered loop, published via PerfCounters)')
end

function V398.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want_probe = radiant.util.get_config('v398_probe', false) == true
   _report_at = tonumber(radiant.util.get_config('v398_report_at', 10)) or 10
   _pick_clock()
   _a_next, _p_next = _report_at, _report_at
   local want_calib = radiant.util.get_config('v398_calib', false) == true

   -- Both arms own the same seam, so only one may install. The
   -- calibration measures stock, so it is refused when the replica is
   -- in place.
   if want_calib and want_probe then
      log:always('PATCH v398_calib SKIPPED (the replica owns the seam; A/A must measure stock)')
   elseif want_calib then
      local okc, errc = pcall(_install_calibration)
      if not okc then
         log:always('PATCH v398_calib SKIPPED err=' .. tostring(errc))
      else
         pcall(function()
            local PC = require 'lib.perf_counters'
            PC.register('v398_calib', _a)
         end)
         local function dump()
            log:always('V398CALIB BASELINE calls=%d wall_us=%d err=%d clock=' .. _clock_name .. ' report_at=' .. _report_at .. ' ',
               _a.calls, math.floor(_a.wall_s * 1000000 + 0.5), _a.err)
         end
         radiant.events.listen_once(radiant, 'radiant:new_game', dump)
         radiant.events.listen_once(radiant, 'radiant:game_loaded', dump)
      end
   end

   if not want_probe then
      log:always('PATCH v398_probe SKIPPED (gate off; telemetry-only probe)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v398_probe SKIPPED err=' .. tostring(err))
      return
   end
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v398', _c)
   end)
   local function dump()
      log:always('V398PROBE BASELINE calls=%d clock=' .. _clock_name .. ' checked=%d checked_max=%d passes=%d short_circuit=%d exhausted=%d chose=%d none=%d swaps=%d dist_sum=%.1f dist_max=%.1f wall_us=%d wall_us_max=%d err=%d',
         _c.calls, _c.checked, _c.checked_max, _c.passes,
         _c.short_circuit, _c.exhausted, _c.chose, _c.none,
         _c.winner_swaps, _c.dist_sum, _c.dist_max,
         math.floor(_c.wall_s * 1000000 + 0.5),
         math.floor(_c.wall_s_max * 1000000 + 0.5), _c.err)
   end
   radiant.events.listen_once(radiant, 'radiant:new_game', dump)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', dump)
end

return V398
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 996fc253
