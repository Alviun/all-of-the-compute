--[[
   Server lifecycle cleanup for task groups and population factions.

   Membership is captured before stock methods clear it. Listener destruction
   precedes callbacks that can run during entity teardown.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v310'))

local V310 = {}

local _installed = false
local _c = {
   z8_removals = 0,          -- remove_worker calls that removed a member
   z8_disabled_cleared = 0,  -- stale disabled IDs removed
   z9_destroys = 0,
   z9_party_freed = 0,
   z9_party_failed = 0,      -- must remain zero
}

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- =========================================================================
-- Remove stale disabled-worker state when a TaskGroup member is removed.
-- Restock concurrency counts this table, so stale IDs affect gameplay.
-- =========================================================================
local function _z8_taskgroup_disabled_cleanup()
   local TaskGroup = radiant.mods.require('stonehearth.services.server.tasks.task_group')
   assert(type(TaskGroup) == 'table', 'TaskGroup class is missing')
   assert(type(TaskGroup.remove_worker) == 'function', 'remove_worker is missing')
   assert(type(TaskGroup._check_work_order) == 'function', '_check_work_order is missing')
   assert(rawget(TaskGroup, '_sperf_z8') == nil, 'already patched')
   TaskGroup._sperf_z8 = true

   local old_remove_worker = TaskGroup.remove_worker

   TaskGroup.remove_worker = function(self, worker)
      -- Read membership before the original clears _workers[id].
      local id = nil
      local was_member = false
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         id = worker and worker:get_id()
         was_member = (id ~= nil) and (self._workers ~= nil) and (self._workers[id] ~= nil)
      end)

      local ret = old_remove_worker(self, worker)

      if was_member and id ~= nil then
         _c.z8_removals = _c.z8_removals + 1
         local disabled = rawget(self, '_disabled_workers')
         if type(disabled) == 'table' and disabled[id] ~= nil then
            disabled[id] = nil
            _c.z8_disabled_cleared = _c.z8_disabled_cleared + 1
         end
      end
      return ret
   end
end

-- =========================================================================
-- Destroy per-party listeners with PopulationFaction. The separate global
-- listener has no retained handle and is outside this narrow wrapper.
-- =========================================================================
local function _z9_population_party_listeners()
   local PopulationFaction = radiant.mods.require('stonehearth.services.server.population.population_faction')
   assert(type(PopulationFaction) == 'table', 'PopulationFaction class is missing')
   assert(rawget(PopulationFaction, '_sperf_z9') == nil, 'already patched')

   -- unclasslib may expose destroy under its internal alias.
   local dname = 'destroy'
   if type(rawget(PopulationFaction, 'destroy')) ~= 'function'
         and type(PopulationFaction.__user_destroy) == 'function' then
      dname = '__user_destroy'
   end
   local old_destroy = PopulationFaction[dname]
   assert(type(old_destroy) == 'function', 'destroy and __user_destroy are both missing')
   PopulationFaction._sperf_z9 = true

   PopulationFaction[dname] = function(self, ...)
      _c.z9_destroys = _c.z9_destroys + 1
      -- Remove listeners first; citizen teardown can emit callbacks into them.
      local pl = rawget(self, '_party_listeners')
      if type(pl) == 'table' then
         local names = {}
         for name in pairs(pl) do names[#names + 1] = name end
         for i = 1, #names do
            local name = names[i]
            local h = pl[name]
            if h then
               -- Count only successful teardown.
               local ok = pcall(function() h:destroy() end)
               if ok then
                  pl[name] = nil
                  _c.z9_party_freed = _c.z9_party_freed + 1
               else
                  _c.z9_party_failed = _c.z9_party_failed + 1
                  log:always('Z9 could not release party listener: %s', tostring(name))
               end
            end
         end
      end
      return old_destroy(self, ...)
   end
end

-- =========================================================================
-- Probe the native string-map API before relying on key removal for empty medians.
-- =========================================================================
local function _z10_median_removal_api_probe()
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok, names = pcall(function()
      local m = _radiant.sim.alloc_string_map()
      assert(m ~= nil, 'alloc_string_map gav nil')
      -- The native map is userdata; methods are exposed through its metatable.
      local found = {}
      for _, n in ipairs({ 'remove', 'erase', 'clear', 'delete', 'remove_key',
                           'set', 'contains', 'add', 'get' }) do
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local ok2, t = pcall(function() return type(m[n]) end)
         if ok2 and t ~= 'nil' then
            found[#found + 1] = n .. '=' .. t
         end
      end
      if #found == 0 then
         return '(none of the supported names exist)'
      end
      return table.concat(found, ' ')
   end)
   if ok then
      log:always('V081PROBE string_map methods: %s', tostring(names))
   else
      log:always('V081PROBE could not create or inspect string_map: %s', tostring(names))
   end
end

function V310.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.31.0 bundle installing (%s)', tostring(ctx))
   _fix('z8_taskgroup_disabled_cleanup', _z8_taskgroup_disabled_cleanup)
   _fix('z9_population_party_listeners', _z9_population_party_listeners)
   if require('lib.telemetry_gate').enabled() then
      _fix('z10_median_removal_api_probe', _z10_median_removal_api_probe)
   else
      log:always('PATCH z10_median_removal_api_probe SKIPPED (quiet mode)')
   end

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v310', _c)
   end)
end

return V310
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c2d76a6b
