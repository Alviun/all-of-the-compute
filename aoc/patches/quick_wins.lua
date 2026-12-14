--[[
   Small, isolated hot-path optimizations.

   Cached compiler results and value gates retain the original outputs. ACE
   replicas are version-locked and fail open on incompatible method shapes.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('quickwin'))
local MPGate = require 'lib.mp_gate'

local QuickWins = {}

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
   return ok
end

local function _assert_ace_version()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   local version = info and tostring(info.version)
   assert(require('lib.ace_version').known(version, _aoc_pin_name),
      string.format('ACE %s != locked %s', tostring(version), ACE_VERSION_LOCK))
end

-- Cache equation templates instead of calling loadstring on every evaluation
-- (attributes_component.lua:253-257).
-- NaN and missing variables still read as 0, matching the original
-- _substitute_for_variables fallback).
local EQ_CACHE = {}

local function _q1_equation_cache()
   local AttributesComponent = require 'stonehearth.components.attributes.attributes_component'
   assert(type(AttributesComponent._evaluate_equation) == 'function', '_evaluate_equation missing')
   assert(type(AttributesComponent.get_attribute) == 'function', 'get_attribute missing')

   AttributesComponent._evaluate_equation = function(self, equation)
      local fn = EQ_CACHE[equation]
      if not fn then
         local body = string.gsub(equation, "([%a_]+)", "get('%1')")
         fn = loadstring('return function(get) return ' .. body .. ' end')()
         EQ_CACHE[equation] = fn
      end
      local getter = self._sperf_attr_getter
      if not getter then
         getter = function(name)
            local value = self:get_attribute(name)
            if value and value == value then
               return value
            end
            return 0
         end
         self._sperf_attr_getter = getter
      end
      return fn(getter)
   end
end

-- V-1334 (kill switch v1334_fix, default on; row v1334_conversation): the range test uses the engine's
-- distance_to_squared when both grid locations are one class verified by patches/v1334_merchant.lua's
-- distance_forms() (the same value without the temporary difference point); any other pair keeps the subtraction.
local _q2_forms = nil
local _q2_c = { checks = 0, points_saved = 0, delivered = 0, loc_reused = 0 }
QuickWins.counters1334 = _q2_c
-- V-1478's follow-up (CR-905, Codex G-1446 #2): while V-1478 runs one synchronous partner pick it sets
-- QuickWins._pick = { entity = <the initiator> }; the initiator's grid location is then read once, when the first
-- candidate needs it, and reused for the other candidates of that pick. Every other range test reads it as before.
QuickWins._pick = nil
QuickWins._cell_active = false

-- Reject distant entities before the native line-of-sight and topology tests.
local function _q2_conversation_range()
   local ConversationService = require 'stonehearth.services.server.conversation.conversation_service'
   assert(type(ConversationService._is_in_range) == 'function', '_is_in_range missing')
   -- _physics is an engine-provided server global. Validate it during install
   -- so a missing binding cannot fail the first social check.
   assert(_physics ~= nil and type(_physics.has_line_of_sight) == 'function', '_physics global missing')

   ConversationService._is_in_range = function(self, entity, target)
      local target_location = radiant.entities.get_world_grid_location(target)
      local entity_location
      local pick = QuickWins._pick
      if pick and rawequal(pick.entity, entity) then
         entity_location = pick.loc
         if entity_location == nil then
            entity_location = radiant.entities.get_world_grid_location(entity) or false
            pick.loc = entity_location
         else
            _q2_c.loc_reused = _q2_c.loc_reused + 1
         end
         if entity_location == false then entity_location = nil end
      else
         entity_location = radiant.entities.get_world_grid_location(entity)
      end
      if not target_location or not entity_location then
         return false
      end

      local range = stonehearth.constants.conversation.MAX_FRIEND_DISTANCE
      local mt = _q2_forms and getmetatable(entity_location)
      local dist = mt and _q2_forms[mt]
      local d2
      if dist and rawequal(getmetatable(target_location), mt) and not MPGate.latched_for('v1334_fix') then
         d2 = dist(entity_location, target_location)
         _q2_c.points_saved = _q2_c.points_saved + 1
         if _q2_c.delivered == 0 and not QuickWins._cell_active then
            _q2_c.delivered = 1
            pcall(function() log:always('V1334 DELIVERED #1 conversation: a conversation range check compared the distance squared without a difference point') end)
         end
      else
         d2 = (entity_location - target_location):length_squared()
      end
      _q2_c.checks = _q2_c.checks + 1
      if d2 > range * range then
         return false
      end

      if not _physics:has_line_of_sight(entity, target) then
         return false
      end

      if not _radiant.sim.topology.are_connected(entity, target) then
         return false
      end

      return true
   end
