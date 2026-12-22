
local V196 = {}

local _installed = false

local function _scan(ec)
   local base_armor = 0
   local self_buffs = {}
   local target_buffs = {}
   local debuffs = {}
   local items = ec:get_all_items()
   for _, item in pairs(items) do
      local item_armor = radiant.entities.get_entity_data(item, 'stonehearth:combat:armor_data')
      if item_armor and item_armor.base_damage_reduction then
         base_armor = base_armor + item_armor.base_damage_reduction
      end
      local item_buff_data = radiant.entities.get_entity_data(item, 'stonehearth:buffs')
      if item_buff_data then
         if item_buff_data.inflictable_debuffs then
            debuffs[#debuffs + 1] = item_buff_data.inflictable_debuffs
         end
         if item_buff_data.appliable_self_buffs then
            self_buffs[#self_buffs + 1] = item_buff_data.appliable_self_buffs
         end
         if item_buff_data.appliable_target_buffs then
            target_buffs[#target_buffs + 1] = item_buff_data.appliable_target_buffs
         end
      end
   end
   return { base_armor = base_armor, self_buffs = self_buffs,
            target_buffs = target_buffs, debuffs = debuffs }
end

local function _cache(ec)
   local c = ec._sperf_v196_cache
   if c == nil then
      c = _scan(ec)
      ec._sperf_v196_cache = c
   end
   return c
end
V196._cache = _cache

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v196_equipment'), require('lib.ace_version').why('v196_equipment'))

   local CS = radiant.mods.require('stonehearth.services.server.combat.combat_service')
   assert(type(CS) == 'table', 'CombatService saknas')
   assert(rawget(CS, '_sperf_v196') == nil, 'already patched')
   local EC = radiant.mods.require('stonehearth.components.equipment.equipment_component')
   assert(type(EC) == 'table', 'EquipmentComponent saknas')
   assert(rawget(EC, '_sperf_v196') == nil, 'equipment already patched')

   local guards = {
      { CS.get_appliable_buffs, 'ace_combat_service', 585, 610, 'get_appliable_buffs', 595, 620 },  -- 595-620: ACE 0.9.6.23b, same text
      { CS.get_inflictable_debuffs, 'combat_service', 394, 418, 'get_inflictable_debuffs' },
      { CS.calculate_total_armor, 'combat_service', 261, 287, 'calculate_total_armor' },
   }
   for _, g in ipairs(guards) do
      local d = debug.getinfo(g[1], 'S')
      assert(d.short_src:find(g[2], 1, true)
         and ((d.linedefined == g[3] and d.lastlinedefined == g[4]) or (d.linedefined == g[6] and d.lastlinedefined == g[7])),
         g[5] .. ' moved/wrapped: ' .. tostring(d.short_src)
         .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end
   assert(type(EC._trigger_equipment_changed) == 'function', '_trigger saknas')
   assert(type(EC.get_all_items) == 'function', 'get_all_items saknas')
   local dt = debug.getinfo(EC._trigger_equipment_changed, 'S')
   assert(dt.short_src:find('equipment_component', 1, true),
      '_trigger_equipment_changed frammande: ' .. tostring(dt.short_src))

   CS._sperf_v196 = true
   EC._sperf_v196 = true

   local old_trigger = EC._trigger_equipment_changed
   EC._trigger_equipment_changed = function(self, ...)
      self._sperf_v196_cache = nil
      return old_trigger(self, ...)
   end

   CS.get_appliable_buffs = function(self, entity, ability_info, is_self_buff)
      local entity_data = radiant.entities.get_entity_data(entity, 'stonehearth:buffs')
      local buff_list = {}
      local buff_type = is_self_buff and 'appliable_self_buffs' or 'appliable_target_buffs'
      if entity_data and entity_data[buff_type] then
         table.insert(buff_list, entity_data[buff_type])
      end
      if ability_info and ability_info[buff_type] then
         table.insert(buff_list, ability_info[buff_type])
      end

      local equipment_component = entity:get_component('stonehearth:equipment')
      if equipment_component then
         local c = _cache(equipment_component)
         local src = is_self_buff and c.self_buffs or c.target_buffs
         for i = 1, #src do
            table.insert(buff_list, src[i])
         end
      end

      return buff_list
   end

   CS.get_inflictable_debuffs = function(self, entity, attack_info)
      local entity_data = radiant.entities.get_entity_data(entity, 'stonehearth:buffs')
      local debuff_list = {}
      if entity_data and entity_data.inflictable_debuffs then
         table.insert(debuff_list, entity_data.inflictable_debuffs)
      end
      if attack_info and attack_info.inflictable_debuffs then
         table.insert(debuff_list, attack_info.inflictable_debuffs)
      end

      local equipment_component = entity:get_component('stonehearth:equipment')
      if equipment_component then
         local c = _cache(equipment_component)
         for i = 1, #c.debuffs do
            table.insert(debuff_list, c.debuffs[i])
         end
      end

      return debuff_list
   end

   CS.calculate_total_armor = function(self, entity)
      local equipment_component = entity:get_component('stonehearth:equipment')
      local total_armor = 0

      if equipment_component then
         total_armor = _cache(equipment_component).base_armor
      end

      local attributes_component = entity:get_component('stonehearth:attributes')
      if attributes_component then
         local additive_armor_modifier = attributes_component:get_attribute('additive_armor_modifier', 0)
         local multiplicative_armor_modifier = attributes_component:get_attribute('multiplicative_armor_modifier', 1)
         total_armor = radiant.math.round((total_armor + additive_armor_modifier) * multiplicative_armor_modifier)
         if total_armor < 0 then
            total_armor = 0
         end
      end

      return total_armor
   end
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local CS = radiant.mods.require('stonehearth.services.server.combat.combat_service')
   local EC = radiant.mods.require('stonehearth.components.equipment.equipment_component')
   assert(rawget(CS, '_sperf_v196') == true, 'v196_fix ej installerad')

   local SWORD = 'stonehearth:weapons:wooden_sword'

   local function mk_item(uri)
      return { get_uri = function() return uri end }
   end
   local function mk_ec(items)
      local ec = setmetatable({ _sv = { equipped_items = items }, scans = 0 }, { __index = EC })
      local real_get = EC.get_all_items
      ec.get_all_items = function(self)
         self.scans = self.scans + 1
         return real_get(self)
      end
      return ec
   end
   local function mk_ent(ec, attrs)
      return {
         get_component = function(_, name)
            if name == 'stonehearth:equipment' then return ec end
            if name == 'stonehearth:attributes' and attrs then
               return { get_attribute = function(_, key, default)
                  return attrs[key] ~= nil and attrs[key] or default
               end }
            end
         end,
         get_uri = function() return 'stonehearth:object:transient' end,
      }
   end

   local ARMOR = 'stonehearth:armor:leather_vest'
   local armor_data = radiant.entities.get_entity_data(ARMOR, 'stonehearth:combat:armor_data')
   assert(armor_data and armor_data.base_damage_reduction, 'testrustningen saknar armor_data')
   local base = armor_data.base_damage_reduction

   local ec1 = mk_ec({ torso = mk_item(ARMOR), weapon = mk_item(SWORD) })
   local ent1 = mk_ent(ec1, { additive_armor_modifier = 0, multiplicative_armor_modifier = 1 })
   local a1 = CS.calculate_total_armor(stonehearth.combat, ent1)
   CS.get_appliable_buffs(stonehearth.combat, ent1, nil, true)
   CS.get_inflictable_debuffs(stonehearth.combat, ent1, nil)
   k.one_scan = (ec1.scans == 1 and a1 == base) and 1 or 0

   local ent2 = mk_ent(ec1, { additive_armor_modifier = 5, multiplicative_armor_modifier = 2 })
   local a2 = CS.calculate_total_armor(stonehearth.combat, ent2)
   k.dynamic_attrs = (a2 == radiant.math.round((base + 5) * 2) and ec1.scans == 1) and 1 or 0

   local ability = { appliable_self_buffs = { 'sperf:v196:ab' } }
   local l1 = CS.get_appliable_buffs(stonehearth.combat, ent1, ability, true)
   local l2 = CS.get_appliable_buffs(stonehearth.combat, ent1, ability, true)
   k.fresh_tables = (not rawequal(l1, l2) and rawequal(l1[1], ability.appliable_self_buffs)) and 1 or 0

   ec1._sv.equipped_items.helm = mk_item(ARMOR)
   pcall(function() EC._trigger_equipment_changed(ec1) end)
   local a4 = CS.calculate_total_armor(stonehearth.combat, ent1)
   k.invalidation = (ec1.scans == 2 and a4 == base * 2) and 1 or 0

   ec1._sv.equipped_items.helm = nil
   pcall(function() EC._trigger_equipment_changed(ec1) end)
   local a5 = CS.calculate_total_armor(stonehearth.combat, ent1)
   k.remove_invalidates = (ec1.scans == 3 and a5 == base) and 1 or 0

   local entN = mk_ent(nil, { additive_armor_modifier = 0, multiplicative_armor_modifier = 1 })
   local a6 = CS.calculate_total_armor(stonehearth.combat, entN)
   local l6 = CS.get_inflictable_debuffs(stonehearth.combat, entN, nil)
   k.no_equipment = (a6 == 0 and #l6 == 0) and 1 or 0

   local atk = { inflictable_debuffs = { 'sperf:v196:atk' } }
   local l7 = CS.get_inflictable_debuffs(stonehearth.combat, ent1, atk)
   k.debuff_order = (rawequal(l7[1], atk.inflictable_debuffs)) and 1 or 0
end

function V196.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v196'))
   if radiant.util.get_config('v196_fix', true) ~= true then
      log:always('PATCH v196_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v196_fix %s%s',
      ok and 'INSTALLED (equipment generation cache for combat scans)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v196_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v196_nonce', 'none'))
      radiant.set_realtime_timer('v196 cell start', 25000, function()
         local k = { one_scan = -1, dynamic_attrs = -1, fresh_tables = -1,
                     invalidation = -1, remove_invalidates = -1, no_equipment = -1,
                     debuff_order = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V196CELL korfel: %s', tostring(errc))
         end
         log:always('V196CELL RESULT nonce=%s schema=1 one_scan=%d dynamic_attrs=%d fresh_tables=%d invalidation=%d remove_invalidates=%d no_equipment=%d debuff_order=%d err=%d',
            nonce, k.one_scan, k.dynamic_attrs, k.fresh_tables, k.invalidation,
            k.remove_invalidates, k.no_equipment, k.debuff_order, k.err)
      end)
   end
end

return V196
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4e1b830b
