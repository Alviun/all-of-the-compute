
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v18x'))

local V18X = {}

local _installed = false
local _c = {
   v185_dupe_hits = 0, v185_asym = 0, v185_delegated = 0,
   v184_passes = 0, v184_calls = 0, v184_hits = 0,
   v184_restores = 0, v184_recursion = 0, err = 0,
}
V18X.counters = _c

local _JOB_PATH = 'stonehearth.components.building2.plan.jobs.building_piece_dependencies_job'

-- ==== V-185 =================================================================

local function _install_v185()
   local BPD = radiant.mods.require(_JOB_PATH)
   assert(type(BPD) == 'table', 'BPD-klassen saknas')
   assert(rawget(BPD, '_sperf_v185') == nil, 'already patched')
   local da = debug.getinfo(BPD._add_dependency, 'S')
   assert(da.short_src:find('building_piece_dependencies_job', 1, true) and da.linedefined == 148,
      '_add_dependency moved: ' .. tostring(da.linedefined))
   local dc = debug.getinfo(BPD._contains_cycle, 'S')
   assert(dc.short_src:find('building_piece_dependencies_job', 1, true) and dc.linedefined == 121,
      '_contains_cycle moved: ' .. tostring(dc.linedefined))
   BPD._sperf_v185 = true

   local stock_contains = BPD._contains_cycle
   local old_add = BPD._add_dependency
   BPD._add_dependency = function(self, piece_dependencies, piece_inverse_dependencies, dependency_id, dependency, piece_id, piece)
      local fast = nil
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok = pcall(function()
         -- Instance or late overrides of _contains_cycle use stock behavior.
         if self._contains_cycle ~= stock_contains then
            fast = 'foreign'
            return
         end
         local fwd = piece_dependencies[piece_id]
         if type(fwd) == 'table' and fwd[dependency_id] ~= nil then
            local inv = piece_inverse_dependencies[dependency_id]
            if fwd[dependency_id] == dependency
                  and type(inv) == 'table' and inv[piece_id] == piece then
               fast = 'dupe'
            else
               fast = 'asym'
            end
         end
      end)
      if ok and fast == 'dupe' then
         _c.v185_dupe_hits = _c.v185_dupe_hits + 1
         -- One bounded receipt per VM at the first real delivery.
         if _c.v185_dupe_hits == 1 then
            log:always('V185 DELIVERED #1 duplicate dependency edge skipped before the cycle DFS')
         end
         return false
      end
      if fast == 'asym' then
         _c.v185_asym = _c.v185_asym + 1
      end
      _c.v185_delegated = _c.v185_delegated + 1
      return old_add(self, piece_dependencies, piece_inverse_dependencies, dependency_id, dependency, piece_id, piece)
   end
end

-- ==== V-184 =================================================================

local _bounds_active = false
function V18X._with_bounds_cache(fn, ...)
   if _bounds_active then
      _c.v184_recursion = _c.v184_recursion + 1
      return fn(...)
   end
   local E = radiant.entities
   local orig = E.get_world_bounds
   local cache = {}
   _bounds_active = true
   E.get_world_bounds = function(entity)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local okId, id = pcall(function() return entity:get_id() end)
      if not okId or id == nil then
         return orig(entity)
      end
      local hit = cache[id]
      if hit ~= nil then
         _c.v184_hits = _c.v184_hits + 1
         -- One bounded receipt per VM at the first real delivery.
         if _c.v184_hits == 1 then
            log:always('V184 DELIVERED #1 job-local world-bounds cache hit inside compute_dependencies')
         end
         return hit
      end
      local v = orig(entity)
      cache[id] = v
      _c.v184_calls = _c.v184_calls + 1
      return v
   end
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local rets = { pcall(fn, ...) }
   E.get_world_bounds = orig
   _bounds_active = false
   _c.v184_restores = _c.v184_restores + 1
   if not rets[1] then
      error(rets[2], 0)
   end
   return unpack(rets, 2)
end

local function _install_v184()
   local BPD = radiant.mods.require(_JOB_PATH)
   assert(type(BPD) == 'table', 'BPD-klassen saknas')
   assert(rawget(BPD, '_sperf_v184') == nil, 'already patched')
   local dk = debug.getinfo(BPD.compute_dependencies, 'S')
   assert(dk.short_src:find('building_piece_dependencies_job', 1, true) and dk.linedefined == 173,
      'compute_dependencies moved: ' .. tostring(dk.linedefined))
   local dg = debug.getinfo(radiant.entities.get_world_bounds, 'S')
   assert(dg.short_src:find('radiant/modules/entities', 1, true) and dg.linedefined == 378,
      'get_world_bounds wrapped/moved: ' .. tostring(dg.short_src) .. '@' .. tostring(dg.linedefined))
   BPD._sperf_v184 = true

   -- V-1449 (patches/v1449_rootedskip.lua): the body the bounds cache wraps is V-1449's replica of the certified stock
   -- body (its own MP, live switch and kill switch run stock), or the stock body itself
   local old_compute = require('patches.v1449_rootedskip').core(BPD, BPD.compute_dependencies)
   BPD.compute_dependencies = function(self, ...)
      _c.v184_passes = _c.v184_passes + 1
      return V18X._with_bounds_cache(old_compute, self, ...)
   end
end

function V18X.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   for _, spec in ipairs({ { gate = 'v185_fix', fn = _install_v185, what = 'duplicate-edge guard before cycle DFS' },
                           { gate = 'v184_fix', fn = _install_v184, what = 'job-local world-bounds cache' } }) do
      if radiant.util.get_config(spec.gate, true) ~= true then
         log:always('PATCH %s SKIPPED (default off)', spec.gate)
      else
         local ok, err = pcall(spec.fn)
         log:always('PATCH %s %s%s', spec.gate,
            ok and ('INSTALLED (' .. spec.what .. ')') or 'SKIPPED',
            ok and '' or (' err=' .. tostring(err)))
      end
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v18x summary', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V18X %s dupe=%d asym=%d deleg=%d passes=%d bcalls=%d bhits=%d restores=%d recur=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.v185_dupe_hits, _c.v185_asym, _c.v185_delegated,
            _c.v184_passes, _c.v184_calls, _c.v184_hits,
            _c.v184_restores, _c.v184_recursion, _c.err)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V18X
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 021da547
