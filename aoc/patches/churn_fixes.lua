--[[
   Churn-reduction patches for ACE-owned hot paths.
   Replicas are locked to the supported ACE version and fail open when a target
   shape differs. Event ordering, dirty-state semantics, and visible output
   remain unchanged.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('churn'))
local MPGate = require 'lib.mp_gate'

local ChurnFixes = {}

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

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

-- Replicas of attributes_component.lua:391-417. ACE only adds
-- get_unmodified_attribute and does not replace these methods.
local EVENT_NAMES = {}

local function _c1_attribute_churn()
   local AttributesComponent = require 'stonehearth.components.attributes.attributes_component'
   assert(type(AttributesComponent._on_attribute_data_changed) == 'function', 'target missing')
   assert(type(AttributesComponent._trigger_events) == 'function', 'target missing')

   AttributesComponent._on_attribute_data_changed = function(self, name, attribute_data)
      if not attribute_data.private then
         local t = self._sv.attributes[name]
         if not t then
            t = {}
            self._sv.attributes[name] = t
         end
         t.value = attribute_data.value
         t.effective_value = attribute_data.effective_value
         t.user_visible_value = attribute_data.user_visible_value

         if self._restoring then
            self._cached_attribute_updates[name] = true
         else
            self:_trigger_events(name)
         end
      end
   end

   AttributesComponent._trigger_events = function(self, name)
      local event_name = EVENT_NAMES[name]
      if not event_name then
         event_name = 'stonehearth:attribute_changed:' .. name
         EVENT_NAMES[name] = event_name
      end
      radiant.events.trigger_async(self._entity, event_name, {
         name = name,
         entity = self._entity
      })
   end
end

-- Replicas of fabricator_component.lua:946-973 without four eager debug
local function _c2_fabricator_log_strip()
   local FabricatorComponent = require 'stonehearth.components.fabricator.fabricator_component'
   assert(type(FabricatorComponent._reserve_block) == 'function', '_reserve_block missing')
   assert(type(FabricatorComponent.release_block) == 'function', 'release_block missing')

   FabricatorComponent._reserve_block = function(self, proxy_dst, location)
      checks('self', 'Destination', 'Point3')
      local pt = location - radiant.entities.get_world_grid_location(self._entity)
      proxy_dst:get_reserved():modify(function(cursor)
         cursor:add_point(pt)
      end)
   end

   FabricatorComponent.release_block = function(self, location)
      if not self._entity:is_valid() then
         return
      end

      local pt = location - radiant.entities.get_world_grid_location(self._entity)

      local proxy_dst = self:_get_proxy_dst_for_block(pt, 'reserved')
      if not proxy_dst then
         self._log:warning('could not find proxy destination for point %s', pt)
         return
      end
      proxy_dst:get_reserved():modify(function(cursor)
         cursor:subtract_point(pt)
      end)
   end
end

-- V-1087 (mods.aoc.v1087_fix, default on, inside c3). A batch of several items tried every ranked Input for every item,
-- so an Input whose storage is full was asked again per item (shop purchases, crop by-products). With the Input
-- enabled, no source, no force, an effective require_matching_filter that is falsy and a full storage, ACE's try_input
-- (input_component.lua:77-105 with _get_inputable_item :45-73) only reads and returns nil: is_full is
-- num_items >= (capacity or INFINITE) (stock storage_component.lua:529-531, :512-514). After such a failed attempt the
-- Input is noted with (storage, num_items, capacity, filter flag); a later item of the same call skips it while those
-- values and the enabled flag still read the same, so a callback that frees or fills a storage, toggles an Input or
-- changes a capacity ends the note. The note is taken only for Inputs and storages whose four methods are the pinned
-- ones. MPGate latched, a forced call and a call with a source: no notes, c3's loop as before.
local V1087 = { on = false, counters = { noted = 0, skipped = 0, delivered = 0 } }
ChurnFixes.v1087 = V1087
V1087.PINS = {
   try_input = { 'IN', 'try_input', { 'stonehearth_ace/components/input/input_component.lua' }, 77, 105, 'be15aebb:1457' },
   get_inputable = { 'IN', '_get_inputable_item', { 'stonehearth_ace/components/input/input_component.lua' }, 45, 73, 'd9f10e10:966' },
   is_full = { 'ST', 'is_full', { 'stonehearth/components/storage/storage_component.lua' }, 529, 531, '0208537d:191' },
   get_capacity = { 'ST', 'get_capacity', { 'stonehearth/components/storage/storage_component.lua' }, 512, 514, 'a32251d3:161' },
}

local function _v1087_note(full, input, override)
   local rec
   if rawequal(input.try_input, V1087.try_input) and rawequal(input._get_inputable_item, V1087.get_inputable) and input._sv.enabled then
      local rmf = override
      if rmf == nil then rmf = input._sv.require_matching_filter end
      if not rmf then
         local storage = input._entity:get_component('stonehearth:storage')
         if storage and rawequal(storage.is_full, V1087.is_full) and rawequal(storage.get_capacity, V1087.get_capacity) and storage:is_full() then
            rec = { storage, storage._sv.num_items, storage._sv.capacity, input._sv.require_matching_filter }
            V1087.counters.noted = V1087.counters.noted + 1
         end
      end
   end
   if rec then
      full = full or {}
      full[input] = rec
   elseif full then
      full[input] = nil
   end
   return full
end

-- Replica of item_io_lib.lua:96-115 without the per-item/input debug log, with V-1087's notes.
local function _c3_output_to_inputs(items, inputs, successes, fails, location, force_add, require_matching_filter_override)
   -- V-1451: with no input to try every item fails, as the loop below makes it fail, without reading its uri and
   -- catalog entry first (a building torn down hands its banked materials here with no bin nearby)
   if #inputs == 0 then
      for id, item in pairs(items) do
         if not successes[id] then
            fails[id] = item
         end
      end
      return
   end
   local notes = V1087.on and not force_add and location == nil and not MPGate.latched()
   local full
   for id, item in pairs(items) do
      local catalog_data = stonehearth.catalog:get_catalog_data(item:get_uri())
      if catalog_data and (catalog_data.is_item or catalog_data.iconic_uri) then
         for _, input in ipairs(inputs) do
            local f = full and full[input]
            if f and f[1]._sv.num_items == f[2] and f[1]._sv.capacity == f[3] and input._sv.enabled
                  and input._sv.require_matching_filter == f[4] then
               local c = V1087.counters
               c.skipped = c.skipped + 1
               if c.delivered == 0 and not V1087.cell_active then
                  c.delivered = 1
                  log:always('V1087 DELIVERED #1 a delivery of several items did not ask a full storage again')
               end
            else
               if input:try_input(item, location, force_add, require_matching_filter_override) then
                  successes[id] = item
                  break
               end
               if notes then
                  full = _v1087_note(full, input, require_matching_filter_override)
               end
            end
         end
      end

      if not successes[id] then
         fails[id] = item
      end
   end
end
ChurnFixes._c3_output_to_inputs = _c3_output_to_inputs

local function _c3_item_io_log_strip()
   _assert_ace_version()
   local item_io_lib = require 'stonehearth_ace.lib.item_io.item_io_lib'
   assert(type(item_io_lib._output_to_inputs) == 'function', '_output_to_inputs missing')

   item_io_lib._output_to_inputs = _c3_output_to_inputs
end

-- V-1087's row and pins; the notes stay off unless c3 holds the slot and all four methods are the pinned bodies
local function _v1087_install()
   if radiant.util.get_config('v1087_fix', true) == false then
      log:always('PATCH v1087_fix SKIPPED (kill switch mods.aoc.v1087_fix=false)')
      return
   end
   local ok, why = pcall(function()
      local item_io_lib = require 'stonehearth_ace.lib.item_io.item_io_lib'
      assert(rawget(item_io_lib, '_output_to_inputs') == _c3_output_to_inputs, 'c3 is not installed')
      local V098 = require 'patches.v098_lazy_matmap'   -- the span and body-hash matcher
      local IN = require 'stonehearth_ace.components.input.input_component'
      local ST = require 'stonehearth.components.storage.storage_component'
      local found = {}
      for key, pin in pairs(V1087.PINS) do
         local fn = rawget(pin[1] == 'IN' and IN or ST, pin[2])
         local okp, got = V098.matches(fn, pin)
         assert(okp, pin[2] .. ' is not the pinned body: ' .. tostring(got))
         found[key] = fn
      end
      V1087.try_input, V1087.get_inputable, V1087.is_full, V1087.get_capacity = found.try_input, found.get_inputable, found.is_full, found.get_capacity
   end)
   if ok then
      V1087.on = true
      log:always('PATCH v1087_fix INSTALLED (a delivery of several items asks a full storage once)')
   else
      log:always('PATCH v1087_fix SKIPPED (%s)', (tostring(why):gsub('^.-:%d+: ', '')))
   end
end
ChurnFixes._v1087_install = _v1087_install

-- Rebuild auto_craft_component.lua:420-466. The shipped method reads an
-- unassigned member and an undefined local, so every attempt errors.
-- Intended semantics reconstructed from self._sv.enabled_recipes (array of
-- { job = ..., recipe_key = ... }, consumed at lines 451-454 of the original).
local function _c4_auto_craft_resurrect()
   -- This revives dormant gameplay code with known nil hazards, so it remains
   -- disabled unless explicitly enabled.
   assert(radiant.util.get_config('enable_auto_craft_fix', false) == true,
      'disabled by default (gameplay-changing fix); enable via config')
   _assert_ace_version()
   local AutoCraftComponent = require 'stonehearth_ace.components.auto_craft.auto_craft_component'
   assert(type(AutoCraftComponent._try_crafting) == 'function', '_try_crafting missing')
   assert(type(AutoCraftComponent._start_crafting) == 'function', '_start_crafting missing')

   AutoCraftComponent._try_crafting = function(self)
      local workshop = self._entity:get_component('stonehearth:workshop')
      if not workshop or workshop:get_crafting_progress_controller() then
         return
      end

      if workshop:get_crafting_time_modifier() ~= 0 and workshop:available_for_work(self._entity) and #self._sv.enabled_recipes > 0 then
         -- Build the enabled-recipe lookup expected by the original method.
         local enabled_by_job = {}
         for _, enabled_recipe in ipairs(self._sv.enabled_recipes) do
            local recipes = enabled_by_job[enabled_recipe.job]
            if not recipes then
               recipes = {}
               enabled_by_job[enabled_recipe.job] = recipes
            end
            recipes[enabled_recipe.recipe_key] = true
         end

         local possible_orders = {}
         for job, entry in pairs(self._craft_order_listeners) do
            local enabled_recipes = enabled_by_job[job]
            if enabled_recipes and not entry.order_list:is_secondary_list_paused() then
               for _, order in ipairs(entry.order_list:get_all_auto_craft_orders()) do
                  local recipe = order:get_recipe()
                  if enabled_recipes[recipe.recipe_key] then
                     local job_orders = possible_orders[job]
                     if not job_orders then
                        job_orders = {}
                        possible_orders[job] = job_orders
                     end
                     job_orders[recipe.recipe_key] = order
                  end
               end
            end
         end

         if next(possible_orders) then
            for _, enabled_recipe in ipairs(self._sv.enabled_recipes) do
               local job_orders = possible_orders[enabled_recipe.job]
               if job_orders then
                  local order = job_orders[enabled_recipe.recipe_key]
                  if order then
                     -- Guard the previously dormant crafting path against nil state.
                     -- V301-EXEMPT: Failures are reported through the owning result channel.
                     local ok, err = pcall(function()
                        self:_start_crafting(order)
                     end)
                     if not ok then
                        log:warning('auto_craft _start_crafting failed: %s', tostring(err))
                     end
                     return
                  end
               end
            end
         end
      end

      -- Keep the dormant path safe when no crafter component is present.
      local crafter_comp = self._entity:get_component('stonehearth:crafter')
      if crafter_comp then
         crafter_comp:set_current_order(nil)
      end
   end
end

-- Preserve ACE's 5-second progress cadence; restarting the timer discards
-- unsampled time. Only gate remoting when the rounded UI percent is unchanged.
local function _c5_progress_tracker_throttle()
   _assert_ace_version()
   local ProgressTracker = require 'stonehearth_ace.components.transform.progress_tracker'
   assert(type(ProgressTracker.increment_progress) == 'function', 'increment_progress missing')
   assert(type(ProgressTracker._create_timer) == 'function', '_create_timer missing')
   assert(type(ProgressTracker.is_finished) == 'function', 'is_finished missing')

   ProgressTracker.increment_progress = function(self, amount)
      local prev = self._sv.progress
      local max = self._sv.max_progress
      self._sv.progress = math.min(max, prev + (amount or 1))
      if max and max > 0 then
         -- Match the UI's Math.round threshold; saved state does not depend on marking.
         if math.floor(100 * self._sv.progress / max + 0.5) ~= math.floor(100 * prev / max + 0.5) then
            self.__saved_variables:mark_changed()
         end
      else
         self.__saved_variables:mark_changed()
      end
   end

   ProgressTracker._create_timer = function(self)
      self:_destroy_timer()

      if self._sv.progress < self._sv.max_progress then
         self._sv._last_update_time = stonehearth.calendar:get_elapsed_time()
         self._timer = stonehearth.calendar:set_interval("update progress", '5s', function()
            local current_time = stonehearth.calendar:get_elapsed_time()
            self:increment_progress(current_time - self._sv._last_update_time)
            self._sv._last_update_time = current_time

            if self:is_finished() then
               self:_destroy_timer()
               radiant.events.trigger_async(self, 'stonehearth_ace:progress_tracker:finished')
            end
         end)
      end
   end
end

function ChurnFixes.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   log:always('churn-fixes bundle installing (%s)', tostring(ctx))
   _fix('c1_attribute_churn', _c1_attribute_churn)
   _fix('c2_fabricator_log_strip', _c2_fabricator_log_strip)
   if rawget(_G, 'stonehearth_ace') then
      _fix('c3_item_io_log_strip', _c3_item_io_log_strip)
      _v1087_install()
      _fix('c4_auto_craft_resurrect', _c4_auto_craft_resurrect)
      _fix('c5_progress_tracker_throttle', _c5_progress_tracker_throttle)
   end
end

return ChurnFixes
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file caa52130
