
local V241 = {}

local _installed = false
local _c = { appeal_calls = 0, vitality_reuse = 0, kills = 0 }
V241.counters = _c

local function _guard(fn, file, from, to, name, forbid)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true)
      and (forbid == nil or not d.short_src:find(forbid, 1, true))
      and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _install_v241()
   _guard(radiant.entities.get_appeal_optimized, 'ace_entities', 876, 920,
      'get_appeal_optimized')
   V241._stock_appeal = radiant.entities.get_appeal_optimized

   radiant.entities.get_appeal_optimized = (function()
      local item_quality_bonuses = stonehearth.constants.item_quality.bonuses.appeal
      local floor = math.floor
      local min = math.min
      local abs = math.abs
      local VITALITY_PLANT_APPEAL_MULTIPLIER = stonehearth.constants.town_progression.bonuses.VITALITY_PLANT_APPEAL_MULTIPLIER
      local VITALITY_PLANTER_APPEAL_ADDITION = stonehearth.constants.town_progression.bonuses.VITALITY_PLANTER_APPEAL_ADDITION
      local catalog, get_catalog_data

      return function(entity, uri, player_id, has_town_vitality_bonus)
         if not catalog then
            catalog = stonehearth.catalog
            get_catalog_data = catalog.get_catalog_data
         end

         _c.appeal_calls = _c.appeal_calls + 1
         local catalog_data = get_catalog_data(catalog, uri)
         local appeal = catalog_data and catalog_data.appeal

         if appeal == nil then
            return nil
         end

         if entity then
            local item_quality = entity:get_component('stonehearth:item_quality')
            if item_quality and item_quality:is_initialized() then
               local quality = item_quality:get_quality()
               local bonus = item_quality_bonuses[quality]
               if bonus ~= nil then
                  if appeal < 0 then
                     -- If value is negative, tend the value towards 0 instead of applying the multiplier on top
                     appeal = min(appeal + (abs(appeal) * bonus), 0)
                  else
                     appeal = appeal + (appeal * bonus)
                  end
                  appeal = floor(appeal + 0.5)
               end
            end
         end

         -- Apply the vitality bonus through this narrow hook until a generic
         -- owner for town bonuses is available.
         if has_town_vitality_bonus then
            _c.vitality_reuse = _c.vitality_reuse + 1
            if catalog_data then
               if catalog_data.category == 'plants' then
                  appeal = floor(appeal * VITALITY_PLANT_APPEAL_MULTIPLIER + 0.5)
               elseif catalog_data.category == 'herbalist_planter' then
                  appeal = appeal + VITALITY_PLANTER_APPEAL_ADDITION
               end
            end
         end

         return appeal
      end
   end)()
end

