--[[
   V-408 water height rebuilds unchanged WaterSignal geometry
   (gate v408_census, default OFF). CENSUS ONLY -- no behaviour change.

   Why census first rather than the contract's fix: the height-only
   reuse rests on _region_changed being set at EVERY geometric write,
   and that does not hold locally. _move_to_new_origin
   (ace_water_component.lua:540-570) translates both the region and
   the top layer without setting the flag -- it is caught only
   indirectly, through _location -- and _recalculate_top_layer
   (:602-613) modifies the top layer with no flag of its own,
   depending on each caller to set one. A fix keyed on that flag is
   therefore not provably fail-closed, so this measures the carrier
   first, exactly as the V-407 precedent requires.

   What it records, all from stock's own guarded branches:
     * check_changed calls, split by WHY they fired: region flag,
       height only, location only, or override;
     * how many of those height-only pulses survived
       was_changed_since_signal() and became real signal work;
     * per _get_chunks call, the region AREA the whole-region translate
       and decomposition are paid on, plus the resulting chunk count;
     * the wall of the stock signal pass itself.
   Stock bodies run untouched and exactly once per call.

   Reading the rows: chunk_calls without passes means the chunk work
   came from signal registration rather than a hydrology tick, and
   check_changed=0 with a non-zero area means the world has water
   signals but no water level changed during the window. That is a
   zero-carrier boot, not a defect -- this ID needs a pumped lake.
]]

local Clock = require 'lib.host_clock'

local V408 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v408'))
local _installed = false
local _c = {
   -- check_changed, by cause (mutually exclusive, decided before stock)
   cc_calls = 0, cc_override = 0, cc_region = 0, cc_height_only = 0,
   cc_location = 0, cc_unchanged = 0, cc_unknown = 0,
   -- how many queued pulses became real signal work, attributed to the
   -- cause that queued them
   upgraded = 0, dropped = 0,
   upgraded_height_only = 0, upgraded_region = 0, upgraded_location = 0,
   upgraded_override = 0, upgraded_mixed = 0, upgraded_unattributed = 0,
   dropped_height_only = 0, dropped_mixed = 0, dropped_other = 0,
   dropped_unattributed = 0,
   cause_merges = 0, consumed_by_reset = 0,
   -- signal pass cost carrier
   passes = 0, region_area_sum = 0, region_area_max = 0,
   chunk_calls = 0, chunks_sum = 0, chunks_max = 0,
   pass_us = 0, pass_us_max = 0,
   seam_aoc_reset = 0, err = 0,
}
V408.counters = _c

-- PENDING causes per component, weak-keyed so a destroyed water
-- component drops out on its own.
--
-- G-532: a single "last cause" was wrong twice over. Several
-- check_changed calls can queue the same component before one signal
-- pass consumes it, so the last writer silently erased the others; and
-- nothing ever cleared the value, so a cause could be attributed to a
-- pass in a completely later cycle. This is therefore a SET that is
-- OR-accumulated across sub-threshold drops and cleared only where
-- stock itself consumes the pulse.
local _pending = setmetatable({}, { __mode = 'k' })
local KINDS = { 'height', 'region', 'location', 'override' }

local function _note_cause(self, cause)
   local p = _pending[self]
   if p == nil then
      p = {}
      _pending[self] = p
   elseif not p[cause] then
      -- A second DISTINCT cause joined an unconsumed pulse: exactly the
      -- case the old single-value form used to erase.
      _c.cause_merges = _c.cause_merges + 1
   end
   p[cause] = true
end

-- height_only is claimed ONLY when every pending cause is height.
-- Anything else is mixed, and no pending set at all is unattributed --
-- neither is ever folded into the height total.
local function _classify(p)
   if p == nil then return 'unattributed' end
   local kinds, only = 0, nil
   for _, k in ipairs(KINDS) do
      if p[k] then
         kinds = kinds + 1
         only = k
      end
   end
   if kinds == 0 then return 'unattributed' end
   if kinds > 1 then return 'mixed' end
   return only
end

