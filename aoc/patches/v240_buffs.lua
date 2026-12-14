
local V240 = {}

local _installed = false
local _c = { property_skips = 0, debuff_checks = 0, wound_updates = 0, v1279_healed = 0 }
local MPGate = require 'lib.mp_gate'
V240.counters = _c

local IMMUNE_TO_HOSTILE_DEBUFFS = 'immune_to_hostile_debuffs'

local function _get_class()
   local BC = radiant.mods.require('stonehearth.components.buffs.buffs_component')
   assert(type(BC) == 'table', 'BuffsComponent saknas')
   return BC
end

local function _guard(fn, file, from, to, name)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true)
      and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _install_v240(BC)
   _guard(BC.add_buff, 'ace_buffs_component', 226, 412, 'add_buff')
   V240._stock_add_buff = BC.add_buff
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('buffs_component'))

   BC.add_buff = function(self, uri, options)
      assert(not string.find(uri, '%.'), 'tried to add a buff with a uri containing "." Use an alias instead')

      if self:_buff_is_disallowed(uri) then
         return -- Active buffs disallow this buff.
      end

      local json = radiant.resources.load_json(uri, true)

      if json.axis ~= 'debuff' then
         _c.property_skips = _c.property_skips + 1
      else
         _c.debuff_checks = _c.debuff_checks + 1
      end
      -- Reject hostile debuffs when the target is immune to them.
      if json.axis == 'debuff' and radiant.entities.has_property(self._entity, IMMUNE_TO_HOSTILE_DEBUFFS) then
         local source_player = options.source_player or (options.source and radiant.entities.get_player_id(options.source))
         if source_player and stonehearth.player:are_player_ids_hostile(source_player, self._entity:get_player_id()) then
            return
         end
      end

      if json.cant_affect_siege then
         local siege_data = radiant.entities.get_entity_data(self._entity, 'stonehearth:siege_object')
         if siege_data then
            return -- This buff cannot affect siege objects.
         end
      end

      if json.cant_affect then
         local species_data = radiant.entities.get_entity_data(self._entity, 'stonehearth:species')
         if species_data then
            for _ ,forbidden_species in ipairs(json.cant_affect) do
               if species_data.id == forbidden_species then
                  return -- The target species is explicitly excluded.
               end
            end
         end
      end

      if json.can_only_affect then
         local can_only_affect = false
         local species_data = radiant.entities.get_entity_data(self._entity, 'stonehearth:species')

         if species_data then
            for _ ,allowed_species in ipairs(json.can_only_affect) do
               if species_data.id == allowed_species then
                  can_only_affect = true
                  break
               end
            end
         end
         if not can_only_affect then
            return -- The target species is not explicitly allowed.
         end
      end

      if json.category and self:_category_is_disallowed(json.category) then
         return -- Active buffs disallow this category.
      end

      if self:_buff_on_cooldown(json) then
         return -- The cooldown buff is still active.
      end

      options = options or {}
      options.stacks = options.stacks or 1

      local is_wound = false

      if json.category then
         local buffs_by_category = self._sv.buffs_by_category[json.category] or {}

         -- Refreshing or stacking an existing buff does not reapply this step.
         if json.unique_in_category and json.rank and not buffs_by_category[uri] then
            -- Enforce the highest-ranked buff in each unique category.
            -- Reject a higher existing rank; otherwise remove lower ranks.
            for buff_id, _ in pairs(buffs_by_category) do
               local buff = self._sv.buffs[buff_id]
               if not buff then
                  -- Remove stale category entries for inactive buffs.
                  log:error('%s has inactive buff %s in category %s! removing', self._entity, buff_id, json.category)
                  buffs_by_category[buff_id] = nil
                  self.__saved_variables:mark_changed()
               else
                  local rank = buff:get_rank() or nil
                  if rank and rank >= json.rank then
                     return
                  end
               end
            end

            for buff_id, _ in pairs(buffs_by_category) do
               self:remove_buff(buff_id, true)
            end
         end

         buffs_by_category[uri] = true
