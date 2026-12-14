--[[
   V-356 / V-357 census-first probes (gates v356_census / v357_census,
   default OFF). Read-only shadows; the stock bodies run untouched.

   V-356: ACE FindTargetObserver rebuilds the WHOLE scored-target table
   on every large own movement (_on_grid_location_changed :460-478 ->
   _update_all_target_scores :321-337, one _calculate_target_cost_benefit
   :620-691 per aggro target + full rescan). Contract asks for target
   counts, rechecks, score calls and wall time PER CAUSE before any fix.
   Allocation-per-rebuild is NOT counted here: Lua has no per-call
   allocation meter and collectgarbage('count') deltas are GC-noise;
   that residual needs the engine's alloc counter, not this probe.

   V-276 rider: MIN_DISTANCE_TO_RECALCULATE=5 is compared against
   distance_to_squared (:469), so the effective threshold is ~2.24
   blocks. Move-caused rebuilds are banded by the squared distance:
   5 <= d2 < 25 is volume the unsquared bug ADDS; d2 >= 25 would fire
   under the intended 5-block semantics too.

   V-357: ACE town patrol's stock-route fallback calls get_banner()
   (a native get_component('stonehearth_ace:patrol_banner'), mixed-in
   body ace_patrollable_object.lua:14-16) once per patrollable object
   per route request (ace_town_patrol_service.lua:20-78). Count route
   requests, per-request banner lookups and wall time.
]]

local VCP = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('vcp_census'))
local _installed = false
local _c = {
   -- V-356
   rebuilds = 0, rebuild_targets = 0, rebuild_max_targets = 0,
   score_calls = 0,
   cause_move = 0, cause_reconsider = 0, cause_clear = 0, cause_other = 0,
   -- V-276 band split of move-caused rebuilds (see header)
   move_band_2to5 = 0, move_band_5plus = 0, move_band_unknown = 0,
   wall_move_us = 0, wall_reconsider_us = 0, wall_clear_us = 0,
   wall_other_us = 0,
   -- V-357
   routes = 0, route_objects = 0, banner_lookups = 0,
   route_banner_lookups = 0, route_max_lookups = 0, route_wall_us = 0,
   err = 0,
}
VCP.counters = _c

local _clock = nil
local function _now_us()
   if _clock then
      return _clock() * 1000000
   end
   return nil
end

-- ---------------------------------------------------------------- V-356

-- Module-local cause flag set by the caller wraps; _update_all_target_scores
-- reads it. Single-threaded server Lua: no reentrancy beyond direct
-- recursion, which these callers do not do.
local _cause = nil