-- V408CELL (gate v408_cell): drives the production cause-tracking
-- helpers directly against synthetic components, covering exactly the
-- four cases G-532 named. No world state is involved, so the cell runs
-- inline at world-ready.
local function _run_cell()
   local fails = {}
   local legs = 0
   local function check(cond, name)
      legs = legs + 1
      if not cond then fails[#fails + 1] = name end
   end

   local ok, err = pcall(function()
      -- 1) OVERWRITE: two distinct causes on one unconsumed pulse must
      --    merge, not erase. This is the defect G-532 caught.
      local a = {}
      local m0 = _c.cause_merges
      _note_cause(a, 'height')
      check(_classify(_pending[a]) == 'height', 'a single height cause classifies as height')
      _note_cause(a, 'region')
      check(_c.cause_merges == m0 + 1, 'a second distinct cause is counted as a merge')
      check(_classify(_pending[a]) == 'mixed',
         'height plus region is MIXED, never height-only')

      -- 2) A repeat of the SAME cause is not a merge and stays pure.
      local b = {}
      local m1 = _c.cause_merges
      _note_cause(b, 'height')
      _note_cause(b, 'height')
      _note_cause(b, 'height')
      check(_c.cause_merges == m1, 'a repeated identical cause is not a merge')
      check(_classify(_pending[b]) == 'height', 'repeated height stays height-only')

      -- 3) UNATTRIBUTED: no pending set at all is never folded into any
      --    real cause.
      local c = {}
      check(_classify(_pending[c]) == 'unattributed', 'no pending set is unattributed')
      check(_classify(nil) == 'unattributed', 'a nil set is unattributed')

      -- 4) DROP -> LATER UPGRADE: a sub-threshold drop keeps the causes
      --    pending so a later upgrade sees everything that contributed.
      local d = {}
      _note_cause(d, 'height')
      check(_pending[d] ~= nil, 'the pending set survives a drop')
      _note_cause(d, 'location')
      check(_classify(_pending[d]) == 'mixed',
         'a cause arriving after a drop joins the earlier one')

      -- 5) CONSUMPTION clears, so nothing goes stale into a later cycle.
      _pending[d] = nil
      check(_classify(_pending[d]) == 'unattributed',
         'a consumed pulse leaves nothing behind')
      _note_cause(d, 'height')
      check(_classify(_pending[d]) == 'height',
         'the next cycle starts from a clean set, not the previous mix')

      -- 6) Every single-kind cause classifies as itself.
      for _, k in ipairs(KINDS) do
         local e = {}
         _note_cause(e, k)
         check(_classify(_pending[e]) == k, 'a lone ' .. k .. ' cause classifies as ' .. k)
         _pending[e] = nil
      end

      -- 7) All four together is still mixed, not the last writer.
      local f = {}
      for _, k in ipairs(KINDS) do _note_cause(f, k) end
      check(_classify(_pending[f]) == 'mixed', 'all four causes together are mixed')
      _pending[f] = nil
   end)
   if not ok then error(err) end

   -- INTEGRATION LEG (G-533). Everything above drives the helpers; this
   -- drives the INSTALLED wrappers, so the consume/retain decisions are
   -- proven where they actually live rather than simulated with a
   -- direct _pending[x] = nil.
   --
   -- The synthetic component satisfies exactly what ACE's
   -- was_changed_since_signal (:88-90) and reset_changed_since_signal
   -- (:84-86) read, so the stock bodies run for real and their return
   -- values are deterministic.
   local integrated = false
   local okI, errI = pcall(function()
      local WC = radiant.mods.require('stonehearth.components.water.water_component')
      if rawget(WC, '_sperf_v408') ~= true then
         return   -- census not installed this boot; helper legs stand alone
      end
      integrated = true
      local level = 5
      local w = {
         _location = { x = 0, y = 0, z = 0 },
         _prev_level_since_signal = 5,
         get_water_level = function() return level end,
      }

      -- a) DROP retains. Level unchanged -> stock returns false.
      _note_cause(w, 'height')
      local d0 = _c.dropped_height_only
      check(WC.was_changed_since_signal(w) == false, 'unchanged level is a drop')
      check(_c.dropped_height_only == d0 + 1, 'the drop is attributed to height')
      check(_pending[w] ~= nil, 'a drop RETAINS the pending causes')

      -- b) A cause arriving after the drop joins it, so a later upgrade
      --    sees everything that contributed.
      _note_cause(w, 'region')
      check(_classify(_pending[w]) == 'mixed', 'the retained set accumulated the new cause')

      -- c) SIGNIFICANT clears. Move the level -> stock returns true.
      level = 9
      local u0 = _c.upgraded_mixed
      check(WC.was_changed_since_signal(w) == true, 'a moved level is significant')
      check(_c.upgraded_mixed == u0 + 1, 'the upgrade is attributed to mixed, not height')
      check(_pending[w] == nil, 'a significant pulse CONSUMES the pending set')

      -- d) Next cycle starts clean rather than inheriting the mix.
      _note_cause(w, 'height')
      check(_classify(_pending[w]) == 'height', 'the next cycle starts from a clean set')

      -- e) RESET-BYPASS clear: the path taken when _changed_waters made
      --    the service skip was_changed_since_signal entirely
      --    (water_signal_service.lua:294 vs :438).
      local r0 = _c.consumed_by_reset
      WC.reset_changed_since_signal(w)
      check(_c.consumed_by_reset == r0 + 1, 'reset counts as a consumption')
      check(_pending[w] == nil, 'reset clears the pending set even without a wcs call')
      check(w._prev_level_since_signal == 9, 'stock reset body still ran and rebased the level')

      -- f) A reset with nothing pending is not counted as a consumption.
      local r1 = _c.consumed_by_reset
      WC.reset_changed_since_signal(w)
      check(_c.consumed_by_reset == r1, 'an empty reset is not counted')
   end)
   if not okI then
      fails[#fails + 1] = 'integration leg threw: ' .. tostring(errI)
   end
   -- G-534: a run booked as the integration run must actually have run
   -- it. Without this, a boot where the census failed to install would
   -- report PASS on the helper legs alone and look like a green
   -- integration.
   if radiant.util.get_config('v408_require_integration', false) == true and not integrated then
      fails[#fails + 1] = 'integration REQUIRED but the census was not installed'
   end

   log:always('V408CELL %s legs=%d integrated=%s merges=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', legs, tostring(integrated), _c.cause_merges,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

local function _install()
   local WC = radiant.mods.require('stonehearth.components.water.water_component')
   assert(type(WC) == 'table', 'WaterComponent missing')
   assert(rawget(WC, '_sperf_v408') == nil, 'already censused')
   -- These bodies are ACE's, mixed into the stock component
   -- (stonehearth_ace_server.lua monkey_patches), so the source file
   -- must be ace_water_component itself.
   for name, span in pairs({
      check_changed = { 111, 118 },
      _was_changed_on_tick = { 99, 109 },
      was_changed_since_signal = { 88, 90 },
      -- G-534: this one is WRAPPED further down, so it must be
      -- preflighted here like every other body this census owns.
      -- Guarding the reader but not the consumer left the consumption
      -- point unverified.
      reset_changed_since_signal = { 84, 86 },
      get_volume_info = { 120, 134 },
   }) do
      local fn = WC[name]
      assert(type(fn) == 'function', name .. ' missing')
      local d = debug.getinfo(fn, 'S')
      assert(d.short_src:find('ace_water_component', 1, true)
         and d.linedefined == span[1] and d.lastlinedefined == span[2],
         name .. ' drifted: ' .. tostring(d.short_src) .. ' '
            .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end

   -- Seam composition: AOC's own bugfixes module replaces
   -- _reset_changed_on_tick to drop ACE's dead _prev_region deep copy
   -- (bugfixes.lua:242-252). Its body still writes _prev_height,
   -- _prev_location and _region_changed, which are exactly the three
   -- fields this census reads, so either body is acceptable --
   -- anything else is foreign and the census refuses to install.
   local rc = WC._reset_changed_on_tick
   assert(type(rc) == 'function', '_reset_changed_on_tick missing')
   local dr = debug.getinfo(rc, 'S')
   local rc_ace = dr.short_src:find('ace_water_component', 1, true)
      and dr.linedefined == 92 and dr.lastlinedefined == 97
   local rc_aoc = dr.short_src:find('bugfixes', 1, true)
      and dr.linedefined == 246 and dr.lastlinedefined == 251
   assert(rc_ace or rc_aoc,
      '_reset_changed_on_tick is neither the ACE body nor the known AOC one: '
         .. tostring(dr.short_src) .. ' ' .. tostring(dr.linedefined)
         .. '-' .. tostring(dr.lastlinedefined))
   _c.seam_aoc_reset = rc_aoc and 1 or 0

   WC._sperf_v408 = true

   local old_cc = WC.check_changed
   WC.check_changed = function(self, override_check)
      -- Read the cause BEFORE stock resets it.
      local cause
      local ok = pcall(function()
         if override_check then
            cause = 'override'
         elseif self._region_changed then
            cause = 'region'
         elseif self._prev_location ~= self._location then
            cause = 'location'
         elseif self._prev_height ~= self._sv.height then
            cause = 'height'
         else
            cause = 'unchanged'
         end
      end)
      if not ok then
         _c.cc_unknown = _c.cc_unknown + 1
         return old_cc(self, override_check)
      end
      local r = old_cc(self, override_check)
      local okc = pcall(function()
         _c.cc_calls = _c.cc_calls + 1
         if cause == 'override' then _c.cc_override = _c.cc_override + 1
         elseif cause == 'region' then _c.cc_region = _c.cc_region + 1
         elseif cause == 'location' then _c.cc_location = _c.cc_location + 1
         elseif cause == 'height' then _c.cc_height_only = _c.cc_height_only + 1
         else _c.cc_unchanged = _c.cc_unchanged + 1 end
         -- Remember WHY this component was queued, so the later
         -- upgrade decision can be attributed to a real cause rather
         -- than counted globally (G-531). Only a call that actually
         -- queued the component (stock's own branch condition) records
         -- a cause, and causes ACCUMULATE until a pass consumes them.
         if override_check or cause ~= 'unchanged' then
            _note_cause(self, cause)
         end
      end)
      if not okc then _c.err = _c.err + 1 end
      return r
   end

   -- was_changed_since_signal decides whether a queued volume pulse
   -- becomes real signal work. Attributed per component to the cause
   -- recorded above, so `upgraded_height_only` is the number the
   -- contract actually asks about; anything without a recorded cause is
   -- reported separately rather than folded into the height-only total.
   local old_wcs = WC.was_changed_since_signal
   WC.was_changed_since_signal = function(self)
      local r = old_wcs(self)
      local ok = pcall(function()
         local class = _classify(_pending[self])
         if r then
            -- Significant: the pulse becomes real signal work, so the
            -- pending set is consumed here.
            _c.upgraded = _c.upgraded + 1
            if class == 'height' then _c.upgraded_height_only = _c.upgraded_height_only + 1
            elseif class == 'region' then _c.upgraded_region = _c.upgraded_region + 1
            elseif class == 'location' then _c.upgraded_location = _c.upgraded_location + 1
            elseif class == 'override' then _c.upgraded_override = _c.upgraded_override + 1
            elseif class == 'mixed' then _c.upgraded_mixed = _c.upgraded_mixed + 1
            else _c.upgraded_unattributed = _c.upgraded_unattributed + 1 end
            _pending[self] = nil
         else
            -- Sub-threshold drop: the causes stay pending and keep
            -- accumulating, so a later upgrade is attributed to
            -- EVERYTHING that contributed, not just the last writer.
            _c.dropped = _c.dropped + 1
            if class == 'height' then _c.dropped_height_only = _c.dropped_height_only + 1
            elseif class == 'mixed' then _c.dropped_mixed = _c.dropped_mixed + 1
            elseif class == 'unattributed' then _c.dropped_unattributed = _c.dropped_unattributed + 1
            else _c.dropped_other = _c.dropped_other + 1 end
         end
      end)
      if not ok then _c.err = _c.err + 1 end
      return r
   end

   -- Stock's own consumption point. water_signal_service.lua:438 calls
   -- reset_changed_since_signal() on every water it actually processed
   -- -- INCLUDING the ones that skipped was_changed_since_signal
   -- because _changed_waters already held them (:294). Clearing here is
   -- what stops a cause from surviving into a later cycle and being
   -- attributed to the wrong pass.
   local old_reset = WC.reset_changed_since_signal
   WC.reset_changed_since_signal = function(self, ...)
      local r = old_reset(self, ...)
      local ok = pcall(function()
         if _pending[self] ~= nil then
            _c.consumed_by_reset = _c.consumed_by_reset + 1
            _pending[self] = nil
         end
      end)
      if not ok then _c.err = _c.err + 1 end
      return r
   end

   -- Signal-pass cost carrier. _get_chunks (:480-497) is where the
   -- whole-region decomposition is paid; _on_tick (:261-476) is the
   -- pass itself. Both stock bodies run untouched.
   local WS = radiant.mods.require('stonehearth_ace.services.server.water_signal.water_signal_service')
   assert(type(WS) == 'table', 'WaterSignalService missing')
   assert(rawget(WS, '_sperf_v408') == nil, 'signal service already censused')
   for name, span in pairs({ _on_tick = { 261, 476 }, _get_chunks = { 480, 497 } }) do
      local fn = WS[name]
      assert(type(fn) == 'function', name .. ' missing')
      local d = debug.getinfo(fn, 'S')
      assert(d.short_src:find('water_signal_service', 1, true)
         and d.linedefined == span[1] and d.lastlinedefined == span[2],
         name .. ' drifted: ' .. tostring(d.linedefined) .. '-'
            .. tostring(d.lastlinedefined))
   end
   WS._sperf_v408 = true

   -- Cost is reported as region AREA, which is what stock itself uses
   -- for region size (structure.lua:402). An earlier draft also probed
   -- `#region` as a cube count; it returned 0 against an area of 507,
   -- so it is not the cube-count operator and would have published a
   -- false zero. Dropped rather than guessed.
   local old_chunks = WS._get_chunks
   WS._get_chunks = function(self, region)
      local area = 0
      pcall(function()
         if region ~= nil then area = region:get_area() end
      end)
      local r = old_chunks(self, region)
      local ok = pcall(function()
         local n = 0
         for _ in pairs(r or {}) do n = n + 1 end
         _c.chunk_calls = _c.chunk_calls + 1
         _c.region_area_sum = _c.region_area_sum + area
         if area > _c.region_area_max then _c.region_area_max = area end
         _c.chunks_sum = _c.chunks_sum + n
         if n > _c.chunks_max then _c.chunks_max = n end
      end)
      if not ok then _c.err = _c.err + 1 end
      return r
   end

   local old_tick = WS._on_tick
   WS._on_tick = function(self, ...)
      -- V-701: the certified host clock; radiant.get_realtime is frame-cached and timed this synchronous pass as 0.
      -- The reads never throw; a failed clock leaves the pass untimed and the report at -1.
      local t0 = Clock.now_us()
      local r = old_tick(self, ...)
      local us = Clock.elapsed_us(t0) or 0
      local ok = pcall(function()
         _c.passes = _c.passes + 1
         _c.pass_us = _c.pass_us + us
         if us > _c.pass_us_max then _c.pass_us_max = us end
      end)
      if not ok then _c.err = _c.err + 1 end
      return r
   end

   log:always('PATCH v408_census INSTALLED (stock water bodies untouched; check_changed causes and signal-pass cost recorded)')
end

function V408.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- The cell drives synthetic tables only, so it is valid whether or
   -- not the live census installs.
   if radiant.util.get_config('v408_cell', false) == true then
      local fired = false
      local function arm_cell()
         if fired then return end
         fired = true
         local okc, errc = pcall(_run_cell)
         if not okc then log:always('V408CELL FAIL err=%s', tostring(errc)) end
      end
      -- cells_boot village boots fire the benchmark's world-ready hook, not radiant:new_game on `radiant` (batch37)
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm_cell)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm_cell)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm_cell)
   end
   if radiant.util.get_config('v408_census', false) ~= true then
      log:always('PATCH v408_census SKIPPED (gate off; census-only)')
      return
   end
   Clock.certify()   -- before instrumentation; uncertified walls are reported as -1, never 0
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v408_census SKIPPED err=' .. tostring(err))
      return
   end
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v408', _c)
   end)
   -- One inline row at world-ready; no owned timer.
   local function dump()
      log:always('V408CENSUS check_changed[calls=%d override=%d region=%d height_only=%d location=%d unchanged=%d unknown=%d] volume[upgraded=%d(height=%d region=%d loc=%d override=%d mixed=%d unattr=%d) dropped=%d(height=%d mixed=%d other=%d unattr=%d)] causes[merges=%d consumed_by_reset=%d] signal[passes=%d area_sum=%d area_max=%d chunk_calls=%d chunks_sum=%d chunks_max=%d us=%d us_max=%d timing=%s res_us=%d] seam_aoc_reset=%d err=%d',
         _c.cc_calls, _c.cc_override, _c.cc_region, _c.cc_height_only,
         _c.cc_location, _c.cc_unchanged, _c.cc_unknown,
         _c.upgraded, _c.upgraded_height_only, _c.upgraded_region,
         _c.upgraded_location, _c.upgraded_override, _c.upgraded_mixed, _c.upgraded_unattributed,
         _c.dropped, _c.dropped_height_only, _c.dropped_mixed, _c.dropped_other, _c.dropped_unattributed,
         _c.cause_merges, _c.consumed_by_reset,
         _c.passes, _c.region_area_sum, _c.region_area_max,
         _c.chunk_calls, _c.chunks_sum, _c.chunks_max,
         Clock.available() and _c.pass_us or -1, Clock.available() and _c.pass_us_max or -1,
         Clock.available() and 'host_us' or 'unavailable', Clock.resolution_us(), _c.seam_aoc_reset, _c.err)
   end
   local dumped = false
   local function dump_once() if dumped then return end; dumped = true; dump() end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', dump_once)
   radiant.events.listen_once(radiant, 'radiant:new_game', dump_once)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', dump_once)
end

return V408
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 044220e4