-- Reset after removing earlier buffs from a unique category.
         self._sv.buffs_by_category[json.category] = buffs_by_category

         is_wound = stonehearth.constants.health.WOUND_TYPES[json.category]
      end

      if json.axis then
         local buffs_by_axis = self._sv.buffs_by_axis[json.axis] or {}

         buffs_by_axis[uri] = true
         self._sv.buffs_by_axis[json.axis] = buffs_by_axis
      end

      local buff
      local cur_count = self._sv.ref_counts[uri] or 0
      local new_count = options.stacks
      local ref_count = cur_count + new_count
      self._sv.ref_counts[uri] = ref_count

      if cur_count == 0 then
         buff = radiant.create_controller('stonehearth:buff', self._entity, uri, json, options)
-- A script may destroy the buff during on_buff_added.
         if buff.__destroyed then
            return
         end

         self._sv.buffs[uri] = buff

         -- if this buff disallows others, track that and remove any that are currently active
         if json.disallowed_buffs then
            for _, dis_buff in ipairs(json.disallowed_buffs) do
               local cur_disallowed = self._sv.disallowed_buffs[dis_buff]
               if not cur_disallowed then
                  cur_disallowed = {}
                  self._sv.disallowed_buffs[dis_buff] = cur_disallowed
               end
               cur_disallowed[uri] = true
               if self:has_buff(dis_buff) then
                  self:remove_buff(dis_buff, true)
               end
            end
         end

         -- if this buff disallows any buff categories, track that and remove any buffs in those categories
         if json.disallowed_categories then
            for _, dis_category in ipairs(json.disallowed_categories) do
               local cur_disallowed = self._sv.disallowed_categories[dis_category]
               if not cur_disallowed then
                  cur_disallowed = {}
                  self._sv.disallowed_categories[dis_category] = cur_disallowed
               end
               cur_disallowed[uri] = true

               self:remove_category_buffs(dis_category)
            end
         end

         -- Apply managed properties through the buffs component.
         -- this allows buffs to interact with one another
         if json.managed_properties then
            for name, details in pairs(json.managed_properties) do
               self:_apply_managed_property(name, details)
            end
         end

         -- Update wound thoughts. This is only needed when a wound buff is either added or removed.
         if is_wound then
            self:_update_highest_rank_wound()
         end

         self.__saved_variables:mark_changed()

         radiant.events.trigger_async(self._entity, 'stonehearth:buff_added', {
               entity = self._entity,
               uri = uri,
               buff = buff,
            })
      else
         buff = self._sv.buffs[uri]
         assert(buff)
         if buff:on_repeat_add(options) then
            self.__saved_variables:mark_changed()
         end
      end

      if json.gained_statistics_key then
         local stats_comp = self._entity:get_component('stonehearth_ace:statistics')
         if stats_comp then
            stats_comp:increment_stat('buffs_gained', json.gained_statistics_key)
         end
      end

      return buff
   end
end

local function _install_v251(BC)
   _guard(BC._update_highest_rank_wound, 'ace_buffs_component', 515, 534, '_update_highest_rank_wound')
   _guard(BC.get_buffs_by_category, 'ace_buffs_component', 149, 158, 'get_buffs_by_category')
   _guard(BC.has_category_buffs, 'ace_buffs_component', 189, 191, 'has_category_buffs')
   V240._stock_wound = BC._update_highest_rank_wound

   BC._update_highest_rank_wound = function(self)
      _c.wound_updates = _c.wound_updates + 1
      local highest_rank = 0
      -- Select the highest-ranked wound in each category.
      for wound_type, is_wound_type in pairs(stonehearth.constants.health.WOUND_TYPES) do
         if is_wound_type and self:has_category_buffs(wound_type) then
            local category_buffs = self._sv.buffs_by_category[wound_type]
            for buff_id, _ in pairs(category_buffs) do
               local buff = self._sv.buffs[buff_id]
               if buff then
                  local new_rank = math.ceil(buff:get_rank())
                  if new_rank > highest_rank then
                     highest_rank = new_rank
                  end
               end
            end
         end
      end

      if highest_rank ~= self._highest_rank_wound then
         self._highest_rank_wound = highest_rank
         self:_update_wound_thoughts()
      end
   end
