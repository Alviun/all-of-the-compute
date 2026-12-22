-- Builds a transient copy of each recipe tree for client-side comparison.
-- The stock saved variables and remoting path remain authoritative.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v066shadow'))

local V066Shadow = {}

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local _installed = false
-- Every pcall outcome has a counter so failures remain visible.
local _c = { build_attempts = 0, builds = 0, build_err = 0, store_sets = 0, destroys = 0 }

local function _shadow()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v066_shadow'), require('lib.ace_version').why('v066_shadow'))
   local JIC = require 'stonehearth.services.server.job.job_info_controller'
   assert(type(JIC) == 'table', 'JobInfoController is missing')
   assert(type(JIC._build_craftable_recipe_list) == 'function',
      '_build_craftable_recipe_list is missing')
   assert(rawget(JIC, '_sperf_v066s') == nil, 'already shadowed')
   JIC._sperf_v066s = true

   local old = JIC._build_craftable_recipe_list
   JIC._build_craftable_recipe_list = function(self, ...)
      local rets = { old(self, ...) }
      _c.build_attempts = _c.build_attempts + 1
      -- Diagnostic failures must not affect the stock build.
      local ok_b = pcall(function()
         local tree = self._sv and self._sv.recipe_list
         if tree then
            self._sperf_shadow_tree = radiant.deep_copy(tree)
            if not self._sperf_recipe_store then
               self._sperf_recipe_store = radiant.create_datastore()
            end
            self._sperf_recipe_store:set_data({ recipe_list = self._sperf_shadow_tree })
            _c.store_sets = _c.store_sets + 1
            _c.builds = _c.builds + 1
         end
      end)
      if not ok_b then
         _c.build_err = _c.build_err + 1
      end
      return unpack(rets)
   end

   -- Release transient state with its controller.
   local dname = 'destroy'
   if type(rawget(JIC, 'destroy')) ~= 'function'
         and type(JIC.__user_destroy) == 'function' then
      dname = '__user_destroy'
   end
   local old_destroy = JIC[dname]
   if type(old_destroy) == 'function' then
      JIC[dname] = function(self, ...)
         pcall(function()
            self._sperf_shadow_tree = nil
            local store = self._sperf_recipe_store
            self._sperf_recipe_store = nil
            if store and type(store.destroy) == 'function' then
               pcall(function() store:destroy() end)
            end
            _c.destroys = _c.destroys + 1
         end)
         return old_destroy(self, ...)
      end
   end
end

function V066Shadow.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local enabled = radiant.util.get_config('v066_shadow', false)
   if enabled ~= true then
      return
   end

   local ok, err = pcall(_shadow)
   log:always('PATCH v066_shadow %s%s', ok and 'INSTALLED (dual build and transient store per job)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   -- Record the module set used by the comparison.
   pcall(function()
      local mods = radiant.resources.get_mod_list()
      log:always('V066SHADOW modlist: %s', table.concat(mods, ', '))
   end)

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v066shadow summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V066SHADOW %s build_attempts=%d builds=%d build_err=%d store_sets=%d destroys=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.build_attempts, _c.builds, _c.build_err, _c.store_sets, _c.destroys)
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

return V066Shadow
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fb00fef8