local function _install_v356()
   -- ACE overrides the whole file, so the stonehearth require path
   -- returns the LIVE class (manifest override, Regel 0-traced).
   local FTO = radiant.mods.require('stonehearth.ai.observers.find_target_observer')
   assert(type(FTO) == 'table', 'FindTargetObserver saknas')
   assert(rawget(FTO, '_sperf_v356') == nil, 'already installed')

   local function lock(name, lo, hi)
      local fn = FTO[name]
      assert(type(fn) == 'function', name .. ' saknas')
      local d = debug.getinfo(fn, 'S')
      assert(d.short_src:find('find_target_observer', 1, true)
         and d.linedefined == lo and d.lastlinedefined == hi,
         name .. ' driftad: ' .. tostring(d.short_src) .. ':'
            .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
      return fn
   end

   local oldUpdate = lock('_update_all_target_scores', 321, 337)
   local oldScore = lock('_calculate_target_cost_benefit', 620, 691)
   local oldMove = lock('_on_grid_location_changed', 460, 478)
   local oldReconsider = lock('_reconsider_all_targets', 316, 319)
   local oldTableChanged = lock('_on_target_table_changed', 409, 429)
   FTO._sperf_v356 = true

   FTO._on_grid_location_changed = function(self, ...)
      -- V-276 band probe: snapshot the pair the stock :469 compare
      -- will use, read-only, BEFORE stock may overwrite
      -- _last_entity_location.
      local d2 = nil
      pcall(function()
         local last = self._last_entity_location
         local cur = radiant.entities.get_world_location(self._entity)
         if last and cur then
            d2 = last:distance_to_squared(cur)
         end
      end)
      local pre_rebuilds = _c.rebuilds
      local prev = _cause
      _cause = 'move'
      local r = oldMove(self, ...)
      _cause = prev
      if _c.rebuilds > pre_rebuilds then
         if d2 == nil then
            _c.move_band_unknown = _c.move_band_unknown + 1
         elseif d2 < 25 then
            _c.move_band_2to5 = _c.move_band_2to5 + 1
         else
            _c.move_band_5plus = _c.move_band_5plus + 1
         end
      end
      return r
   end
   FTO._reconsider_all_targets = function(self, ...)
      local prev = _cause
      _cause = 'reconsider'
      local r = oldReconsider(self, ...)
      _cause = prev
      return r
   end
   FTO._on_target_table_changed = function(self, ...)
      -- Only the 'clear' branch reaches _update_all_target_scores, so
      -- tagging the whole handler still attributes exactly.
      local prev = _cause
      _cause = 'table'
      local r = oldTableChanged(self, ...)
      _cause = prev
      return r
   end

   FTO._calculate_target_cost_benefit = function(self, ...)
      _c.score_calls = _c.score_calls + 1
      return oldScore(self, ...)
   end

   FTO._update_all_target_scores = function(self, ...)
      local t0 = _now_us()
      local r = oldUpdate(self, ...)
      local okS = pcall(function()
         _c.rebuilds = _c.rebuilds + 1
         local n = 0
         if type(self._scored_targets) == 'table' then
            for _ in pairs(self._scored_targets) do
               n = n + 1
            end
         end
         _c.rebuild_targets = _c.rebuild_targets + n
         if n > _c.rebuild_max_targets then
            _c.rebuild_max_targets = n
         end
         local dt = t0 and (_now_us() - t0) or 0
         if _cause == 'move' then
            _c.cause_move = _c.cause_move + 1
            _c.wall_move_us = _c.wall_move_us + dt
         elseif _cause == 'reconsider' then
            _c.cause_reconsider = _c.cause_reconsider + 1
            _c.wall_reconsider_us = _c.wall_reconsider_us + dt
         elseif _cause == 'table' then
            _c.cause_clear = _c.cause_clear + 1
            _c.wall_clear_us = _c.wall_clear_us + dt
         else
            _c.cause_other = _c.cause_other + 1
            _c.wall_other_us = _c.wall_other_us + dt
         end
      end)
      if not okS then _c.err = _c.err + 1 end
      return r
   end
end

-- ---------------------------------------------------------------- V-357

local function _install_v357()
   local PO = radiant.mods.require('stonehearth.services.server.town_patrol.patrollable_object')
   assert(type(PO) == 'table', 'PatrollableObject saknas')
   assert(rawget(PO, '_sperf_v357') == nil, 'already installed')
   local gb = PO.get_banner
   assert(type(gb) == 'function', 'get_banner saknas (ACE-mixin uteblev?)')
   local dg = debug.getinfo(gb, 'S')
   -- The LIVE body is ACE's mixed-in one (ace_patrollable_object.lua:14-16).
   assert(dg.short_src:find('ace_patrollable_object', 1, true)
      and dg.linedefined == 14 and dg.lastlinedefined == 16,
      'get_banner driftad: ' .. tostring(dg.short_src) .. ':' .. tostring(dg.linedefined))
   PO._sperf_v357 = true
   PO.get_banner = function(self, ...)
      _c.banner_lookups = _c.banner_lookups + 1
      return gb(self, ...)
   end

   -- INSTANCE-level wrap of the service (v353 lesson).
   local TP = stonehearth.town_patrol
   assert(type(TP) == 'table', 'town_patrol-tjansten saknas')
   assert(rawget(TP, '_sperf_v357') == nil, 'service already wrapped')
   local gpo = TP.get_patrollable_objects
   assert(type(gpo) == 'function', 'get_patrollable_objects saknas')
   local dr = debug.getinfo(gpo, 'S')
   assert(dr.short_src:find('ace_town_patrol_service', 1, true)
      and dr.linedefined == 20 and dr.lastlinedefined == 78,
      'get_patrollable_objects driftad: ' .. tostring(dr.short_src)
         .. ':' .. tostring(dr.linedefined) .. '-' .. tostring(dr.lastlinedefined))
   TP._sperf_v357 = true
   TP.get_patrollable_objects = function(self, ...)
      local pre = _c.banner_lookups
      local t0 = _now_us()
      local r = gpo(self, ...)
      local okS = pcall(function()
         _c.routes = _c.routes + 1
         _c.route_objects = _c.route_objects + (type(r) == 'table' and #r or 0)
         local lk = _c.banner_lookups - pre
         _c.route_banner_lookups = _c.route_banner_lookups + lk
         if lk > _c.route_max_lookups then
            _c.route_max_lookups = lk
         end
         if t0 then
            _c.route_wall_us = _c.route_wall_us + (_now_us() - t0)
         end
      end)
      if not okS then _c.err = _c.err + 1 end
      return r
   end
end

-- ----------------------------------------------------------------

function VCP.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want356 = radiant.util.get_config('v356_census', false) == true
   local want357 = radiant.util.get_config('v357_census', false) == true
   if not want356 and not want357 then
      log:always('PATCH v356/v357_census SKIPPED (gates off; census-first)')
      return
   end
   pcall(function()
      _clock = require('lib.sub_profiler').pick_clock(2000, 0.0001)
   end)
   if want356 then
      local ok, err = pcall(_install_v356)
      log:always('PATCH v356_census %s%s',
         ok and 'INSTALLED (scored-target rebuild census per orsak)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want357 then
      local ok, err = pcall(_install_v357)
      log:always('PATCH v357_census %s%s',
         ok and 'INSTALLED (patrol banner-lookup census)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   radiant.set_realtime_interval('sperf vcp census', 60000, function()
      log:always('VCPCENSUS SUMMARY v356[rebuilds=%d targets=%d max=%d scores=%d move=%d/%dus recon=%d/%dus clear=%d/%dus other=%d/%dus] v276[band_2to5=%d band_5plus=%d band_unknown=%d] v357[routes=%d objs=%d lookups=%d route_lookups=%d max=%d wall_us=%d] err=%d',
         _c.rebuilds, _c.rebuild_targets, _c.rebuild_max_targets,
         _c.score_calls,
         _c.cause_move, math.floor(_c.wall_move_us + 0.5),
         _c.cause_reconsider, math.floor(_c.wall_reconsider_us + 0.5),
         _c.cause_clear, math.floor(_c.wall_clear_us + 0.5),
         _c.cause_other, math.floor(_c.wall_other_us + 0.5),
         _c.move_band_2to5, _c.move_band_5plus, _c.move_band_unknown,
         _c.routes, _c.route_objects, _c.banner_lookups,
         _c.route_banner_lookups, _c.route_max_lookups,
         math.floor(_c.route_wall_us + 0.5), _c.err)
   end)
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('vcp', _c)
   end)
end

return VCP
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2caa21a9
