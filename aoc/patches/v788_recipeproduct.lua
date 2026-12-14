--[[
   V-788 recipe product existence check without a native lookup (kill switch mods.aoc.v788_fix=false; default ON since
   2026-10-22: Ottoman census 3126/3126 equal to the native answer; census mods.aoc.v788_verify).

   ACE's JobInfoController:_initialize_recipe_data (stonehearth_ace/monkey_patches/ace_job_info_controller.lua
   :308-352) runs for every recipe of every crafter job per player on each load and calls
   radiant.resources.convert_to_canonical_path(first_product) only to feed radiant.verify (:327-328): the value is a
   truth test that the product alias resolves. After V-785 the catalog no longer warms those alias lookups, so each
   one is a cold native lookup on the server's restore path (sampled Ottoman load 2026-10-21: 0.44 s).

   While _initialize_recipe_data runs, convert_to_canonical_path answers with the path V-785's census-certified rule
   gives (V785.resolve) when the catalog of this VM loaded exactly that path successfully (V785.loaded: the file
   exists, so the native lookup would return the same non-nil string); every other input goes to ACE's function, which
   is restored when the method returns or raises. Pins: _initialize_recipe_data, ACE convert_to_canonical_path.
   MPGate latched: ACE's method. Server only, ACE-bound.
]]

local V788 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v788'))
local _installed = false
local _c = { calls = 0, answered = 0, native = 0, original_calls = 0, census_ok = 0, census_bad = 0 }
V788.counters = _c

local JIC_FILES = { 'stonehearth_ace/monkey_patches/ace_job_info_controller.lua' }
V788.PIN_INIT = { 308, 352, '7d52e7b9:1887' }
V788.PIN_CONVERT = { 58, 60, '43b3d029:178' }   -- stonehearth_ace/radiant/modules/resources.lua (as V-098)

local function latched_fn()
   local ok, MPG = pcall(function()
      local m = require 'lib.mp_gate'   -- not a tail call: env.lua resolves the requiring module from this frame
      return m
   end)
   if ok and type(MPG) == 'table' and type(MPG.latched) == 'function' then
      return function()
         local okl, v = pcall(MPG.latched)
         return not okl or v == true
      end
   end
   return function() return true end
end

local function _install()
   if radiant.util.get_config('v788_fix', true) == false and radiant.util.get_config('v788_verify', false) ~= true then
      log:always('PATCH v788_fix SKIPPED (kill switch mods.aoc.v788_fix=false)')
      return
   end
   local V785 = require 'patches.v785_catalog'   -- not a tail call (see latched_fn)
   assert(type(V785) == 'table' and type(V785.resolve) == 'function', 'V785 resolver missing')
   -- the instance that ran inside this VM's catalog owns the loaded-path set
   local cl = radiant.mods.require('stonehearth.lib.catalog.catalog_lib')
   local reg = type(cl) == 'table' and rawget(cl, '__v785')
   local owner = type(reg) == 'table' and type(reg.mod) == 'table' and reg.mod or V785
   assert(type(owner.loaded) == 'function', 'V785 loaded-path set missing')
   local JIC = radiant.mods.require('stonehearth.services.server.job.job_info_controller')
   assert(type(JIC) == 'table', 'JobInfoController missing')
   local orig = rawget(JIC, '_initialize_recipe_data')
   local res = radiant.resources
   local ace_convert = rawget(res, 'convert_to_canonical_path')
   local function pinned(fn, pin, files)
      if type(fn) ~= 'function' then return false end
      local d = debug.getinfo(fn, 'S')
      local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
      local file_ok = false
      for _, f in ipairs(files) do
         if src:sub(-#f) == f then file_ok = true end
      end
      return file_ok and d.linedefined == pin[1] and d.lastlinedefined == pin[2] and V785.body_hash(fn) == pin[3]
   end
   if not pinned(orig, V788.PIN_INIT, JIC_FILES) or not pinned(ace_convert, V788.PIN_CONVERT, V785.RES_FILES) then
      log:always('PATCH v788_fix SKIPPED (_initialize_recipe_data / convert_to_canonical_path drifted from ACE 0.9.6.22)')
      return
   end
   local resolve, loaded = V785.resolve, owner.loaded
   local verify = radiant.util.get_config('v788_verify', false) == true
   local router = function(uri, ...)
      _c.calls = _c.calls + 1
      if select('#', ...) == 0 then
         local ok, kind, p = pcall(resolve, uri)
         if ok and kind == 'json' and loaded(p) then
            _c.answered = _c.answered + 1
            if verify then
               -- census: the native answer next to the rule's, and the native one returned
               local nat = ace_convert(uri)
               if nat == p then _c.census_ok = _c.census_ok + 1 else _c.census_bad = _c.census_bad + 1 end
               return nat
            end
            return p
         end
      end
      _c.native = _c.native + 1
      return ace_convert(uri, ...)
   end
   local latched = latched_fn()
   V788._orig = orig
   JIC._initialize_recipe_data = function(self, ...)
      if latched() or rawget(res, 'convert_to_canonical_path') ~= ace_convert then
         _c.original_calls = _c.original_calls + 1
         return orig(self, ...)
      end
      res.convert_to_canonical_path = router
      local ok, err = pcall(orig, self, ...)
      -- owner-exact: a slot replaced during the window belongs to its new owner
      if rawget(res, 'convert_to_canonical_path') == router then res.convert_to_canonical_path = ace_convert end
      if not ok then error(err, 0) end
   end
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
      if verify then
         pcall(log.always, log, string.format('V788CENSUS calls=%d answered=%d native=%d census_ok=%d census_bad=%d original_calls=%d',
            _c.calls, _c.answered, _c.native, _c.census_ok, _c.census_bad, _c.original_calls))
      elseif _c.answered > 0 then
         pcall(log.always, log, string.format('V788 DELIVERED #1 recipe products: %d existence checks answered from the catalog, %d native', _c.answered, _c.native))
      end
   end)
   _installed = true
   log:always('PATCH v788_fix INSTALLED (recipe product checks answered from the catalog paths)')
end

function V788.install(ctx)
   if _installed or ctx ~= 'server' then return end
   local ok, err = pcall(_install)
   if not ok then
      pcall(function()
         local JIC = radiant.mods.require('stonehearth.services.server.job.job_info_controller')
         if V788._orig and type(JIC) == 'table' then JIC._initialize_recipe_data = V788._orig end
      end)
      log:always('PATCH v788_fix SKIPPED (fault: %s)', tostring(err))
   end
end

return V788
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7ed68741
