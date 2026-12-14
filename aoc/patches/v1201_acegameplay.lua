--[[
   V-1201, V-1202, V-1203, V-1190 and V-1200: five ACE gameplay errors, fixed on Alviun's word 2026-11-19 ("V-1201: ja,
   V-1202: ja, V-1203: ja, V-1190: ja, V-1200: ja"). Each has its own kill switch (v1201_fix .. v1200_fix, default on),
   its own INSTALLED/SKIPPED row and one bounded receipt (never under the cell flag). Server; ACE only. Every seam is
   pinned to ACE's body (file and line range); an unknown shape keeps ACE.

   V-1201 weather food and drink: AceWeatherService:get_weather_type (ace_weather_service.lua:149-158) answers the KEY
   of constants.weather.weather_types (COLD / HOT), but the raters compare with its VALUE (ace_eating_lib.lua:69-80,
   drinking_lib.lua:63-74), so warming and refreshing food and drink never get their weather score. Also, a weather
   state's json is loaded only on create and for legacy saves (ace_weather_state.lua:21-27, :77-79), so after a normal
   load get_json is nil until the next weather. Fix: get_current_weather_type (its only callers are the eat and drink
   actions) answers the value; get_json loads the weather's json once more when it is missing (memory only, _sv
   untouched). MPGate first.
   V-1202 Candledark scarecrow: TrickedScript:destroy_crops (tricked_script.lua:113-121) kills every crop in the world
   with the scenario's chance. Fix: the same draw for every crop in the same order, but only crops of ctx.player_id die.
   Its purpose is multiplayer, so it does not use MPGate.
   V-1203 herbalist harvest: _create_products (herbalist_planter_component.lua:492-527) clips the extra-loot rolls to
   the planter's free storage also when a herbalist harvests by hand and spills what does not fit. Fix: for a call with
   a harvester the clip reads an empty storage (its capacity at least the product count); passive calls are unchanged.
   MPGate first.
   V-1190 cleric heal buffs: HealRangedInSight:_heal (execute_heal_action.lua:141-159) calls
   apply_buffs(target, healer, heal_info), which reads the PATIENT's target buffs and puts them on the HEALER. Fix: the
   same body with the healer's target buffs (its equipment and the heal's appliable_target_buffs) put on the patient
   with the healer as the source; self buffs, healing, the event and the order are unchanged. MPGate first.
   V-1200 kill reward: ACE's battery (ace_combat_service.lua) books _on_target_killed (XP, kill stats, participants,
   loot, the auto-craft order) before modify_health, which rejects the damage of an invulnerable target and leaves an
   unkillable one at 1 health (ace_entities.lua:131-170). Fix: _on_target_killed does nothing for a target with either
   property (its only caller is the battery). MPGate first.
]]

local MPGate = require 'lib.mp_gate'

local V1201 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1201'))

local _installed = false
local _c = { weather_typed = 0, json_reloaded = 0, crops_drawn = 0, crops_killed = 0, crops_spared = 0, harvests = 0,
             harvests_unclipped = 0, heals = 0, heal_target_buffs = 0, kills = 0, kills_skipped = 0, delegated_mp = 0,
             v1329_texts_skipped = 0, delivered_v1201 = 0, delivered_v1202 = 0, delivered_v1203 = 0, delivered_v1190 = 0, delivered_v1200 = 0 }
V1201.counters = _c
V1201._cell_active = false
V1201.on = {}

-- the function's file and exact line range, as the game loaded it
local function _pin(fn, file, first, last)
   local info = type(fn) == 'function' and debug.getinfo(fn, 'S') or nil
   if not info then return false, 'not a function' end
   local src = tostring(info.short_src or ''):lower():gsub('\\', '/')
   if not src:find(file, 1, true) or info.linedefined ~= first or info.lastlinedefined ~= last then
      return false, src .. ':' .. tostring(info.linedefined) .. '-' .. tostring(info.lastlinedefined)
   end
   return true