end

-- V-1279 (2026-11-25): a buff counted active (ref_counts[uri] > 0) without its object in _sv.buffs makes the next
-- add_buff of that uri fail on ACE's assert(buff) (ace_buffs_component.lua:396-397; AOC's V-240 copy keeps it). Two
-- players hit it through an aura's renewal (aura_buff.lua:16); how the two came apart is not known. Wrapped around
-- whichever add_buff is installed: that state, or an object already destroyed, is cleared to what a removal leaves and
-- the add continues as a first add. One bounded receipt names the buff and the entity for the next search.
local _v1279_said = false
local function _install_v1279(BC, log)
   local inner = BC.add_buff
   assert(type(inner) == 'function', 'add_buff missing')
   V240._v1279_inner = inner
   BC.add_buff = function(self, uri, options)
      if MPGate.latched_for('v1279_fix') then return inner(self, uri, options) end
      local sv = self._sv
      local n = sv and sv.ref_counts and sv.ref_counts[uri]
      if type(n) == 'number' and n > 0 then
         local b = sv.buffs[uri]
         if b == nil or b.__destroyed then
            sv.ref_counts[uri] = 0
            sv.buffs[uri] = nil
            self.__saved_variables:mark_changed()
            _c.v1279_healed = _c.v1279_healed + 1
            if not _v1279_said then
               _v1279_said = true
               local e = self._entity
               pcall(function()
                  log:always('V1279 DELIVERED #1 a buff counted active without its object started again: %s on %s (count %d, %s)',
                     tostring(uri), tostring(e and e:is_valid() and e:get_uri() or '?'), n, b and 'destroyed object' or 'no object')
               end)
            end
         end
      end
      return inner(self, uri, options)
   end
end
V240._install_v1279 = _install_v1279   -- driven by the offline test

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v240 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V240COUNTERS %s property_skips=%d debuff_checks=%d wound_updates=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.property_skips, _c.debuff_checks, _c.wound_updates)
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
local NONDEBUFF_URI = 'stonehearth_ace:buffs:darkness:light'
local DEBUFF_URI = 'stonehearth_ace:buffs:darkness:dark'

local function _mk_entity()
   return { get_uri = function() return 'stonehearth:furniture:comfy_bed' end,
            get_id = function() return 991 end,
            is_valid = function() return true end,
            get_player_id = function() return 'player_1' end,
            get_component = function() return nil end }
end

local function _mk_buffs_fake(BC)
   return setmetatable({
      _sv = { buffs = {}, buffs_by_category = {}, buffs_by_axis = {},
              ref_counts = {}, disallowed_buffs = {},
              disallowed_categories = { darkness = { blocker = true } },
              managed_properties = {}, cooldowns = {} },
      _entity = _mk_entity(),
   }, { __index = BC })
end

local function _mk_buff(rank)
   return { get_rank = function() return rank end }
end

