--[[
   Quest and combat server work, batch 2 (Alviun 2026-11-25). Six pinned replicas, each with its own kill switch
   (default on), INSTALLED/SKIPPED row, MPGate.latched_for first and one bounded receipt (never in a cell). Every replica
   is the reference body with the one edit named here, the CR-346 underlag form (generated from the files and lines in
   each PIN; offline: tools/tests/v1023_quests.test.lua runs each through its underlag sweep against the real body).
   V-1023 (v1023_fix) ACE AceCollectionQuest:_update_progress (ace_collection_quest_encounter.lua 165-198): one
     URI -> quantity projection of the quest storage list per call instead of a copied status snapshot searched per
     demanded item (stock: a record and a requirement copy per storage, then a linear search per item). First match
     wins, also a first nil quantity; a nil URI matches the first storage without one; a URI that is not a string or
     nil, a storage without a requirement table or a list that is not a table takes the original snapshot and search.
     Valid while _get_stored_item_quantity (155-163) and QuestStorageComponent:get_requirements_status
     (quest_storage_component.lua 90-100) are the pinned bodies; V-499 calls the method through self.
   V-1025 (v1025_fix) ACE AceDeliveryQuest:_check_requirements (ace_delivery_quest_encounter.lua 101-212): the
     have_item_quality arm leaves its loops once `not (num_available < requirement.count)`. Quality entries are written
     only by stock InventoryTracker.update_item_quality_entry (created at 0, at once +1) and
     remove_from_item_quality_entry (deleted at <= 0), so every live count is at least 1 and the sum only grows.
   V-1026 (v1026_fix) DeliveryQuest:_on_recalculate_requirements (delivery_quest_encounter.lua 54-61): when the
     bulletin still holds the quest's own data table and the answer equals the stored one, the call returns before
     set_data and mark_changed. A first answer, a changed answer, a missing bulletin or a foreign data table run the
     original lines. Only for a player whose client said its delivery dialog observes netWorth and placedItemCounts
     (aoc/ui/perf_probe/v1026_dq_observers.js, through aoc:v1026_client_ready): those two rows refreshed only through
     this republish in stock, so the server never skips without the client.
   V-1014 (v1014_fix) ACE HealEntityAdjacentWithMagic:_heal (heal_entity_adjacent_with_magic_action.lua 83-128):
     per cure pass one scan over the same category snapshots and ranks picks the unique best treatable condition; a
     tie at the best treatable priority (table.sort is not stable), a non-number or non-finite value or an empty
     category (stock raises there) takes healing_lib's sorted list for that pass. healing_lib.get_conditions_needing_cure
     (healing_lib.lua 40-72) is pinned, as the scan repeats its reads. Cure calls, log rows, heal, buff, cooldown and
     event are ACE's lines.
   V-1082 (v1082_fix) ACE AceCombatIdleShuffle:_no_shuffle (ace_combat_idle_shuffle_action.lua 3-25): the speed
     test moves before the two weapon reads; an explicit no_shuffle still answers first. Boundary: a slow entity whose
     weapon read itself raises answers true where the original raises.
   V-1083 (v1083_fix) HealRangedInSight:start_thinking (execute_heal_action.lua 18-43, ACE's file and the game's
     are the same body): self._weapon_data and self._target_offset are no longer set. run hands _weapon_data to _heal,
     whose body (ACE 141-159, the game's 136-148, V-1190's replica) never reads it; _target_offset is read only by
     _get_target_point, which nothing calls, and the class holds one Point3(0, 1, 0) for any other reader. run and _heal
     are pinned.
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1023'))

local V = {}
local _installed = false
local _c = { progress_calls = 0, rows_not_copied = 0, searches_saved = 0, delivery_checks = 0, quality_breaks = 0,
             recalcs = 0, republish_skipped = 0, republished = 0, client_players = 0, client_words = 0,
             magic_heals = 0, lists_not_built = 0, cure_fallbacks = 0, shuffle_checks = 0, speed_exits = 0,
             heal_thinks = 0, data_reads_saved = 0, points_saved = 0,
             delivered_v1023 = 0, delivered_v1025 = 0, delivered_v1026 = 0, delivered_v1014 = 0, delivered_v1082 = 0,
             delivered_v1083 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
V.orig = {}

local function _receipt(key, msg)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg) end)
end
-- pinned by the defining chunk's path suffix and line span
local function _pin(fn, file, first, last)
   local info = type(fn) == 'function' and debug.getinfo(fn, 'S') or nil
   if not info then return false, 'not a function' end
   local src = tostring(info.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if src:sub(-#file) ~= file or info.linedefined ~= first or info.lastlinedefined ~= last then
      return false, src .. ':' .. tostring(info.linedefined) .. '-' .. tostring(info.lastlinedefined)
   end
   return true
end

-- the reference files' own locals, as the replicas use them
local Point3 = _radiant.csg.Point3
local healing_lib = nil   -- ACE's healing_lib, bound at install
local log_magic = require('lib.quiet_log').wrap(radiant.log.create_logger('stonehearth_ace:heal_entity_adjacent_with_magic'))   -- ACE's logger name

-- V-1026: players whose delivery dialog refreshes its net worth and placed item rows itself (this session only)
local _clients = {}
local function _client_ok(self)
   local ctx = self._sv.ctx
   local pid = ctx and ctx.player_id
   return pid ~= nil and _clients[pid] == true
end
local function _get_data(b) return b:get_data() end
-- the bulletin still holds this very table; a bulletin that cannot answer runs the original lines (and their error)
local function _holds(bulletin, data)
   local ok, cur = pcall(_get_data, bulletin)
   return ok and rawequal(cur, data)
end
function V.client_ready(player_id)
   if player_id == nil then return 0 end
   _c.client_words = _c.client_words + 1
   if not _clients[player_id] then
      _clients[player_id] = true
      _c.client_players = _c.client_players + 1
   end
   return _c.client_players
end
function V.client_ok(player_id) return _clients[player_id] == true end

-- V-1014: one pass over the special-attention categories (the same reads as get_conditions_needing_cure, healing_lib.lua
-- 40-72): whether any is present, the unique best treatable one, and whether the original ranking must decide (a tie at
-- the best treatable priority, an odd value, an empty category)
local function _scan_conditions(target, cure_conditions)
   local buffs = target and target:is_valid() and target:get_component('stonehearth:buffs')
   if not buffs then
      return false, nil, false
   end
   local any, best, best_p, fallback = false, nil, nil, false
   local special_conditions = stonehearth.constants.healing.SPECIAL_ATTENTION_CONDITIONS
   for condition, priority in pairs(special_conditions) do
      local category_buffs = buffs:get_buffs_by_category(condition)
      if category_buffs then
         any = true
         local highest = nil
         for _, buff in pairs(category_buffs) do
            local rank = buff:get_rank()
            if type(rank) ~= 'number' or rank ~= rank then
               fallback = true
            elseif highest == nil or rank > highest then
               highest = rank
            end
         end
         local p = (type(highest) == 'number' and type(priority) == 'number') and highest * priority or nil
         if p == nil or p ~= p or p == math.huge or p == -math.huge then
            fallback = true
         elseif cure_conditions and cure_conditions[condition] then
            if best_p == nil or p > best_p then
               best, best_p = condition, p
            elseif p == best_p then
               fallback = true
            end
         end
      end
   end
   return any, best, fallback
end

-- V-1023: ace_collection_quest_encounter.lua 165-198, one projection instead of a snapshot searched per item
local function R1023(self)
   assert(self._player_inventory_tracking_data)

   local bulletin = self._sv.bulletin
   if not bulletin then
      return
   end
   local tracking_data = self._player_inventory_tracking_data
   local items = self._sv.demand

   local quest_storage = self._sv._quest_storage
   local qsc = quest_storage and quest_storage:add_component('stonehearth_ace:quest_storage')
   -- V-1023: one URI -> quantity projection of the storage list (first match wins, a first nil quantity too; a nil URI
   -- matches the first storage without one, as == does) instead of a copied snapshot searched per item; any other
   -- shape takes the original snapshot, at the same point, and the original search
   local q_of, seen, nil_seen, nil_q, plain = nil, nil, false, nil, true
   if qsc then
      q_of, seen = {}, {}
      local storages, n = qsc._sv.storages, 0
      if type(storages) ~= 'table' then
         plain = false
      else
         for _, storage in ipairs(storages) do
            local req = type(storage) == 'table' and storage.requirement
            if type(req) ~= 'table' then
               plain = false
               break
            end
            local uri = rawget(req, 'uri')
            if uri == nil then
               if not nil_seen then nil_seen, nil_q = true, storage.quantity end
            elseif type(uri) == 'string' then
               if not seen[uri] then seen[uri], q_of[uri] = true, storage.quantity end
            else
               plain = false
               break
            end
            n = n + 1
         end
      end
      if plain then _c.rows_not_copied = _c.rows_not_copied + n end
   elseif quest_storage then
      plain = false   -- the original's call on what add_component gave, and its error
   end
   local item_requirements_status = (quest_storage and not plain) and qsc:get_requirements_status() or nil

   self._sv.have_enough = true
   for _, item in pairs(items) do
      -- collection quest uses basic_inventory_tracker, which tracks regardless of storage situation
      -- so cached_count is just a separate value not being double-counted in progress
      local uri = item.uri
      if not qsc then
         item.cached_count = nil
      elseif plain and uri == nil then
         item.cached_count = nil_q
         _c.searches_saved = _c.searches_saved + 1
      elseif plain and type(uri) == 'string' then
         item.cached_count = q_of[uri]
         _c.searches_saved = _c.searches_saved + 1
      else
         item.cached_count = self:_get_stored_item_quantity(item_requirements_status or qsc:get_requirements_status(), item)
      end
      item.items_cached_class = (item.cached_count == item.count) and 'fullyCached' or 'notFullyCached'
      item.progress = 0
      if tracking_data:contains(item.uri) then
         local info = tracking_data:get(item.uri)
         item.progress = info.count
         if item.progress < item.count then
            self._sv.have_enough = false
         end
      else
         self._sv.have_enough = false
      end
   end
   self.__saved_variables:mark_changed()

   bulletin:mark_data_changed()
end

-- V-1025: ace_delivery_quest_encounter.lua 101-212, the quality count stops at the threshold
local function R1025(self)
   local quest_storage = self._sv._quest_storage
   local item_requirements_status = quest_storage and quest_storage:add_component('stonehearth_ace:quest_storage'):get_requirements_status()
   local all_satisfied = true
   for _, requirement in ipairs(self._sv._info.requirements) do
      if requirement.type == 'give_item' then
         local inventory = stonehearth.inventory:get_inventory(self._sv.ctx.player_id)
         local sellable_item_tracker = inventory:get_item_tracker('stonehearth:sellable_item_tracker')
         local tracking_data = sellable_item_tracker:get_tracking_data()
         local tracking_quantity = tracking_data:contains(requirement.uri) and tracking_data:get(requirement.uri).count or 0
         local stored_quantity = self:_get_stored_item_quantity(item_requirements_status, requirement)
         
         if tracking_quantity + stored_quantity < requirement.count then
            all_satisfied = false
         end
      elseif requirement.type == 'give_material' then
         local inventory = stonehearth.inventory:get_inventory(self._sv.ctx.player_id)
         local sellable_item_tracker = inventory:get_item_tracker('stonehearth:resource_material_tracker')
         local tracking_data = sellable_item_tracker:get_tracking_data()
         local tracking_quantity = tracking_data:contains(requirement.material) and tracking_data:get(requirement.material).count or 0
         local stored_quantity = self:_get_stored_item_quantity(item_requirements_status, requirement)
         
         if tracking_quantity + stored_quantity < requirement.count then
            all_satisfied = false
         end
      elseif requirement.type == 'job_level' then
         local highest_level = stonehearth.job:get_job_info(self._sv.ctx.player_id, requirement.uri):get_highest_level()
         if highest_level < requirement.level then
            all_satisfied = false
         end
      elseif requirement.type == 'happiness' then
         local population = stonehearth.population:get_population(self._sv.ctx.player_id)

         local num_happy_enough = 0
         for _, citizen in population:get_citizens():each() do
            local happiness = citizen:get_component('stonehearth:happiness'):get_current_happiness()
            if happiness >= requirement.min_value then
               num_happy_enough = num_happy_enough + 1
            end
         end

         local num_required = requirement.min_citizens == 'all' and population:get_citizen_count() or requirement.min_citizens
         if num_happy_enough < num_required then
            all_satisfied = false
         end
      elseif requirement.type == 'gold' then
         local inventory = stonehearth.inventory:get_inventory(self._sv.ctx.player_id)
         local amount = 0
         if requirement.subtype == 'give' or requirement.subtype == 'have' then
            amount = inventory:get_gold_count()
         elseif requirement.subtype == 'spent' then
            amount = inventory:get_trade_gold_spent()
         elseif requirement.subtype == 'earned' then
            amount = inventory:get_trade_gold_earned()
         else
            self._log:error('Invalid delivery quest gold requirement dubtype: %s', requirement.subtype)
         end
         if amount < requirement.count then
            all_satisfied = false
         end
      elseif requirement.type == 'have_item_quality' then
         local inventory = stonehearth.inventory:get_inventory(self._sv.ctx.player_id)
         local item_tracker = inventory:get_item_tracker('stonehearth:basic_inventory_tracker')
         local tracking_data = item_tracker:get_tracking_data()
         local num_available = 0

         for _, entry in tracking_data:each() do
            for _, item_quality_entry in pairs(entry.item_qualities) do
               if item_quality_entry.item_quality >= requirement.quality then
                  num_available = num_available + item_quality_entry.count
               end
            end
            if not (num_available < requirement.count) then
               -- V-1025: the counts are never negative (their only writers), so the answer cannot change any more
               _c.quality_breaks = _c.quality_breaks + 1
               break
            end
         end
         
         if num_available < requirement.count then
            all_satisfied = false
         end
      elseif requirement.type == 'net_worth' then
         local net_worth = stonehearth.player:get_net_worth(self._sv.ctx.player_id) or 0
         if net_worth < requirement.value then
            all_satisfied = false
         end
      elseif requirement.type == 'placed_item' then
         local count = 0
         local found = false
         local inventory = stonehearth.inventory:get_inventory(self._sv.ctx.player_id)
         local matching = inventory and inventory:get_items_of_type(requirement.uri)
         for _, entity in pairs(matching and matching.items or {}) do
            if radiant.entities.exists_in_world(entity) then
               -- ACE: adding support for multiple placed objects
               if requirement.count then
                  count = count + 1
                  if count >= requirement.count then
                     found = true
                     break
                  end
               else
                  found = true
                  break
               end
            end
         end

         if not found then
            all_satisfied = false
         end
      else
         self._log:error('Invalid delivery quest requirement type: %s', requirement.type)
      end
   end
   return all_satisfied
end

-- V-1026: delivery_quest_encounter.lua 54-61, an unchanged answer is not republished
local function R1026(self, session, request)
   if not self._sv.bulletin then
      return  -- Too late.
   end
   -- V-1026: an unchanged answer on the bulletin's own data table is already published. Left unpublished only while
   -- this player's dialog refreshes its net worth and placed item rows itself (the client half said so); the data
   -- table is read before the check, as the original assignment reads it
   local data = self._sv.bulletin_data
   local met = self:_check_requirements()
   if met == data.requirements_met and _client_ok(self) and _holds(self._sv.bulletin, data) then
      _c.republish_skipped = _c.republish_skipped + 1
      return
   end
   _c.republished = _c.republished + 1
   data.requirements_met = met  -- For display only.
   self._sv.bulletin:set_data(self._sv.bulletin_data)
   self.__saved_variables:mark_changed()
end

-- V-1014: heal_entity_adjacent_with_magic_action.lua 83-128, the best treatable condition without the sorted lists
local function R1014(self, healer, target, medic_capabilities)
   log_magic:debug('%s performing _heal on %s', healer, target)
   
   if not target:is_valid() then
      return
   end

   -- remove X number of the top priority treatable conditions
   for i = 1, medic_capabilities.num_conditions_to_cure or 1 do
      -- V-1014: one pass over the categories picks the unique best treatable condition; a tie, an odd value or an
      -- empty category takes the original sorted list for this pass
      local any, best, fallback = _scan_conditions(target, medic_capabilities.cure_conditions)
      if fallback then
         _c.cure_fallbacks = _c.cure_fallbacks + 1
         local conditions = healing_lib.get_conditions_needing_cure(target)
         if not next(conditions) then
            break
         end

         -- go through until we have something we can treat
         if medic_capabilities.cure_conditions then
            for _, condition in ipairs(conditions) do
               local cure_rank = medic_capabilities.cure_conditions[condition.condition]
               if cure_rank then
                  log_magic:debug('%s curing condition %s (rank %s) on %s', healer, condition.condition, cure_rank, target)
                  healing_lib.cure_conditions(target, {[condition.condition] = cure_rank})
                  break
               end
            end
         end
      else
         if not any then
            break
         end
         _c.lists_not_built = _c.lists_not_built + 1
         if best then
            local cure_rank = medic_capabilities.cure_conditions[best]
            log_magic:debug('%s curing condition %s (rank %s) on %s', healer, best, cure_rank, target)
            healing_lib.cure_conditions(target, {[best] = cure_rank})
         end
      end
   end

   healing_lib.heal_target(healer, target, medic_capabilities.health_healed or 1, medic_capabilities.guts_healed)

	if medic_capabilities.apply_buff then
		radiant.entities.add_buff(target, medic_capabilities.apply_buff, {
         source = healer,
         source_player = radiant.entities.get_player_id(healer),
      })
   end
   
   -- set this ability on cooldown
   local cooldown = medic_capabilities.cooldown or '12h'
   if not radiant.util.is_number(cooldown) then
      cooldown = stonehearth.calendar:debug_game_seconds_to_realtime(stonehearth.calendar:parse_duration(medic_capabilities.cooldown), true)
   end
   local combat_state = healer:add_component('stonehearth:combat_state')
   combat_state:start_cooldown('stonehearth_ace:magic_medic', cooldown)

   radiant.events.trigger_async(healer, 'stonehearth:healer:healed_entity', { entity = target })
end

-- V-1082: ace_combat_idle_shuffle_action.lua 3-25, the speed before the weapon
local function R1082(self, entity)
   local entity_data = radiant.entities.get_entity_data(entity, 'stonehearth:combat')

   if entity_data and entity_data.no_shuffle ~= nil then
      return entity_data.no_shuffle
   end

   local attributes_comp = entity:get_component('stonehearth:attributes')
   local speed = attributes_comp and attributes_comp:get_attribute('speed')
   if speed and speed < 10 then
      -- V-1082: the speed alone decides; the weapon is read only when it does not
      _c.speed_exits = _c.speed_exits + 1
      return true
   end
   local weapon = stonehearth.combat:get_main_weapon(entity)
   local weapon_data = weapon and radiant.entities.get_entity_data(weapon, 'stonehearth:combat:weapon_data')
   local ranged = weapon_data and weapon_data['base_ranged_damage']

   if ranged and ranged > 0 then
      return true
   end

   return false
end

-- V-1083: execute_heal_action.lua 18-43, without the two fields nothing reads
local function R1083(self, ai, entity, args)
   -- if the target is bedridden we don't want to do a ranged heal
   if radiant.entities.has_buff(args.target, 'stonehearth:buffs:hidden:needs_medical_attention') then
      return
   end

   local weapon = stonehearth.combat:get_main_weapon(entity)

   if not weapon or not weapon:is_valid() then
      return
   end

   -- V-1083: no healing data stored (run hands it to _heal, which never reads that argument)
   _c.data_reads_saved = _c.data_reads_saved + 1

   -- refetch every start_thinking as the set of actions may have changed
   self._heal_types = stonehearth.combat:get_combat_actions(entity, 'stonehearth:combat:healing_spells')

   if not next(self._heal_types) then
      -- no ranged attacks
      return
   end

   -- V-1083: no offset point per think (only _get_target_point reads it, and nothing calls that; the class holds one)
   _c.points_saved = _c.points_saved + 1

   self:_choose_heal_action(ai, entity, args)
end

V.R = { progress = R1023, quality = R1025, recalc = R1026, magic = R1014, shuffle = R1082, think = R1083 }
local ACE_CQ = 'stonehearth_ace/monkey_patches/ace_collection_quest_encounter.lua'
local ACE_QS = 'stonehearth_ace/components/quest_storage/quest_storage_component.lua'
local HEAL = 'ai/actions/combat/execute_heal_action.lua'
-- { class paths (every distinct table found is patched), slot, file suffix, first, last }
V.PINS = {
   v1023 = { { 'stonehearth.services.server.game_master.controllers.encounters.collection_quest_encounter' }, '_update_progress', ACE_CQ, 165, 198 },
   v1025 = { { 'stonehearth.services.server.game_master.controllers.encounters.delivery_quest_encounter' }, '_check_requirements',
             'stonehearth_ace/monkey_patches/ace_delivery_quest_encounter.lua', 101, 212 },
   v1026 = { { 'stonehearth.services.server.game_master.controllers.encounters.delivery_quest_encounter' }, '_on_recalculate_requirements',
             'stonehearth/services/server/game_master/controllers/encounters/delivery_quest_encounter.lua', 54, 61 },
   v1014 = { { 'stonehearth_ace.ai.actions.health.heal_entity_adjacent_with_magic_action', 'stonehearth_ace:actions:health:heal_entity_adjacent_with_magic' },
             '_heal', 'stonehearth_ace/ai/actions/health/heal_entity_adjacent_with_magic_action.lua', 83, 128 },
   v1082 = { { 'stonehearth.ai.actions.combat.combat_idle_shuffle_action' }, '_no_shuffle',
             'stonehearth_ace/monkey_patches/ace_combat_idle_shuffle_action.lua', 3, 25 },
   v1083 = { { 'stonehearth_ace.ai.actions.combat.execute_heal_action', 'stonehearth:actions:combat:heal:execute_heal' }, 'start_thinking', HEAL, 18, 43 },
}
-- the bodies a replica's equality relies on: { slot, { file, first, last }, ... } (any listed span passes)
V.DEPS = {
   v1023 = { { '_get_stored_item_quantity', { ACE_CQ, 155, 163 } } },
   v1083 = { { 'run', { HEAL, 71, 117 }, { HEAL, 71, 112 } }, { '_heal', { HEAL, 141, 159 }, { HEAL, 136, 148 } } },
}
local QS_PIN = { 'stonehearth_ace.components.quest_storage.quest_storage_component', 'get_requirements_status', ACE_QS, 90, 100 }
local HL_PIN = { 'stonehearth_ace.ai.lib.healing_lib', 'get_conditions_needing_cure', 'ai/lib/healing_lib.lua', 40, 72 }
V.QS_PIN, V.HL_PIN = QS_PIN, HL_PIN

local SPEC = {
   v1023 = { R1023, 'progress_calls', 'rows_not_copied', 'a collection quest\'s progress read its quest storage without copying the status rows' },
   v1025 = { R1025, 'delivery_checks', 'quality_breaks', 'a delivery quest\'s quality count stopped at its threshold' },
   v1026 = { R1026, 'recalcs', 'republish_skipped', 'an unchanged delivery quest answer was not republished' },
   v1014 = { R1014, 'magic_heals', 'lists_not_built', 'a magic cure picked its condition without building the sorted lists' },
   v1082 = { R1082, 'shuffle_checks', 'speed_exits', 'a slow unit\'s shuffle check answered without reading its weapon' },
   v1083 = { R1083, 'heal_thinks', 'points_saved', 'a combat heal thought without the weapon data and offset nothing reads' },
}
local TEXT = {
   v1023_fix = 'a collection quest\'s progress reads its quest storage once per call, no status copies searched per item; same progress',
   v1025_fix = 'a delivery quest\'s quality count stops once the threshold is reached; same answer',
   v1026_fix = 'an unchanged delivery quest answer is not republished while the player\'s dialog refreshes its own rows; same rows',
   v1014_fix = 'a magic cure picks the best treatable condition in one pass; ties keep the sorted lists; same cures',
   v1082_fix = 'the combat shuffle check reads the weapon only when the speed does not decide; same answer',
   v1083_fix = 'a combat heal no longer stores weapon data and an offset nothing reads; same heals',
}
local ORDER = { 'v1023', 'v1025', 'v1026', 'v1014', 'v1082', 'v1083' }

-- the wrapper: MPGate first, then the replica; one receipt when its saved work first moves
local function _wrap(id, orig, spec)
   local key, replica, calls, work, msg = id .. '_fix', spec[1], spec[2], spec[3], spec[4]
   return function(self, ...)
      if MPGate.latched_for(key) then return orig(self, ...) end
      _c[calls] = _c[calls] + 1
      local before = _c[work]
      local a, b = replica(self, ...)
      if _c[work] ~= before then _receipt(id, msg) end
      return a, b
   end
end

local function _load(path)
   if path:find(':', 1, true) then return radiant.mods.load_script(path) end
   return radiant.mods.require(path)
end
-- every distinct class table the paths give (the AI's alias and the module path may or may not be one table)
local function _classes(paths)
   local out = {}
   for _, p in ipairs(paths) do
      local ok, C = pcall(_load, p)
      if ok and type(C) == 'table' then
         local dup = false
         for _, x in ipairs(out) do if rawequal(x, C) then dup = true end end
         if not dup then out[#out + 1] = C end
      end
   end
   return out
end
local function _pin_any(fn, spans)
   local got
   for i = 2, #spans do
      local ok, g = _pin(fn, spans[i][1], spans[i][2], spans[i][3])
      if ok then return true end
      got = g
   end
   return false, got
end
local function _check_one(id, C, P)
   local f = rawget(C, P[2])
   local okp, got = _pin(f, P[3], P[4], P[5])
   assert(okp, P[2] .. ' is not the pinned body ' .. P[3] .. ':' .. P[4] .. '-' .. P[5] .. ' (read ' .. tostring(got) .. ')')
   for _, d in ipairs(V.DEPS[id] or {}) do
      local g = rawget(C, d[1])
      local okd, why = _pin_any(g, d)
      -- V-1190's _heal replica reads no weapon data either
      if not okd and not (id == 'v1083' and d[1] == '_heal' and rawget(C, '_aoc_v1190') == true and type(g) == 'function') then
         error(d[1] .. ' is not a pinned body (read ' .. tostring(why) .. ')')
      end
   end
   return f
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local keys = {}
   for _, id in ipairs(ORDER) do keys[#keys + 1] = id .. '_fix' end
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local want, err = {}, {}
   for _, k in ipairs(keys) do want[k] = radiant.util.get_config(k, true) ~= false end
   if want.v1023_fix then
      local ok, why = pcall(function()
         local QS = _load(QS_PIN[1])
         assert(type(QS) == 'table', 'quest storage class missing')
         local okp, got = _pin(rawget(QS, QS_PIN[2]), QS_PIN[3], QS_PIN[4], QS_PIN[5])
         assert(okp, 'get_requirements_status is not the pinned body (read ' .. tostring(got) .. ')')
      end)
      if not ok then err.v1023_fix = tostring(why) end
   end
   if want.v1014_fix then
      local ok, why = pcall(function()
         local HL = _load(HL_PIN[1])
         assert(type(HL) == 'table', 'healing_lib missing')
         local okp, got = _pin(rawget(HL, HL_PIN[2]), HL_PIN[3], HL_PIN[4], HL_PIN[5])
         assert(okp, 'get_conditions_needing_cure is not the pinned body (read ' .. tostring(got) .. ')')
         assert(type(HL.cure_conditions) == 'function' and type(HL.heal_target) == 'function', 'healing_lib cure/heal missing')
         assert(type(stonehearth.constants.healing.SPECIAL_ATTENTION_CONDITIONS) == 'table', 'special attention conditions missing')
         healing_lib = HL
      end)
      if not ok then err.v1014_fix = tostring(why) end
   end
   local plan = {}
   for _, id in ipairs(ORDER) do
      local k = id .. '_fix'
      if want[k] and not err[k] then
         local ok, why = pcall(function()
            local P = V.PINS[id]
            local list = _classes(P[1])
            assert(#list > 0, 'class missing')
            for _, C in ipairs(list) do
               plan[#plan + 1] = { id = id, C = C, name = P[2], f = _check_one(id, C, P) }
            end
         end)
         if not ok then err[k] = tostring(why) end
      end
   end
   for _, p in ipairs(plan) do
      local k = p.id .. '_fix'
      if not err[k] then
         V.orig[p.id] = V.orig[p.id] or p.f
         p.C[p.name] = _wrap(p.id, p.f, SPEC[p.id])
         if p.id == 'v1083' and rawget(p.C, '_target_offset') == nil then rawset(p.C, '_target_offset', Point3(0, 1, 0)) end
         V.on[k] = true
      end
   end
   for _, k in ipairs(keys) do
      if not want[k] then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      elseif err[k] then
         log:always('PATCH %s SKIPPED err=%s', k, err[k])
      else
         log:always('PATCH %s INSTALLED (%s)', k, TEXT[k])
      end
   end
   pcall(function() require('lib.perf_counters').register('v1023', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for k, v in pairs(V.on) do o['on_' .. k] = v and 1 or 0 end
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 67f8f5a7