end
local function _need(fn, file, first, last, what)
   local ok, got = _pin(fn, file, first, last)
   assert(ok, what .. ' is not ACE\'s ' .. file .. ':' .. first .. '-' .. last .. ' (read ' .. tostring(got) .. ')')
end
local function _receipt(key, msg)
   if V1201._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   log:always('%s DELIVERED #1 %s', key:upper(), msg)
end

-- V-1201 -----------------------------------------------------------------------------------------------------------
local function _install_v1201()
   local WT = stonehearth.constants.weather and stonehearth.constants.weather.weather_types
   assert(type(WT) == 'table' and type(WT.COLD) == 'string' and type(WT.HOT) == 'string', 'weather_types missing')
   local WS = radiant.mods.require('stonehearth.services.server.weather.weather_service')
   local St = radiant.mods.require('stonehearth.services.server.weather.weather_state')
   assert(type(WS) == 'table' and type(St) == 'table', 'weather classes missing')
   assert(rawget(WS, '_aoc_v1201') == nil, 'already patched')
   local live_type = rawget(WS, 'get_current_weather_type')
   local live_json = rawget(St, 'get_json')
   _need(live_type, 'ace_weather_service.lua', 160, 163, 'get_current_weather_type')
   _need(live_json, 'ace_weather_state.lua', 343, 345, 'get_json')
   rawset(WS, '_aoc_v1201', true)
   rawset(St, 'get_json', function(self)
      local json = live_json(self)
      if json == nil and not MPGate.latched() then
         local uri = type(self._sv) == 'table' and self._sv.uri or nil
         if type(uri) == 'string' then
            local ok, loaded = pcall(radiant.resources.load_json, uri, true, true)
            if ok and type(loaded) == 'table' then
               self._json = loaded
               json = loaded
               _c.json_reloaded = _c.json_reloaded + 1
            end
         end
      end
      return json
   end)
   rawset(WS, 'get_current_weather_type', function(self)
      local t = live_type(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return t
      end
      local v = type(t) == 'string' and WT[t] or nil
      if v then
         _c.weather_typed = _c.weather_typed + 1
         -- V-1329: the receipt's text is built only while the receipt can still be written (it is concatenated before
         -- _receipt can decline it; the eat and drink raters ask on every filter reconsideration)
         if _c.delivered_v1201 == 0 and not V1201._cell_active then
            _receipt('v1201', 'food and drink choices read the weather as ' .. v .. ' (ACE: ' .. t .. ', never matched)')
         else
            _c.v1329_texts_skipped = _c.v1329_texts_skipped + 1
         end
         return v
      end
      return t
   end)
   return 'the current weather type is the constant\'s value the eat and drink raters compare with; a missing weather json is loaded again'
end

-- V-1202 -----------------------------------------------------------------------------------------------------------
local function _install_v1202()
   local T = radiant.mods.require('stonehearth_ace.services.server.game_master.controllers.script_encounters.candledark.tricked_script')
   assert(type(T) == 'table', 'TrickedScript missing')
   assert(rawget(T, '_aoc_v1202') == nil, 'already patched')
   local live = rawget(T, 'destroy_crops')
   _need(live, 'tricked_script.lua', 113, 121, 'destroy_crops')
   local rng = _radiant.math.get_default_rng()
   rawset(T, '_aoc_v1202', true)
   rawset(T, 'destroy_crops', function(self, chance)
      local ctx = type(self._sv) == 'table' and self._sv.ctx or nil
      local player_id = type(ctx) == 'table' and ctx.player_id or nil
      if type(player_id) ~= 'string' then
         return live(self, chance)
      end
      -- tricked_script.lua:113-121 with the kill limited to the tricked player's crops; the draws are ACE's
      for _, entity in pairs(_radiant.sim.get_all_entities()) do
         if entity:get_component('stonehearth:crop') then
            _c.crops_drawn = _c.crops_drawn + 1
            if rng:get_real(0, 1) <= chance then
               if radiant.entities.get_player_id(entity) == player_id then
                  _c.crops_killed = _c.crops_killed + 1
                  radiant.entities.kill_entity(entity)
               else
                  _c.crops_spared = _c.crops_spared + 1
                  _receipt('v1202', 'a Candledark trick left another player\'s crop alive (ACE: every crop in the world)')
               end
            end
         end
      end
   end)
   return 'the scarecrow trick draws for every crop as ACE does and kills only the tricked player\'s crops'