local function _run_cell(k)
   local BC = _get_class()

   -- ==== V-240 =============================================================
   if V240._stock_add_buff then
      local stock = V240._stock_add_buff
      local saved_hp = radiant.entities.has_property
      local n = { c = 0 }
      local forced = nil
      local ok, err = pcall(function()
         radiant.entities.has_property = function(entity, prop)
            n.c = n.c + 1
            if forced ~= nil then
               return forced
            end
            local r = saved_hp(entity, prop)
            return r
         end

         local fP, fS = _mk_buffs_fake(BC), _mk_buffs_fake(BC)
         n.c = 0
         local rP = fP:add_buff(NONDEBUFF_URI, {})
         local fix_calls = n.c
         n.c = 0
         local rS = stock(fS, NONDEBUFF_URI, {})
         k.nondebuff = (rP == nil and rS == nil and fix_calls == 0 and n.c == 1
            and next(fP._sv.buffs_by_category) == nil
            and next(fS._sv.buffs_by_category) == nil) and 1 or 0

         n.c = 0
         local r2P = fP:add_buff(DEBUFF_URI, {})
         local fix2 = n.c
         n.c = 0
         local r2S = stock(fS, DEBUFF_URI, {})
         k.debuff_stock = (r2P == nil and r2S == nil and fix2 == 1 and n.c == 1) and 1 or 0

         forced = true
         local r3P = fP:add_buff(DEBUFF_URI, {})
         local r3S = stock(fS, DEBUFF_URI, {})
         k.immune_parity = (r3P == nil and r3S == nil) and 1 or 0
         forced = nil
      end)
      radiant.entities.has_property = saved_hp
      if not ok then
         error(err, 0)
      end
   end

   -- ==== V-251 =============================================================
   if V240._stock_wound then
      local stock = V240._stock_wound

      local function mk_wound_fake(thoughts)
         local f = setmetatable({
            _sv = {
               buffs_by_category = {
                  wound_cut = { a = true, b = true, stale = true },
                  darkness = { c = true },
               },
               buffs = { a = _mk_buff(1.2), b = _mk_buff(3.4), c = _mk_buff(9) },
            },
            _highest_rank_wound = 0,
         }, { __index = BC })
         f._update_wound_thoughts = function() thoughts.n = thoughts.n + 1 end
         return f
      end

      local tS, tP = { n = 0 }, { n = 0 }
      local fS, fP = mk_wound_fake(tS), mk_wound_fake(tP)
      fS._update_highest_rank_wound = stock
      fS:_update_highest_rank_wound()
      fP:_update_highest_rank_wound()
      local first_ok = (fS._highest_rank_wound == fP._highest_rank_wound
         and tS.n == tP.n and tS.n == 1)
      fS:_update_highest_rank_wound()
      fP:_update_highest_rank_wound()
      k.wound_parity = (first_ok and fS._highest_rank_wound == fP._highest_rank_wound
         and tS.n == tP.n and tS.n == 1) and 1 or 0

      local t5 = { n = 0 }
      local f5 = mk_wound_fake(t5)
      local copies = { n = 0 }
      local real_get = BC.get_buffs_by_category
      f5.get_buffs_by_category = function(self, category)
         copies.n = copies.n + 1
         return real_get(self, category)
      end
      f5:_update_highest_rank_wound()
      local fix_copies = copies.n
      f5._highest_rank_wound = 0
      f5._update_highest_rank_wound = stock
      f5:_update_highest_rank_wound()
      k.zero_copies = (fix_copies == 0 and copies.n == 1) and 1 or 0
   end
end

function V240.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v240'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v240_fix SKIPPED (ACE absent)')
      return
   end
   local BC_ok, BC = pcall(_get_class)
   if not BC_ok then
      log:always('PATCH v240_fix SKIPPED err=%s', tostring(BC))
      return
   end

   if radiant.util.get_config('v240_fix', true) == true then
      local ok, err = pcall(_install_v240, BC)
      log:always('PATCH v240_fix %s%s',
         ok and 'INSTALLED (axis test before property lookup)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v240_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v251_fix', true) == true then
      local ok, err = pcall(_install_v251, BC)
      log:always('PATCH v251_fix %s%s',
         ok and 'INSTALLED (wound rank without copy tables)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v251_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v1279_fix', true) == true then
      local ok, err = pcall(_install_v1279, BC, log)
      log:always('PATCH v1279_fix %s%s',
         ok and 'INSTALLED (a buff counted active without its object starts again instead of failing)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v1279_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v240_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v240_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v240_nonce', 'none'))
      radiant.set_realtime_timer('v240 cell start', 25000, function()
         local k = { nondebuff = -1, debuff_stock = -1, immune_parity = -1,
                     wound_parity = -1, zero_copies = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V240CELL korfel: %s', tostring(errc))
         end
         log:always('V240CELL RESULT nonce=%s schema=1 nondebuff=%d debuff_stock=%d immune_parity=%d wound_parity=%d zero_copies=%d err=%d',
            nonce, k.nondebuff, k.debuff_stock, k.immune_parity,
            k.wound_parity, k.zero_copies, k.err)
      end)
   end
end

return V240
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5cec5986
