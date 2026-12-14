--[[
   V-276 target-recalculation band (gate v276_fix, default ON by Alviun's
   USER_DECISION 2026-09-04: "ACE is too big and too slow, we take care of it").

   ACE FindTargetObserver declares MIN_DISTANCE_TO_RECALCULATE = 5 blocks
   (find_target_observer.lua:14) but compares it against
   distance_to_squared (:469), so the effective band is sqrt(5) ~ 2.24
   blocks and every move beyond that re-scores every target
   (_update_all_target_scores + _check_for_target). This wrapper makes the
   declared five-block band real: a move whose squared distance from the
   last scored location is below 5*5 returns early; everything else
   delegates to the original body, whose own (< 5) check is then always
   false, so no stock branch is duplicated or replicated.

   Semantics preserved exactly: no target / no location / suspended entity
   still reach the original (which returns), _last_entity_location is
   only updated by the original when it recalculates, and the first move
   after a target switch (no last location yet) always delegates.

   Install is transactional (lib.txn_install, G-764): sentinel, saved
   original and method slot are one atomic transaction with fault points
   after each mutation; a throw anywhere rolls back to exact stock.
   Exact-owner guard: ACE's live body (:460-478) or AOC's own read-only
   patrol census wrapper on top of it; anything else keeps stock.
   Release mode is telemetry-quiet: counters and the benchmark FINAL row
   exist only when v276_diag=true (default off).
]]

local V276 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v276'))
local _installed = false
local _c = { calls = 0, skipped_band = 0, delegated = 0 }
V276.counters = _c

local MIN_DISTANCE = 5
local MIN_DISTANCE_SQ = MIN_DISTANCE * MIN_DISTANCE
V276.MIN_DISTANCE_SQ = MIN_DISTANCE_SQ
local CLASS_PATH = 'stonehearth.ai.observers.find_target_observer'

-- Pure: true when the move stays inside the declared five-block band.
function V276.within_band(last, cur)
   if not last or not cur then
      return false, nil
   end
   local d2 = last:distance_to_squared(cur)
   return d2 < MIN_DISTANCE_SQ, d2
end

-- Pure factory so the offline cell drives the shipped decision logic with
-- fakes. deps: get_location(entity) -> Point3|nil, is_suspended(entity) -> bool.
-- counters: nil in release (no hot-path bookkeeping), the counter table in diag.
function V276.make_wrapper(old, deps, counters)
   if counters then
      return function(self, ...)
         counters.calls = counters.calls + 1
         if self._current_target and self._last_entity_location then
            local cur = deps.get_location(self._entity)
            if cur and not deps.is_suspended(self._entity) and V276.within_band(self._last_entity_location, cur) then
               counters.skipped_band = counters.skipped_band + 1
               return
            end
         end
         counters.delegated = counters.delegated + 1
         return old(self, ...)
      end
   end
   return function(self, ...)
      if self._current_target and self._last_entity_location then
         local cur = deps.get_location(self._entity)
         if cur and not deps.is_suspended(self._entity) and V276.within_band(self._last_entity_location, cur) then
            return
         end
      end
      return old(self, ...)
   end
end

local function _owner_of(fn)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if src:find('find_target_observer', 1, true) and d.linedefined == 460 and d.lastlinedefined == 478 then
      return 'ace'
   end
   if src:find('aoc/patches/v_combat_patrol_census', 1, true) then
      return 'aoc-census'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

local function _deps()
   return {
      get_location = function(entity) return radiant.entities.get_world_location(entity) end,
      is_suspended = function(entity) return radiant.entities.is_entity_suspended(entity) end,
   }
end

-- Transactional install body: read-only preflight, every mutation through
-- t:mut/t:sentinel, a fault point after each mutation.
function V276.txn_body(t, opts)
   opts = opts or {}
   local FTO, old, owner
   t:preflight(function()
      FTO = radiant.mods.require(CLASS_PATH)
      assert(type(FTO) == 'table', 'FindTargetObserver missing')
      assert(rawget(FTO, '_sperf_v276') == nil, 'already patched')
      old = FTO._on_grid_location_changed
      assert(type(old) == 'function', '_on_grid_location_changed missing')
      local o, why = _owner_of(old)
      assert(o, '_on_grid_location_changed foreign owner: ' .. tostring(why))
      owner = o
   end)
   t:sentinel(FTO, '_sperf_v276', owner)
   t:fault('after_sentinel')
   t:mut(FTO, '_sperf_v276_old', old)
   t:fault('after_old')
   t:mut(FTO, '_on_grid_location_changed', V276.make_wrapper(old, opts.deps or _deps(), opts.diag and _c or nil))
   t:fault('after_method')
   t:commit()
   return owner
end

local function _txn_class()
   return radiant.mods.require(CLASS_PATH)
end

pcall(function()
   require('lib.txn_registry').add{
      name = 'v276_fix',
      body = function(t) return V276.txn_body(t) end,
      faults = { 'after_sentinel', 'after_old', 'after_method' },
      is_stock = function()
         local C = _txn_class()
         return rawget(C, '_sperf_v276') == nil and rawget(C, '_sperf_v276_old') == nil
            and (_owner_of(C._on_grid_location_changed)) ~= nil
      end,
      is_installed = function()
         local C = _txn_class()
         return rawget(C, '_sperf_v276') ~= nil and rawget(C, '_sperf_v276_old') ~= nil
            and tostring(debug.getinfo(C._on_grid_location_changed, 'S').short_src):find('aoc/patches/', 1, true) ~= nil
      end,
   }
end)

function V276.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v276_fix', true) ~= true then
      log:always('PATCH v276_fix SKIPPED (kill switch: v276_fix=false)')
      return
   end
   local diag = radiant.util.get_config('v276_diag', false) == true
   local TXN = require 'lib.txn_install'
   local owner
   local ok, err = TXN.run('v276_fix', function(t) owner = V276.txn_body(t, { diag = diag }) end)
   if not ok then
      log:always('PATCH v276_fix SKIPPED (unsupported shape, fail-open by design: %s)', tostring(err))
      return
   end
   log:always('PATCH v276_fix INSTALLED (recalc band = %d blocks, owner=%s%s)', MIN_DISTANCE, tostring(owner), diag and ', diag' or '')
   if diag then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         log:always('V276FIX FINAL calls=%d skipped_band=%d delegated=%d', _c.calls, _c.skipped_band, _c.delegated)
      end)
   end
end

return V276
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b899c40f