local function _install_v248()
   _guard(radiant.entities.kill_entity, 'ace_entities', 325, 370, 'kill_entity')
   _guard(radiant.entities.get_display_name, 'entities', 237, 255,
      'get_display_name', 'ace_entities')
   _guard(radiant.entities.get_custom_name, 'entities', 257, 266,
      'get_custom_name', 'ace_entities')
   _guard(radiant.entities.get_custom_data, 'ace_entities', 402, 407, 'get_custom_data')
   V241._stock_kill = radiant.entities.kill_entity
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('entities'))

   radiant.entities.kill_entity = function(entity, kill_data)
      if entity and entity:is_valid() then
         log:debug('killing entity %s', entity)
         radiant.check.is_entity(entity)

         local sentient = false
         if radiant.entities.is_material(entity, 'human') then
            sentient = true
         else
            local pet_component = entity:get_component('stonehearth:pet')
            if pet_component and pet_component:is_pet() then
               entity:remove_component('stonehearth:loot_drops')
               sentient = true
            end
         end

         -- Notify listeners synchronously before deleting the item.
         radiant.events.trigger(entity, 'stonehearth:kill_event', {
            entity = entity,
            id = entity:get_id(),
            kill_data = kill_data
         })

         radiant.entities._run_kill_effect(entity)

         radiant.check.is_entity(entity)
         local name_component = entity:get_component('stonehearth:unit_info')
         local display_name
         if name_component then
            display_name = name_component:get_display_name()
         end
         if not display_name then
            local uri = entity:get_uri()
            local catalog_data = stonehearth.catalog:get_catalog_data(uri)
            if catalog_data then
               display_name = catalog_data.display_name
            end
         end
         display_name = display_name or ''

         local custom_name
         if name_component then
            custom_name = name_component:get_custom_name()
         end
         custom_name = custom_name or ''

         local custom_data
         if entity and entity:is_valid() then
            custom_data = name_component and name_component:get_custom_data()
         end
         _c.kills = _c.kills + 1

         -- Notify components that are not tied to a player.
         radiant.events.trigger_async(radiant.entities, 'stonehearth:entity_killed', {
            sentient = sentient,
            id = entity:get_id(),
            display_name = display_name,
            custom_name = custom_name,
            custom_data = custom_data,
            player_id = entity:get_player_id(),
            uri = entity:get_uri(),
            kill_data = kill_data
         })

         -- Use the standard entity-destruction path.
         radiant.entities.destroy_entity(entity)
      end
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v241 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V241COUNTERS %s appeal_calls=%d vitality_reuse=%d kills=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.appeal_calls, _c.vitality_reuse, _c.kills)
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
local function _find_catalog_uris()
   local catalog = stonehearth.catalog:get_catalog()
   local plain, plants, planter = nil, nil, nil
   for uri, data in pairs(catalog) do
      if data.appeal ~= nil then
         if plain == nil then
            plain = uri
         end
         if plants == nil and data.category == 'plants' then
            plants = uri
         end
         if planter == nil and data.category == 'herbalist_planter' then
            planter = uri
         end
         if plain and plants and planter then
            break
         end
      end
   end
   return plain, plants, planter
end

local function _mk_quality_entity(quality)
   return {
      get_component = function(_, name)
         if name == 'stonehearth:item_quality' and quality then
            return { is_initialized = function() return true end,
                     get_quality = function() return quality end }
         end
         return nil
      end,
   }
end

