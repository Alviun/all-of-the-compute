--[[
   Server fixes for unbounded filter-cache growth.

   Stable filter identities are derived only from behavior-complete keys.
   ACE actions are version-locked, and diagnostic counters remain optional.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v220'))

local V220 = {}

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local _c = { y1_thinks = 0, y1_owners = 0, y4_creates = 0, y4_distinct = 0,
             -- Keep distinct filters separated by the complete key shape.
             -- Only identity-keyed entries can grow with closure identity.
             y4_identity_keys = 0, y4_semantic_keys = 0,
             y4_by_desc = {} }

local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _assert_ace_version()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   local version = info and tostring(info.version)
   assert(require('lib.ace_version').known(version, _aoc_pin_name),
      string.format('ACE %s != locked %s', tostring(version), ACE_VERSION_LOCK))
end

-- =========================================================================
-- Stable harvest filter identity per owner instead of per think.
-- =========================================================================
local function _y1_harvest_stable_filter()
   _assert_ace_version()

   -- The module returns a compound-action factory, which exposes its base class
   -- through _base_action.
   local factory = radiant.mods.require('stonehearth.ai.actions.harvest_field_action')
   assert(type(factory) == 'table', 'harvest_field_action factory is missing')
   local HarvestField = rawget(factory, '_base_action')
   assert(type(HarvestField) == 'table', '_base_action is missing (compound_action_factory.lua:39)')
   assert(HarvestField.does == 'stonehearth:harvest_field', 'unexpected action: ' .. tostring(HarvestField.does))
   assert(type(HarvestField.start_thinking) == 'function', 'start_thinking is missing')
   assert(rawget(HarvestField, '_sperf_old_start_thinking') == nil, 'already patched')
   assert(type(stonehearth.ai.filter_from_key) == 'function', 'filter_from_key is missing')

   -- Cache one implementation per owner because filter_from_key retains only
   -- the first implementation and would discard later closures.
   -- Avoid the remaining allocation on registry hits.
   local _impl_by_owner = {}

   HarvestField._sperf_old_start_thinking = HarvestField.start_thinking
   HarvestField.start_thinking = function(self, ai, entity, args)
      local owner = entity:get_player_id()

      local impl = _impl_by_owner[owner]
      if impl == nil then
         -- Preserve ACE harvest_field_action.lua:22-35.
         impl = function(item)
            if owner ~= '' and item:get_player_id() ~= owner then
               -- not owned by the right person
               return false
            end
            if item:get_uri() == 'stonehearth:farmer:field_layer:harvestable' then
               -- ACE: verify that the field has harvesting enabled.
               local farmer_field_layer = item:get_component('stonehearth:farmer_field_layer')
               local farmer_field = farmer_field_layer and farmer_field_layer:get_farmer_field()
               return farmer_field and farmer_field:is_harvest_enabled()
            end

            return false
         end
         _impl_by_owner[owner] = impl
         _c.y1_owners = _c.y1_owners + 1
      end

      _c.y1_thinks = _c.y1_thinks + 1
      ai:set_think_output({
         filter_fn = stonehearth.ai:filter_from_key('stonehearth_ace:harvest_field', owner, impl)
      })
   end
end

-- =========================================================================
-- Count spatial-cache calls and distinct filter identities without changing
-- arguments, return values, or ordering.
-- =========================================================================
local function _y4_spatial_cache_census()
   local ai = stonehearth.ai
   assert(type(ai) == 'table', 'stonehearth.ai is missing')
   assert(type(ai.create_spatial_cache) == 'function', 'create_spatial_cache is missing')
   assert(rawget(ai, '_sperf_old_create_spatial_cache') == nil, 'already patched')

   local seen = setmetatable({}, { __mode = 'k' })   -- Weak keys must not retain filters.
   ai._sperf_old_create_spatial_cache = ai.create_spatial_cache
   ai.create_spatial_cache = function(self, filter_fn, filter_key, description)
      _c.y4_creates = _c.y4_creates + 1
      if filter_fn ~= nil and seen[filter_fn] == nil then
         seen[filter_fn] = true
         _c.y4_distinct = _c.y4_distinct + 1
         -- Description identifies callsites; distinct filters reveal retained caches.
         local d = tostring(description or '(none)')
         _c.y4_by_desc[d] = (_c.y4_by_desc[d] or 0) + 1

         -- Semantic keys are reusable; function-address keys identify per-closure caches.
         local k = tostring(filter_key or '')
         if k:match('^function: ') or k:match('^table: ') then
            _c.y4_identity_keys = _c.y4_identity_keys + 1
            local dk = d .. '#identitet'
            _c.y4_by_desc[dk] = (_c.y4_by_desc[dk] or 0) + 1
         else
            _c.y4_semantic_keys = _c.y4_semantic_keys + 1
         end
      end
      return self:_sperf_old_create_spatial_cache(filter_fn, filter_key, description)
   end
end

local function _benchmark_armed()
   local sp = rawget(_G, 'aoc')
   local bench = sp and sp.benchmark
   return bench ~= nil and type(bench.is_armed) == 'function' and bench.is_armed() == true
end

local function _start_counter_reporting()
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v220 counters', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if ticks % 12 == 0 or finished then
         -- Growth in distinct filters should follow owners, not think count.
         log:always('V220COUNTERS %s y1_thinks=%d y1_owners=%d y4_creates=%d y4_distinct=%d',
            finished and 'FINAL' or 'SUMMARY', _c.y1_thinks, _c.y1_owners,
            _c.y4_creates, _c.y4_distinct)
         if finished then
            -- Record which caller creates permanent caches; sorting is unnecessary.
            -- Keep reporting cheap; offline analysis performs sorting.
            for d, n in pairs(_c.y4_by_desc) do
               log:always('V220CACHESRC n=%d desc=%s', n, d)
            end
         end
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

function V220.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   _fix('y1_harvest_stable_filter', _y1_harvest_stable_filter)
   if require('lib.telemetry_gate').enabled() then
      _fix('y4_spatial_cache_census', _y4_spatial_cache_census)
   else
      log:always('PATCH y4_spatial_cache_census SKIPPED (quiet mode)')
   end

   -- Publish census values with the other engine counters. Missing publisher
   -- support must not disable the installed patch.
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v220', _c)
   end)
   if _benchmark_armed() then
      _start_counter_reporting()
   end
end

return V220
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 633f8874