end

-- V-1203 -----------------------------------------------------------------------------------------------------------
local function _install_v1203()
   local P = radiant.mods.require('stonehearth_ace.components.herbalist_planter.herbalist_planter_component')
   assert(type(P) == 'table', 'HerbalistPlanterComponent missing')
   assert(rawget(P, '_aoc_v1203') == nil, 'already patched')
   local live = rawget(P, '_create_products')
   _need(live, 'herbalist_planter_component.lua', 492, 527, '_create_products')
   rawset(P, '_aoc_v1203', true)
   rawset(P, '_create_products', function(self, harvester, product_uri, quantity, loot_table_data)
      if harvester == nil or MPGate.latched() or type(quantity) ~= 'number' or self._storage == nil then
         return live(self, harvester, product_uri, quantity, loot_table_data)
      end
      _c.harvests = _c.harvests + 1
      if loot_table_data == nil then
         return live(self, harvester, product_uri, quantity, loot_table_data)
      end
      -- the clip at :509 is the only reader of self._storage in the body and runs after the primary products went out,
      -- so it is read there: for a hand harvest it sees an empty storage of at least `quantity` slots
      local storage = self._storage
      local clipped = false
      self._storage = setmetatable({
            get_capacity = function() return math.max(storage:get_capacity(), quantity) end,
            get_num_items = function()
               if storage:get_capacity() - storage:get_num_items() < quantity then clipped = true end
               return 0
            end },
         { __index = function(_, k)
              local v = storage[k]
              if type(v) == 'function' then return function(_, ...) return v(storage, ...) end end
              return v
           end })
      local ok, r = pcall(live, self, harvester, product_uri, quantity, loot_table_data)
      self._storage = storage
      if not ok then
         error(r, 0)
      end
      if clipped then
         _c.harvests_unclipped = _c.harvests_unclipped + 1
         _receipt('v1203', 'a herbalist\'s hand harvest rolled all its extra products although the planter\'s storage was short of room (ACE: clipped to the free slots)')
      end
      return r
   end)
   return 'a herbalist\'s hand harvest rolls its extra products whatever the planter holds; passive output still fits the storage'
end

-- V-1190 -----------------------------------------------------------------------------------------------------------
local function _install_v1190()
   local H = radiant.mods.require('stonehearth_ace.ai.actions.combat.execute_heal_action')
   local HealContext = radiant.mods.require('stonehearth.services.server.combat.heal_context')
   assert(type(H) == 'table' and HealContext ~= nil, 'HealRangedInSight or HealContext missing')
   assert(rawget(H, '_aoc_v1190') == nil, 'already patched')
   local live = rawget(H, '_heal')
   _need(live, 'execute_heal_action.lua', 141, 159, '_heal')
   local combat = stonehearth.combat
   assert(combat and type(combat.get_appliable_buffs) == 'function' and type(combat.try_inflict_debuffs) == 'function', 'ACE combat buffs missing')
   rawset(H, '_aoc_v1190', true)
   rawset(H, '_heal', function(self, healer, target, weapon_data)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return live(self, healer, target, weapon_data)
      end
      -- execute_heal_action.lua:141-159; only the target buffs differ
      if not target:is_valid() then
         return
      end
      _c.heals = _c.heals + 1
      local heal_info = self._heal_info
      stonehearth.combat:apply_buffs(healer, healer, heal_info)
      local total_healing = stonehearth.combat:calculate_healing(healer, target, heal_info)
      local heal_context = HealContext(healer, target, total_healing)
      -- the healer's target buffs (its equipment and the heal), on the patient, with the healer as the source
      local buffs = stonehearth.combat:get_appliable_buffs(healer, heal_info, false)
      if #buffs > 0 then
         _c.heal_target_buffs = _c.heal_target_buffs + 1
         _receipt('v1190', 'a heal put its target buffs on the patient (ACE: on the healer)')
      end
      stonehearth.combat:try_inflict_debuffs(target, buffs, healer)
      if stonehearth.combat:heal(heal_context) then
         radiant.events.trigger_async(healer, 'stonehearth:healer:healed_entity_in_combat', { entity = target })
      end
   end)
   return 'a heal puts the healer\'s target buffs on the patient; self buffs and healing as before'
