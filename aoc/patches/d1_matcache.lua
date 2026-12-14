
local D1 = {}

local _installed = false
local _c = { calls = 0, cache_hits = 0, cache_builds = 0, dynamic_scans = 0,
             empty_gates = 0 }
D1.counters = _c

local _count_on = false
local _cache = {}
local _gen = nil

local function _get_class()
   local RT = radiant.mods.require('stonehearth.services.server.inventory.resource_material_tracker')
   assert(type(RT) == 'table', 'ResourceMaterialTracker saknas')
   return RT
end

local function _guard(fn, file, from, to, name)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true)
      and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _install(RT)
   _guard(RT.create_key_for_entity, 'ace_resource_material_tracker', 7, 32,
      'create_key_for_entity')
   _guard(radiant.entities.is_material, 'entities', 1360, 1373, 'is_material')
   assert(type(stonehearth.catalog) == 'table' or type(stonehearth.catalog) == 'userdata',
      'catalog saknas')
   -- 2026-12-01 (V-1263 for D1): the memo stands in for is_material on an entity without a material component, which is
   -- the catalog's is_material on the entity's uri (entities.lua:1371-1372). ACE's catalog (catalog_service.lua:93-106
   -- and get_material_object :108-115, the same in 0.9.6.21b and 0.9.6.22b) reads the catalog data that catalog_lib
   -- fills at load (entity scripts too, at load): one answer per uri for the session. With these three bodies pinned no
   -- mod list is needed.
   _guard(stonehearth.catalog.is_material, 'catalog_service', 93, 106, 'catalog is_material')
   _guard(stonehearth.catalog.get_material_object, 'catalog_service', 108, 115, 'catalog get_material_object')
   assert(type(stonehearth.constants.resources) == 'table', 'constants.resources saknas')

   local V211 = require 'patches.v211_leases'
   assert(type(V211._census_ok) == 'function', 'V211._census_ok saknas')
   if V211.census_required() then
      local ok_census, unknown = V211._census_ok(radiant.resources.get_mod_list(), nil)
      assert(ok_census, 'okänd mod i stacken: ' .. tostring(unknown))
   end

   D1._stock_key = RT.create_key_for_entity
   _cache = {}
   _gen = stonehearth.constants.resources

   RT.create_key_for_entity = function(self, entity, storage)
      assert(entity:is_valid(), 'entity is not valid.')

      local in_reachable_storage
      local on_ground = self:_is_item_on_ground(entity)

      if storage and not storage:get_component('stonehearth_ace:consumer') then
         -- If this item is in a storage that is not a crafter's ingredient storage,
         -- it should become available eventually
         local storage_component = storage:get_component('stonehearth:storage')
         if storage_component and storage_component:get_type() ~= 'crafter_backpack' and storage_component:allow_item_removal() then
            in_reachable_storage = true
         end
      end

      local keys = {}
      if in_reachable_storage or on_ground then
         if _count_on then
            _c.calls = _c.calls + 1
         end
         local resources = stonehearth.constants.resources
         if resources ~= _gen then
            _cache = {}
            _gen = resources
         end
         if entity:get_component('stonehearth:material') then
            if _count_on then
               _c.dynamic_scans = _c.dynamic_scans + 1
            end
            for material, _ in pairs(resources) do
               if radiant.entities.is_material(entity, material) then
                  table.insert(keys, material)
               end
            end
         else
            local uri = entity:get_uri()
            local master = _cache[uri]
            if master == nil then
               master = {}
               for material, _ in pairs(resources) do
                  if radiant.entities.is_material(entity, material) then
                     table.insert(master, material)
                  end
               end
               _cache[uri] = master
               if _count_on then
                  _c.cache_builds = _c.cache_builds + 1
               end
            else
               if _count_on then
                  _c.cache_hits = _c.cache_hits + 1
               end
            end
            for i = 1, #master do
               keys[i] = master[i]
            end
         end
      elseif _count_on then
         _c.empty_gates = _c.empty_gates + 1
      end

      return keys
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('d1 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('D1COUNTERS %s calls=%d cache_hits=%d cache_builds=%d dynamic_scans=%d empty_gates=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.calls, _c.cache_hits, _c.cache_builds, _c.dynamic_scans, _c.empty_gates)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local RESOURCE_URI = 'stonehearth:resources:wood:oak_log'

local function _mk_item(uri, material_comp, valid)
   return {
      is_valid = function() return valid ~= false end,
      get_uri = function() return uri end,
      get_id = function() return 4711 end,
      get_component = function(_, name)
         if name == 'stonehearth:material' then
            return material_comp
         end
         return nil
      end,
   }
end

local function _mk_tracker(RT, on_ground)
   local f = setmetatable({}, { __index = RT })
   f._is_item_on_ground = function() return on_ground end
   return f
end

local function _mk_storage(consumer, stype, removal)
   return {
      get_component = function(_, name)
         if name == 'stonehearth_ace:consumer' then
            return consumer and {} or nil
         end
         if name == 'stonehearth:storage' then
            return { get_type = function() return stype end,
                     allow_item_removal = function() return removal end }
         end
      end,
   }
end

local function _arr_eq(a, b)
   if #a ~= #b then
      return false
   end
   for i = 1, #a do
      if a[i] ~= b[i] then
         return false
      end
   end
   return true
end

