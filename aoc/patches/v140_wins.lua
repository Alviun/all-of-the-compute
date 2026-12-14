--[[
   Hearthling hot-path gates for thoughts, observers, and periodic work.

   A thought is skipped only when runtime data proves it has no duration,
   stacking, time-average, or mutually compatible state. Unknown data follows
   the original path.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v140'))

local V140 = {}

local RF = require 'lib.runtime_fault'
local MPGate = require 'lib.mp_gate'
local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   elseif type(err) == 'string' and err:find('!= locked', 1, true) then
      log:always('PATCH %s SKIPPED (VERSION_LOCK) err=%s', name, tostring(err))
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
-- Gate redundant thought updates in the stock happiness component.
-- Skip this target without ACE.
-- =========================================================================

-- Only keys whose call sites can rewrite unchanged state are gated.
local H1_CANDIDATES = {
   -- vanilla sleepiness_observer.lua:63-69 + ACE :34-40
   ['stonehearth:thoughts:sleepiness:fatigued'] = true,
   ['stonehearth:thoughts:sleepiness:tired'] = true,
   ['stonehearth:thoughts:sleepiness:neutral'] = true,
   ['stonehearth:thoughts:sleepiness:exhausted'] = true,
   -- ACE sleepiness dreams, evaluated once per sleep hour.
   ['stonehearth:thoughts:sleepiness:bad_dream'] = true,
   ['stonehearth:thoughts:sleepiness:good_dream'] = true,
   -- ACE thirst_component.lua:36-42
   ['stonehearth_ace:thoughts:thirst:sated'] = true,
   ['stonehearth_ace:thoughts:thirst:very_thirsty'] = true,
   ['stonehearth_ace:thoughts:thirst:thirsty'] = true,
   ['stonehearth_ace:thoughts:thirst:neutral'] = true,
   -- ACE can repeatedly add the same mutually exclusive neutral-health thought.
   ['stonehearth:thoughts:health:neutral'] = true,
}

-- Validate each key lazily before enabling its fast path.
local _h1_eligible = {}

local function _h1_is_eligible(self, thought_key)
   local cached = _h1_eligible[thought_key]
   if cached ~= nil then
      return cached
   end

   local ok, result = pcall(function()
      local category_name, thought_name = self:_parse_thought_key(thought_key)
      if not category_name or not thought_name then
         return false   -- Threshold and time-average keys resolve later.
      end
      local category = self:get_category_data(category_name)
      if not category or category.time_average or not category.mutually_exclusive then
         return false
      end
      local data = self:get_thought_data_for_key(thought_key)
      if not data or data.duration or data.stackable then
         return false   -- Expiring or stackable thoughts must never be gated.
      end
      return true
   end)

   local eligible = (ok and result) or false
   if not ok then
      RF.once('v140.h1_eligible', result)
   end
   _h1_eligible[thought_key] = eligible
   if not eligible then
      log:always('h1: key %s is not safe to gate; retaining the stock path',
         tostring(thought_key))
   end
   return eligible
end

local function _h1_thought_gate()
   local Happiness = radiant.mods.require('stonehearth.components.happiness.happiness_component')
   assert(type(Happiness.add_thought) == 'function', 'add_thought missing')
   assert(type(Happiness.has_thought) == 'function', 'has_thought missing')
   assert(type(Happiness._parse_thought_key) == 'function', '_parse_thought_key missing')
   assert(type(Happiness.get_category_data) == 'function', 'get_category_data missing')
   assert(type(Happiness.get_thought_data_for_key) == 'function', 'get_thought_data_for_key missing')
   assert(rawget(Happiness, '_sperf_old_add_thought') == nil, 'already patched')

   local old_add_thought = Happiness.add_thought
   Happiness._sperf_old_add_thought = old_add_thought
   Happiness.add_thought = function(self, thought_key, options)
      -- All known call sites pass no options; unknown options fail open.
      -- Unknown payloads always use the stock path.
      if options == nil and H1_CANDIDATES[thought_key]
            and _h1_is_eligible(self, thought_key)
            and self:has_thought(thought_key) then
         return   -- Already active with no expiry to refresh.
      end
      return old_add_thought(self, thought_key, options)
   end
end

-- =========================================================================
-- Stock activate replica that owns and releases the recipe_revealed listener.
-- =========================================================================
local function _h3_appeal_listener_leak()
   local Appeal = radiant.mods.require('stonehearth.components.appeal.appeal_component')
   assert(type(Appeal.activate) == 'function', 'activate missing')
   assert(type(Appeal.destroy) == 'function', 'destroy missing')
   assert(type(Appeal._sample_environment) == 'function', '_sample_environment missing')
   assert(type(Appeal._update_effective_appeal) == 'function', '_update_effective_appeal missing')
   assert(type(Appeal._reveal_item_preference) == 'function', '_reveal_item_preference missing')
   assert(rawget(Appeal, '_sperf_old_activate') == nil, 'already patched')

   local is_entity_suspended = radiant.entities.is_entity_suspended
   local appeal_constants = stonehearth.constants.appeal
   assert(appeal_constants and appeal_constants.MIN_DISTANCE_BETWEEN_APPEAL_SAMPLES,
      'appeal constants missing')

   Appeal._sperf_old_activate = Appeal.activate
   Appeal.activate = function(self)
      -- Resample appeal whenever we've moved far enough.
      self._position_trace = radiant.entities.trace_grid_location(self._entity, 'appeal position trace')
                  -- since the event is async, new_location might be off by one cycle
                  :on_changed(function(new_location)
                     -- V-1251: the distance test first. It passes one cell change in eight (V-1165), and the
                     -- suspension lookup below is a read whose answer only matters when a sample would be taken.
                     -- Stock's order is kept whenever one of the two locations is missing.
                     local last_location = self._last_location
                     if V140._v1251 and new_location and last_location then
                        local step = V140._appeal_step() or appeal_constants.MIN_DISTANCE_BETWEEN_APPEAL_SAMPLES
                        local dist = new_location:distance_to(last_location)
                        if not (dist and dist >= step) then
                           V140._v1251_early(dist, step)
                           return
                        end
                        if is_entity_suspended(self._entity) then
                           return
                        end
                        V140._appeal_sampled(dist)
                        self._last_location = new_location
                        self:_sample_environment()
                        return
                     end
                     if is_entity_suspended(self._entity) then
                        return
                     end
                     -- V-1165: the distance walked between two samples (the game's 4, or the option's)
                     local min_distance = V140._appeal_step() or appeal_constants.MIN_DISTANCE_BETWEEN_APPEAL_SAMPLES
                     local walked = new_location and new_location:distance_to(self._last_location)
                     if walked and walked >= min_distance then
                        V140._appeal_sampled(walked)
                        self._last_location = new_location
                        self:_sample_environment()
                     end
                  end)

      -- Clear the recently seen cache periodically.
      local cache_clear_period = stonehearth.calendar:parse_duration(appeal_constants.APPEAL_CACHE_CLEAR_INTERVAL)
      self._cache_clear_interval = stonehearth.calendar:set_interval('clear appeal cache', cache_clear_period, function()
            self._recently_seen_entities = {}
            self._recently_seen_irrelevant_items = {}
         end)

      -- Update effective appeal on an interval.
      local update_period = stonehearth.calendar:parse_duration(appeal_constants.EFFECTIVE_APPEAL_UPDATE_INTERVAL)
      self._effective_update_interval = stonehearth.calendar:set_interval('effective appeal update', update_period, function()
            if is_entity_suspended(self._entity) then
               return
            end
            -- The last sample is still valid, since we didn't move far enough.
            self:_update_effective_appeal()
         end)

      -- First time around, initialize the last adjust timestamp.
      if not self._sv.last_adjust_timestamp then
         self._sv.last_adjust_timestamp = stonehearth.calendar:get_elapsed_time()
      end

      -- Discover item preferences when they are mentioned in a conversation.
      self._conversation_listener = radiant.events.listen(self._entity, 'stonehearth:conversation:start', self, function()
            local conversation = self._entity:get_component('stonehearth:conversation'):get_conversation_manager()
            if conversation then
               local subject = conversation:get_subject_matter()
               local preference = self._sv.item_preferences[subject]
               if preference then
                  self:_reveal_item_preference(subject)
               end
            end
         end)

      -- Reveal item preferences when a recipe first becomes known (e.g. when a character becomes a crafter)
      -- V-1384: one listener for every citizen (V140._reveal_join); otherwise a listener of its own, retained for
      -- teardown.
      if V140._reveal_join(self) then
         return
      end
      self._sperf_recipe_listener = radiant.events.listen(radiant, 'radiant:crafting:recipe_revealed', function(e)
            if self._sv.item_preferences[e.recipe_data.product_uri] then
               self:_reveal_item_preference(e.recipe_data.product_uri)
            end
         end)
   end

   Appeal._sperf_old_destroy = Appeal.destroy
   Appeal.destroy = function(self)
      if self._sperf_recipe_listener then
         self._sperf_recipe_listener:destroy()
         self._sperf_recipe_listener = nil
      end
      V140._reveal_leave(self)
      return self:_sperf_old_destroy()
   end
end

-- =========================================================================
-- Prevent ACE evolve from replacing and leaking its first listener.
-- =========================================================================
local function _u1_evolve_listener_idempotency()
   assert(rawget(_G, 'stonehearth_ace') ~= nil, 'ACE only (ACE-owned method)')
   _assert_ace_version()
   local Evolve = radiant.mods.require('stonehearth.components.evolve.evolve_component')
   assert(type(Evolve._create_listeners) == 'function', '_create_listeners missing')
   assert(type(Evolve._destroy_listeners) == 'function', '_destroy_listeners missing')
   assert(rawget(Evolve, '_sperf_old__create_listeners') == nil, 'already patched')

   Evolve._sperf_old__create_listeners = Evolve._create_listeners
   Evolve._create_listeners = function(self)
      if self._season_change_listener then
         -- Already created by the same activate path (:52 to :65).
         -- Do not overwrite the first live listener handle.
         return
      end
      return self:_sperf_old__create_listeners()
   end
end

-- =========================================================================

function V140.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   _fix('h1_thought_gate', _h1_thought_gate)
   _fix('h3_appeal_listener_leak', _h3_appeal_listener_leak)
   V140._v1384_install()
   V140._v1165_install()
   V140._v1251_install()
   _fix('u1_evolve_listener_idempotency', _u1_evolve_listener_idempotency)
end

-- =========================================================================
-- V-1165 (v1165_fix, default on; kill switch mods.aoc.v1165_fix=false; a game rule Alviun approved 2026-11-16). A
-- citizen's appeal sample asks the engine for every entity in a
-- cube around it and is taken each time the citizen has walked MIN_DISTANCE_BETWEEN_APPEAL_SAMPLES (4) blocks:
-- 75.7 samples/s for 81 citizens, 0.49 % of the server thread (two-player town, 2026-11-16); 56 % found the same
-- items as the citizen's sample before, but from another place, so no sample can be left out without loss. With the
-- option on, the sample is taken every APPEAL_STEP blocks instead. The sample reaches 7 blocks (APPEAL_SAMPLE_RADIUS),
-- so two samples 8 blocks apart still overlap: along a straight walk everything within 5.7 blocks of the path is
-- seen (6.7 with the game's 4). What changes: the view a citizen's appeal thought is based on is up to 8 blocks
-- old instead of 4, and an item more than 5.7 blocks beside the path can go unseen on that walk. Only inside AOC's
-- own activate above (h3); MP runs the game's distance when the gate is latched.
-- =========================================================================
V140.APPEAL_STEP = 8
V140.counters = { appeal_samples = 0, appeal_samples_under_step = 0, appeal_delivered = 0, v1251_early = 0, v1251_delivered = 0 }
V140._cell_active = false
local _appeal_step = nil

function V140._appeal_step()
   -- V-1251: the gate module is held at module level (a require here ran radiant's module lookup on every cell change)
   if _appeal_step ~= nil and not MPGate.latched() then return _appeal_step end
   return nil
end

-- =========================================================================
-- V-1251 (v1251_fix, default on; kill switch mods.aoc.v1251_fix=false). The position listener of AOC's appeal
-- activate (h3 above) ran is_entity_suspended (a buff lookup) on every cell change before the distance test; on the
-- 105-citizen town that lookup was 0.39 % of the server thread's work and the require above 0.36 % (2026-11-20). The
-- lookup reads only, and no sample is taken below the distance, so testing the distance first changes nothing a
-- sample, a suspended citizen or a missing location does.
-- =========================================================================
V140._v1251 = false

function V140._v1251_early(dist, step)
   local c = V140.counters
   c.v1251_early = c.v1251_early + 1
   if c.v1251_delivered == 0 and not V140._cell_active then
      c.v1251_delivered = 1
      log:always('V1251 DELIVERED #1 a citizen\'s cell change was dismissed by the distance test (%.1f of %d blocks walked) before the suspension lookup', dist or 0, step)
   end
end

function V140._v1251_install()
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1251_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1251_fix', true) == false then
      log:always('PATCH v1251_fix SKIPPED (kill switch mods.aoc.v1251_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local Appeal = radiant.mods.require('stonehearth.components.appeal.appeal_component')
      assert(rawget(Appeal, '_sperf_old_activate') ~= nil, 'AOC\'s appeal activate (h3) is not installed')
   end)
   if not ok then
      log:always('PATCH v1251_fix SKIPPED err=%s', tostring(err))
      return
   end
   V140._v1251 = true
   log:always('PATCH v1251_fix INSTALLED (inside v140 h3: the appeal listener tests the distance walked before the suspension lookup)')
end

function V140._appeal_sampled(walked)
   local c = V140.counters
   c.appeal_samples = c.appeal_samples + 1
   if walked < V140.APPEAL_STEP then
      c.appeal_samples_under_step = c.appeal_samples_under_step + 1
   elseif _appeal_step ~= nil and c.appeal_delivered == 0 and not V140._cell_active then
      c.appeal_delivered = 1
      log:always('V1165 DELIVERED #1 a citizen\'s appeal sample was taken after %.1f blocks walked (every %d blocks; the game\'s own distance is 4)', walked, _appeal_step)
   end
end

-- the cells turn the option at run time
function V140._set_appeal_step(step)
   _appeal_step = (type(step) == 'number' and step > 0) and step or nil
end

function V140._v1165_install()
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1165_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1165_fix', true) == false then
      log:always('PATCH v1165_fix SKIPPED (kill switch mods.aoc.v1165_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local Appeal = radiant.mods.require('stonehearth.components.appeal.appeal_component')
      assert(rawget(Appeal, '_sperf_old_activate') ~= nil, 'AOC\'s appeal activate (h3) is not installed')
      local stock = stonehearth.constants.appeal.MIN_DISTANCE_BETWEEN_APPEAL_SAMPLES
      local step = tonumber(radiant.util.get_config('v1165_step', V140.APPEAL_STEP)) or V140.APPEAL_STEP
      assert(type(stock) == 'number' and step > stock, 'the step ' .. tostring(step) .. ' is not larger than the game\'s ' .. tostring(stock))
      V140.APPEAL_STEP = step
      _appeal_step = step
   end)
   if not ok then
      log:always('PATCH v1165_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1165', V140.counters) end)
   log:always('PATCH v1165_fix INSTALLED (inside v140 h3: a citizen\'s appeal sample is taken every %d blocks walked instead of every 4; MP runs the game\'s distance)', _appeal_step)
end

-- =========================================================================
-- V-1384 (v1384_fix, default on; kill switch mods.aoc.v1384_fix=false). Every citizen's appeal listened to
-- radiant:crafting:recipe_revealed itself (stock appeal_component.lua:159, h3 above), and a load reveals every known
-- recipe again: Ottoman's save, 6 023 reveals to about 153 citizens, 923 174 listener calls in which the engine's
-- event manager makes two C closures and a protected call each (68 MB of the load's garbage). One listener now walks
-- the citizens in the order they joined. A reveal changes only the citizen's own flags and subject override, so the
-- order among citizens is free; each citizen is read the way its own listener read it, a failing citizen does not
-- stop the others, and the first error is raised afterwards so the engine still logs it. A citizen activated while
-- the multiplayer gate is latched keeps a listener of its own.
-- =========================================================================
V140._reveal_join = function() return false end
V140._reveal_leave = function() end
local _rv = { list = {}, n = 0, at = {}, walking = 0, holes = 0, listener = nil }
V140._rv = _rv
local _rvc = { members = 0, joined = 0, left = 0, reveals = 0, hits = 0, errors = 0, delivered = 0 }
V140.counters_v1384 = _rvc

local function _rv_compact()
   local list, j = _rv.list, 0
   for i = 1, _rv.n do
      local a = list[i]
      if a then
         j = j + 1
         list[j] = a
         _rv.at[a] = j
      end
   end
   for i = j + 1, _rv.n do list[i] = nil end
   _rv.n, _rv.holes = j, 0
end

local function _rv_on_reveal(e)
   local uri = e.recipe_data.product_uri   -- each citizen's listener read this first; a bad event raises here as there
   local list, n = _rv.list, _rv.n
   _rvc.reveals = _rvc.reveals + 1
   _rv.walking = _rv.walking + 1
   local first_err = nil
   for i = 1, n do
      local a = list[i]
      if a then
         local sv = a._sv
         local prefs = sv and sv.item_preferences
         if prefs == nil then
            first_err = first_err or 'v1384: a citizen\'s appeal has no item_preferences'
         elseif prefs[uri] then
            _rvc.hits = _rvc.hits + 1
            local ok, err = pcall(a._reveal_item_preference, a, uri)
            if not ok then first_err = first_err or err end
         end
      end
   end
   _rv.walking = _rv.walking - 1
   if _rv.holes > 0 and _rv.walking == 0 then _rv_compact() end
   if first_err ~= nil then
      _rvc.errors = _rvc.errors + 1
      error(first_err, 0)
   end
end

function V140._v1384_install()
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1384_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1384_fix', true) == false then
      log:always('PATCH v1384_fix SKIPPED (kill switch mods.aoc.v1384_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local Appeal = radiant.mods.require('stonehearth.components.appeal.appeal_component')
      assert(rawget(Appeal, '_sperf_old_activate') ~= nil, 'AOC\'s appeal activate (h3) is not installed')
   end)
   if not ok then
      log:always('PATCH v1384_fix SKIPPED err=%s', tostring(err))
      return
   end
   V140._reveal_join = function(appeal)
      if MPGate.latched() then return false end
      if _rv.at[appeal] == nil then
         _rv.n = _rv.n + 1
         _rv.list[_rv.n] = appeal
         _rv.at[appeal] = _rv.n
         _rvc.members, _rvc.joined = _rvc.members + 1, _rvc.joined + 1
         if _rv.listener == nil then
            _rv.listener = radiant.events.listen(radiant, 'radiant:crafting:recipe_revealed', _rv_on_reveal)
         end
         if _rvc.delivered == 0 and not V140._cell_active then
            _rvc.delivered = 1
            log:always('V1384 DELIVERED #1 a citizen\'s appeal joined the one recipe-reveal listener (no listener of its own)')
         end
      end
      return true
   end
   V140._reveal_leave = function(appeal)
      local i = _rv.at[appeal]
      if i == nil then return end
      _rv.at[appeal] = nil
      _rv.list[i] = false
      _rv.holes = _rv.holes + 1
      _rvc.members, _rvc.left = _rvc.members - 1, _rvc.left + 1
      if _rv.walking == 0 then _rv_compact() end
   end
   pcall(function() require('lib.perf_counters').register('v1384', _rvc) end)
   log:always('PATCH v1384_fix INSTALLED (inside v140 h3: one listener reveals recipe preferences for every citizen; MP-activated citizens keep their own)')
end

return V140
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5e6e6765