local function _run_cell(k)
   -- ==== V-241 =============================================================
   if V241._stock_appeal then
      local stock = V241._stock_appeal
      local live = radiant.entities.get_appeal_optimized
      local plain, plants, planter = _find_catalog_uris()

      local uris = { plain, plants, planter, 'aoc:not:a:real:uri' }
      local entities = { false, _mk_quality_entity(2), _mk_quality_entity(3) }
      local parity_ok = true
      local checked = 0
      for _, uri in pairs(uris) do
         for _, ent in ipairs(entities) do
            local e = ent ~= false and ent or nil
            for _, vit in ipairs({ false, true }) do
               local a = stock(e, uri, 'player_1', vit)
               local b = live(e, uri, 'player_1', vit)
               if a ~= b then
                  parity_ok = false
               end
               checked = checked + 1
            end
         end
      end
      k.appeal_parity = (parity_ok and checked >= 16) and 1 or 0
      k.appeal_branches = (plain ~= nil and plants ~= nil
         and stock(nil, plants, 'player_1', true) == live(nil, plants, 'player_1', true)
         and live(nil, plants, 'player_1', true) ~= nil) and 1 or 0
   end

   -- ==== V-248 =============================================================
   if V241._stock_kill then
      local lookups = { n = 0 }
      local unit_info = {
         get_display_name = function() return 'i18n(aoc:test_name)' end,
         get_custom_name = function() return 'Testalv' end,
         get_custom_data = function() return { title = 'aoc_test' } end,
      }
      local function mk_victim(with_ui)
         return {
            get_type_name = function() return 'class radiant::om::Entity' end,
            is_valid = function() return true end,
            get_id = function() return 4711 end,
            get_uri = function() return 'stonehearth:furniture:comfy_bed' end,
            get_player_id = function() return 'player_1' end,
            get_component = function(_, name)
               if name == 'stonehearth:unit_info' then
                  lookups.n = lookups.n + 1
                  return with_ui and unit_info or nil
               end
               return nil
            end,
            remove_component = function() end,
         }
      end

      local captured = nil
      local saved = {
         trigger = radiant.events.trigger,
         trigger_async = radiant.events.trigger_async,
         run_kill = radiant.entities._run_kill_effect,
         destroy = radiant.entities.destroy_entity,
         is_material = radiant.entities.is_material,
      }
      local ok, err = pcall(function()
         radiant.events.trigger = function() end
         radiant.events.trigger_async = function(obj, event, payload)
            if event == 'stonehearth:entity_killed' then
               captured = payload
            end
         end
         radiant.entities._run_kill_effect = function() end
         radiant.entities.destroy_entity = function() end
         radiant.entities.is_material = function() return true end

         local v = mk_victim(true)
         lookups.n = 0
         radiant.entities.kill_entity(v, { cause = 'cell' })
         local fix_lookups = lookups.n
         local p = captured
         local ok_payload = p ~= nil
            and p.display_name == 'i18n(aoc:test_name)'
            and p.custom_name == 'Testalv'
            and type(p.custom_data) == 'table' and p.custom_data.title == 'aoc_test'
            and p.id == 4711 and p.sentient == true
            and p.uri == 'stonehearth:furniture:comfy_bed'
            and p.kill_data ~= nil and p.kill_data.cause == 'cell'
         lookups.n = 0
         local dS = radiant.entities.get_display_name(v)
         local cS = radiant.entities.get_custom_name(v)
         local xS = radiant.entities.get_custom_data(v)
         k.kill_payload = (ok_payload and fix_lookups == 1 and lookups.n == 3
            and dS == p.display_name and cS == p.custom_name
            and xS.title == p.custom_data.title) and 1 or 0

         local v2 = mk_victim(false)
         captured = nil
         radiant.entities.kill_entity(v2, nil)
         local p2 = captured
         local expected_display = radiant.entities.get_display_name(v2)
         k.kill_fallback = (p2 ~= nil
            and p2.display_name == expected_display
            and p2.custom_name == '' and p2.custom_data == nil) and 1 or 0
      end)
      radiant.events.trigger = saved.trigger
      radiant.events.trigger_async = saved.trigger_async
      radiant.entities._run_kill_effect = saved.run_kill
      radiant.entities.destroy_entity = saved.destroy
      radiant.entities.is_material = saved.is_material
      if not ok then
         error(err, 0)
      end
   end
end

function V241.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v241'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v241_fix SKIPPED (ACE absent)')
      return
   end

   if radiant.util.get_config('v241_fix', true) == true then
      local ok, err = pcall(_install_v241)
      log:always('PATCH v241_fix %s%s',
         ok and 'INSTALLED (appeal catalog lookup reused)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v241_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v248_fix', true) == true then
      local ok, err = pcall(_install_v248)
      log:always('PATCH v248_fix %s%s',
         ok and 'INSTALLED (single unit_info lookup per kill)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v248_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v241_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v241_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v241_nonce', 'none'))
      radiant.set_realtime_timer('v241 cell start', 25000, function()
         local k = { appeal_parity = -1, appeal_branches = -1,
                     kill_payload = -1, kill_fallback = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V241CELL korfel: %s', tostring(errc))
         end
         log:always('V241CELL RESULT nonce=%s schema=1 appeal_parity=%d appeal_branches=%d kill_payload=%d kill_fallback=%d err=%d',
            nonce, k.appeal_parity, k.appeal_branches, k.kill_payload, k.kill_fallback, k.err)
      end)
   end
end

return V241
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cee69cd7