local function _run_cell(k)
   local RT = _get_class()
   local stock = D1._stock_key
   if not stock then
      return
   end
   local saved_count = _count_on
   _count_on = true

   local f = _mk_tracker(RT, true)
   local e = _mk_item(RESOURCE_URI, nil)
   local k1 = f:create_key_for_entity(e, nil)
   local hits1 = _c.cache_hits
   local k2 = f:create_key_for_entity(e, nil)
   local kS = stock(f, e, nil)
   k.key_parity = (#k1 > 0 and _arr_eq(k1, kS) and _arr_eq(k2, kS)
      and _c.cache_hits == hits1 + 1
      and not rawequal(k1, k2)) and 1 or 0

   k1[1] = 'aoc_mutated'
   table.insert(k1, 'aoc_extra')
   local k3 = f:create_key_for_entity(e, nil)
   k.mutation_isolated = _arr_eq(k3, kS) and 1 or 0

   local any_key = next(stonehearth.constants.resources)
   local dyn = { is = function(_, material) return material == any_key end }
   local ed = _mk_item(RESOURCE_URI, dyn)
   local dyn0 = _c.dynamic_scans
   local hitsA = _c.cache_hits
   local kD = f:create_key_for_entity(ed, nil)
   local kDS = stock(f, ed, nil)
   local k4 = f:create_key_for_entity(e, nil)
   k.dynamic_stock = (_c.dynamic_scans == dyn0 + 1 and _arr_eq(kD, kDS)
      and #kD == 1 and kD[1] == any_key
      and _c.cache_hits == hitsA + 1 and _arr_eq(k4, kS)) and 1 or 0

   local ok4 = true
   local cases = {
      { tracker = _mk_tracker(RT, false), storage = nil, expect_empty = true },
      { tracker = _mk_tracker(RT, false), storage = _mk_storage(true, 'public', true), expect_empty = true },
      { tracker = _mk_tracker(RT, false), storage = _mk_storage(false, 'crafter_backpack', true), expect_empty = true },
      { tracker = _mk_tracker(RT, false), storage = _mk_storage(false, 'public', false), expect_empty = true },
      { tracker = _mk_tracker(RT, false), storage = _mk_storage(false, 'public', true), expect_empty = false },
   }
   for _, case in ipairs(cases) do
      local eP = _mk_item(RESOURCE_URI, nil)
      local rP = case.tracker:create_key_for_entity(eP, case.storage)
      local rS = stock(case.tracker, eP, case.storage)
      if not _arr_eq(rP, rS) or (case.expect_empty and #rP ~= 0)
         or (not case.expect_empty and #rP == 0) then
         ok4 = false
      end
   end
   k.storage_gates = ok4 and 1 or 0

   local eu = _mk_item('aoc:no:such:uri', nil)
   local rU = f:create_key_for_entity(eu, nil)
   local rUS = stock(f, eu, nil)
   local builds5 = _c.cache_builds
   local saved_gen = _gen
   _gen = nil   -- Simulated generation change forces a full rebuild.
   local rAfter = f:create_key_for_entity(e, nil)
   _gen = saved_gen
   k.nil_and_rebuild = (#rU == 0 and #rUS == 0
      and _c.cache_builds == builds5 + 1 and _arr_eq(rAfter, kS)) and 1 or 0

   local defect1 = {}
   for i = 1, #kS - 1 do
      defect1[i] = kS[i]
   end
   local defect2 = {}
   for i = 1, #kS do
      defect2[i] = kS[i]
   end
   defect2[#defect2 + 1] = 'aoc_foreign'
   k.control_seen = ((not _arr_eq(defect1, kS))
      and (not _arr_eq(defect2, kS))) and 1 or 0

   _count_on = saved_count
end

function D1.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('d1'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH d1_matcache_fix SKIPPED (ACE absent)')
      return
   end

   -- Modstack guard as a PLANNED skip (fail-closed by design; the
   -- assert form read as an unplanned error when player content mods
   -- joined the stack, field 2026-08-22).
   do
      -- Plain require: the sandboxed require resolves module names via
      -- the CALLING frame, so pcall(require, ...) returns nil (field
      -- crash 2026-08-22 in v064_gate:264).
      local V211 = require 'patches.v211_leases'
      -- with V-1263 on (mods.aoc.v1263_fix, default) D1 proves its own surface instead (the pins in _install)
      if V211 and type(V211._census_ok) == 'function' and V211.census_required() then
         local okC, unknown = V211._census_ok(radiant.resources.get_mod_list(), nil)
         if not okC then
            log:always('PATCH d1_matcache_fix SKIPPED (modstack-guard, fail-closed by design: %s)', tostring(unknown))
            return
         end
      end
   end

   if radiant.util.get_config('d1_matcache_fix', true) == true then
      local ok, err = pcall(function()
         _install(_get_class())
      end)
      log:always('PATCH d1_matcache_fix %s%s',
         ok and ('INSTALLED (per-uri material key memo; ' .. (require('patches.v211_leases').census_required()
            and 'modstack censused)' or 'its own pins, no mod list)')) or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         local tele = radiant.util.get_config('d1_matcache_telemetry', false) == true
         _count_on = tele or require('lib.telemetry_gate').enabled()
         if tele then
            _start_telemetry(log)
         end
      end
   else
      log:always('PATCH d1_matcache_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('d1_matcache_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('d1_nonce', 'none'))
      radiant.set_realtime_timer('d1 cell start', 25000, function()
         local k = { key_parity = -1, mutation_isolated = -1, dynamic_stock = -1,
                     storage_gates = -1, nil_and_rebuild = -1,
                     control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('D1CELL korfel: %s', tostring(errc))
         end
         log:always('D1CELL RESULT nonce=%s schema=2 key_parity=%d mutation_isolated=%d dynamic_stock=%d storage_gates=%d nil_and_rebuild=%d control_seen=%d err=%d',
            nonce, k.key_parity, k.mutation_isolated, k.dynamic_stock,
            k.storage_gates, k.nil_and_rebuild, k.control_seen, k.err)
      end)
   end
end

return D1
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dac6908d