end

-- V-1200 -----------------------------------------------------------------------------------------------------------
local function _install_v1200()
   local C = radiant.mods.require('stonehearth.services.server.combat.combat_service')
   assert(type(C) == 'table', 'CombatService missing')
   assert(rawget(C, '_aoc_v1200') == nil, 'already patched')
   local function is_base(fn) return (_pin(fn, 'ace_combat_service.lua', 317, 333)) end
   -- ACE's body in the slot, or under a listed wrapper (Hunter) in that wrapper's backup field; under Hunter its
   -- wrapper still gives its own hunter XP before it calls the backup
   local RS = require 'lib.reseat'
   local field, live, via = RS.resolve(C, '_on_target_killed', is_base)
   if not field then
      _need(rawget(C, '_on_target_killed'), 'ace_combat_service.lua', 317, 333, '_on_target_killed')
      error('_on_target_killed: ' .. tostring(live), 0)
   end
   assert(type(radiant.entities.has_property) == 'function', 'ACE has_property missing')
   rawset(C, '_aoc_v1200', true)
   local fixed = function(self, attacker, target)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return live(self, attacker, target)
      end
      _c.kills = _c.kills + 1
      if target and target:is_valid() and (radiant.entities.has_property(target, 'invulnerable') or radiant.entities.has_property(target, 'unkillable')) then
         _c.kills_skipped = _c.kills_skipped + 1
         _receipt('v1200', 'a lethal hit on an invulnerable or unkillable target booked no kill (ACE: XP and kill stats for a living target)')
         return
      end
      return live(self, attacker, target)
   end
   rawset(C, field, fixed)
   -- Hunter takes the body it wraps from ACE's patch table: after a later Hunter mixin the fix goes back under it
   RS.watch('v1200_fix', C, '_on_target_killed', is_base, fixed, function(msg) log:always('%s', msg) end)
   RS.note('v1200_fix', C, '_on_target_killed', fixed)
   -- under The Hunter its wrapper gives its own hunter XP before it calls the backup: only ACE's kill booking is held
   local partial = (via and via.mod == 'hunter') and '; The Hunter\'s own hunter XP is still given' or ''
   return 'no kill reward for a target that survives the hit as invulnerable or unkillable' .. RS.where(field, via) .. partial
end

local FIXES = {
   { key = 'v1201_fix', fn = _install_v1201 },
   { key = 'v1202_fix', fn = _install_v1202 },
   { key = 'v1203_fix', fn = _install_v1203 },
   { key = 'v1190_fix', fn = _install_v1190 },
   { key = 'v1200_fix', fn = _install_v1200 },
}
V1201.FIXES = FIXES

function V1201.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local function all(msg)
      for _, f in ipairs(FIXES) do log:always('PATCH %s SKIPPED (%s)', f.key, msg) end
   end
   if radiant.util.get_config('patches_enabled', true) == false then
      all('patches disabled -- baseline mode')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      all('ACE not present')
      return
   end
   for _, f in ipairs(FIXES) do
      if radiant.util.get_config(f.key, true) == false then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', f.key, f.key)
      else
         local ok, what = pcall(f.fn)
         if ok then
            V1201.on[f.key] = true
            log:always('PATCH %s INSTALLED (%s)', f.key, tostring(what))
         else
            log:always('PATCH %s SKIPPED (err=%s)', f.key, tostring(what))
         end
      end
   end
   pcall(function() require('lib.perf_counters').register('v1201', _c) end)
end

return V1201
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 39b11f9b