end

local function _v1334_conversation()
   _q2_forms = nil
   QuickWins.v1334 = false
   if radiant.util.get_config('v1334_fix', true) == false then
      log:always('PATCH v1334_conversation SKIPPED (kill switch mods.aoc.v1334_fix=false)')
      return
   end
   local ok, forms, why = pcall(function() return require('patches.v1334_merchant').distance_forms() end)
   if ok and forms then
      _q2_forms = forms
      QuickWins.v1334 = true
      pcall(function() require('lib.perf_counters').register('v1334_conversation', _q2_c) end)
      log:always('PATCH v1334_conversation INSTALLED (a conversation range check compares the distance squared by the engine, no difference point)')
   else
      log:always('PATCH v1334_conversation SKIPPED err=%s', tostring(ok and why or forms))
   end
end
QuickWins._v1334_conversation = _v1334_conversation

-- Replica of ace_storage_component.lua:351-358 without the eager tostring log.
local function _q3_storage_log_strip()
   _assert_ace_version()
   local StorageComponent = require 'stonehearth.components.storage.storage_component'
   assert(type(StorageComponent.reconsider_entity_in_filter_caches) == 'function',
      'reconsider_entity_in_filter_caches missing (ACE method)')

   StorageComponent.reconsider_entity_in_filter_caches = function(self, item_id, item)
      for filter_fn, cache in pairs(self._storage_filter_cache) do
         rawset(cache.passed, item_id, nil)
         rawset(cache.untested, item_id, item)
      end
   end
end

-- Replica of water_signal.lua:344-390 with cached method names and no per-tick
-- string construction. Monitor type lists match its version-locked locals.
-- Cache method names rather than function references so later class patches
-- still take effect through the metatable lookup.
local WATER_MONITOR_TYPES = { 'water_exists', 'water_volume', 'water_surface_level' }
local WATERFALL_MONITOR_TYPES = { 'waterfall_exists', 'waterfall_volume' }
local MONITOR_FNS = {}

local function _q4_water_signal_tick()
   _assert_ace_version()
   local WaterSignal = require 'stonehearth_ace.components.signals.water_signal'
   assert(type(WaterSignal._on_tick_water_signal) == 'function', '_on_tick_water_signal missing')
   assert(type(WaterSignal._get_water) == 'function', '_get_water missing')

   for _, list in ipairs({ WATER_MONITOR_TYPES, WATERFALL_MONITOR_TYPES }) do
      for _, check in ipairs(list) do
         assert(type(WaterSignal['set_' .. check]) == 'function', 'set_' .. check .. ' missing')
         assert(type(WaterSignal['get_' .. check]) == 'function', 'get_' .. check .. ' missing')
         MONITOR_FNS[check] = {
            set = 'set_' .. check,
            get = 'get_' .. check,
         }
      end
   end

   WaterSignal._on_tick_water_signal = function(self, waters, waterfalls)
      if not self._sv._signal_region or not next(self._sv._monitor_types) then
         return
      end

      local region = self._sv._world_signal_region
      if not region then
         self:_reset()
         return
      end

      self._processing_on_tick = true

      local water_components, waterfall_components = self:_get_water(region, waters, waterfalls)
      local changes = {}

      local monitor_types = self._sv._monitor_types
      for _, check in ipairs(WATER_MONITOR_TYPES) do
         if monitor_types[check] then
            local fns = MONITOR_FNS[check]
            if self[fns.set](self, water_components) then
               changes[check] = { value = self[fns.get](self) }
            end
         end
      end

      for _, check in ipairs(WATERFALL_MONITOR_TYPES) do
         if monitor_types[check] then
            local fns = MONITOR_FNS[check]
            if self[fns.set](self, waterfall_components) then
               changes[check] = { value = self[fns.get](self) }
            end
         end
      end

      if next(changes) then
         if self._change_cb then
            self._change_cb(changes)
         end
         self._processing_on_tick = false
         return changes
      end
      self._processing_on_tick = false
   end
end

function QuickWins.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   log:always('quick-wins bundle installing (%s)', tostring(ctx))
   _fix('q1_equation_template_cache', _q1_equation_cache)
   if _fix('q2_conversation_range_order', _q2_conversation_range) then
      _v1334_conversation()
   end
   if rawget(_G, 'stonehearth_ace') then
      _fix('q3_storage_reconsider_log_strip', _q3_storage_log_strip)
      _fix('q4_water_signal_fn_cache', _q4_water_signal_tick)
   end
end

return QuickWins
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file df35c0c3
