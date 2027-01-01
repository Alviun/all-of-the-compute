--[[
   Slips in ACE's gear data, put right in the game's own cached tables before a town is read (server; the client's part
   is the value and the effects an item's tooltip shows; ACE only). Every number is changed only while it is the known
   wrong one, so data another mod or a later ACE has written stays. The tables get their old content back if the session
   opens for others while the fixes are held to one player (MPGate.subscribe).

   V-1746 (v1746_fix, default on; kill switch mods.aoc.v1746_fix=false): Dynasty gear.
     - A knight changes shield only for a higher ilevel. Every Dynasty piece is the ordinary one plus a half, but the
       three heavy shields have the ordinary shields' numbers from before ACE raised those (iron 5.5 against 6.8, steel
       6.5 against 8.9, silver 8.5 against 10.9), so the better shield is left in the stockpile.
     - The two small shields still block with the game's old move: 24 and 40 % once in ten seconds, where ACE's own small
       shields block 50 and 60 % once in four. They get the ordinary shield's move.
     - The repeating crossbow (27) is taken before the simple one (26), with 6.7 damage a second against 10.8. It gets
       25: over the starting bow, under the simple crossbow. Its strength is not changed.

   V-1747 (v1747_fix, default on; kill switch mods.aoc.v1747_fix=false): the small and large antidote and anti-toxin are
   drunk at any effect of their category, but cure only the ones their own effect lists ("disallowed_buffs"). A small
   antidote is spent on a strong poison and does nothing. Each is now drunk at what it cures; the strong potions, which
   cure the whole category, are left alone.

   V-1748 (v1748_fix, default on; kill switch mods.aoc.v1748_fix=false): clothes against the weather.
     - Clothes for one season are worth less in the others, but two hats that others compete with are not: the scarecrow
       hat (sun, 4) keeps the winter hoods (4) off, and the holiday hat (cold, 5) keeps the summer hat (1) off. Out of season they are now worth
       1.5 and 0.5: the right hat wins, and they stay on when there is none.
     - Rayya's Children's seven metal torsos protect from the heat, as the Northern Alliance's nine do from the cold, but
       their padded and leather vests were left out. A vest already worn in a loaded town gets it once after the load.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1746'))
local _installed = false
local _c = { worn = 0, returned = 0, undone = 0, faults = 0 }
V.counters = _c

local PIECE, DEFENSE = 'stonehearth:equipment_piece', 'stonehearth:combat:melee_defenses'
V.HEAT = 'stonehearth_ace:buffs:weather:hot_resist'
-- piece = { the known wrong ilevel, the right one }
V.ILEVELS = {
   ['stonehearth_ace:armor:dy_iron_shield'] = { 5.5, 7.3 },
   ['stonehearth_ace:armor:dy_steel_shield'] = { 6.5, 9.4 },
   ['stonehearth_ace:armor:dy_silver_shield'] = { 8.5, 11.4 },
   ['stonehearth_ace:weapons:ea_crossbow'] = { 27, 25 },
}
-- shield = the ordinary shield whose move it gets
V.BLOCKS = {
   ['stonehearth_ace:armor:ea_light_iron_shield'] = 'stonehearth_ace:armor:light_iron_shield',
   ['stonehearth_ace:armor:ea_light_steel_shield'] = 'stonehearth_ace:armor:light_steel_shield',
}
V.POTIONS = {
   'stonehearth_ace:consumables:potion:antidote:small', 'stonehearth_ace:consumables:potion:antidote:large',
   'stonehearth_ace:consumables:potion:anti_toxin:small', 'stonehearth_ace:consumables:potion:anti_toxin:large',
}
-- hat = { its ilevel, the season it is not made for, what it is worth less then }
V.HATS = {
   ['stonehearth_ace:field_work:outfit:candledark_scarecrow_hat'] = { 4, 'winter', -2.5 },
   ['stonehearth_ace:worker:holiday_hat'] = { 5, 'summer', -4.5 },
}
V.VESTS = { ['stonehearth_ace:armor:rc_cloth_padded_vest'] = true, ['stonehearth_ace:armor:rc_leather_vest'] = true }

local function load_json(uri) return radiant.resources.load_json(uri, true, false) end
local function piece_of(uri)
   local json = load_json(uri)
   return json and json.components and json.components[PIECE]
end
local function data_of(uri)
   local json = load_json(uri)
   return json and json.entity_data
end

local function set(undo, t, key, value)
   local old = t[key]
   undo[#undo + 1] = function() t[key] = old end
   t[key] = value
end

-- each part changes what is still wrong, notes how to change it back and answers how many places that was
function V._gear(undo)
   local n = 0
   for uri, level in pairs(V.ILEVELS) do
      local piece = piece_of(uri)
      if piece and piece.ilevel == level[1] then
         set(undo, piece, 'ilevel', level[2])
         n = n + 1
      end
   end
   for uri, ordinary in pairs(V.BLOCKS) do
      local data, model = data_of(uri), data_of(ordinary)
      local old, new = data and data[DEFENSE], model and model[DEFENSE]
      if old and new and #old == 1 and old[1].name == 'simple_shield_block' and old[1].cooldown == 10000
         and #new == 1 and new[1].name == 'ace_simple_shield_block' then
         set(undo, data, DEFENSE, { radiant.shallow_copy(new[1]) })
         n = n + 1
      end
   end
   return n
end

-- what a potion's own effects take away; nil when one of them takes a whole category
local function cures(consumable)
   local list = {}
   for effect in pairs(consumable.applies_effects or {}) do
      local buff = load_json(effect)
      if buff and buff.disallowed_categories then return nil end
      for _, uri in ipairs(buff and buff.disallowed_buffs or {}) do list[#list + 1] = uri end
   end
   return list[1] and list
end

function V._potions(undo)
   local n = 0
   for _, uri in ipairs(V.POTIONS) do
      local data = data_of(uri)
      local consumable = data and data['stonehearth:consumable']
      local use = consumable and consumable.use_condition
      local list = use and use.type == 'and' and cures(consumable)
      if list then
         for i, condition in ipairs(use.conditions) do
            if condition.type == 'stonehearth:buffs' and condition.buff_category and condition.has_buff then
               local any = {}
               for k, buff in ipairs(list) do any[k] = { type = 'stonehearth:buffs', buff_uri = buff, has_buff = true } end
               set(undo, use.conditions, i, { type = 'or', conditions = any })
               n = n + 1
            end
         end
      end
   end
   return n
end

local function with_heat(list)
   local out = {}
   for i, uri in ipairs(list or {}) do
      if uri == V.HEAT then return nil end
      out[i] = uri
   end
   out[#out + 1] = V.HEAT
   return out
end

function V._clothes(undo)
   local n = 0
   for uri, hat in pairs(V.HATS) do
      local piece = piece_of(uri)
      if piece and piece.ilevel == hat[1] and piece.conditional_values == nil then
         set(undo, piece, 'conditional_values', { season = { [hat[2]] = hat[3] } })
         n = n + 1
      end
   end
   for uri in pairs(V.VESTS) do
      local piece = piece_of(uri)
      local list = piece and with_heat(piece.injected_buffs)
      if list then
         set(undo, piece, 'injected_buffs', list)
         n = n + 1
      end
   end
   return n
end

-- the vests worn when a town is read: V-532 offers what a worn piece has and its wearer lacks, and notes it on the piece.
-- With the fix off the ones it noted are taken back, or they would stay for good.
function V._worn(on)
   local V532 = require 'patches.v532_hatbuffs'
   for _, pop in pairs(stonehearth.population:get_non_npc_populations()) do
      for _, citizen in pop:get_citizens():each() do
         local equipment = citizen and citizen:is_valid() and citizen:get_component('stonehearth:equipment')
         local vest = equipment and equipment:get_item_in_slot('torso')
         if vest and vest:is_valid() and V.VESTS[vest:get_uri()] then
            local before = V532._refs(citizen, V.HEAT)
            if on and before == 0 and V532.on then
               V532._reoffer(citizen)
               if V532._refs(citizen, V.HEAT) > 0 then _c.worn = _c.worn + 1 end
            elseif not on and before > 0 then
               local piece = vest:get_component(PIECE)
               local mine = piece and piece._sv._aoc_v532
               if type(mine) == 'table' and mine[V.HEAT] then
                  radiant.entities.remove_buff(citizen, V.HEAT, false)
                  mine[V.HEAT] = nil
                  piece.__saved_variables:mark_changed()
                  _c.returned = _c.returned + 1
               end
            end
         end
      end
   end
end

local function worn(on)
   local ok, err = pcall(V._worn, on)
   if not ok then
      _c.faults = _c.faults + 1
      log:always('V1748 worn vests: %s', tostring(err))
   elseif _c.worn + _c.returned > 0 then
      log:always('V1748 DELIVERED #1 vests already worn: %d now protect from the heat, %d no longer', _c.worn, _c.returned)
   end
end

V.PARTS = {
   { key = 'v1746_fix', fn = '_gear', text = 'Dynasty shields and the repeating crossbow: %d of 6 numbers corrected' },
   { key = 'v1747_fix', fn = '_potions', text = '%d of 4 potions are drunk only at what they cure' },
   { key = 'v1748_fix', fn = '_clothes', text = '%d of 4 hats and vests follow the weather' },
}

local function enabled(key) return radiant.util.get_config(key, true) ~= false end

local function install_server()
   for _, part in ipairs(V.PARTS) do
      local key, undo = part.key, {}
      local function revert()
         for i = #undo, 1, -1 do undo[i]() end
         undo = {}
      end
      if not enabled(key) then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', key, key)
      else
         local ok, n = pcall(V[part.fn], undo)
         if not ok then revert() end
         log:always('PATCH %s %s', key, not ok and 'SKIPPED err=' .. tostring(n)
            or n == 0 and 'SKIPPED (the data is written in another way)' or 'INSTALLED (' .. string.format(part.text, n) .. ')')
         if ok and n > 0 then
            MPGate.subscribe(key, function()
               if key == 'v1748_fix' then worn(false) end
               revert()
               _c.undone = _c.undone + 1
            end)
         end
      end
   end
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function() worn(enabled('v1748_fix') and not MPGate.latched()) end)
   pcall(function() require('lib.perf_counters').register('v1746', _c) end)
end

-- the tooltip's own copies: an item and its small carried form each have one
function V._catalog(catalog)
   local n = 0
   local function each(uri, fn)
      local entry = catalog[uri]
      for _, e in pairs({ entry, entry and entry.iconic_uri and catalog[entry.iconic_uri] }) do
         if fn(e) then n = n + 1 end
      end
   end
   if enabled('v1746_fix') then
      for uri, level in pairs(V.ILEVELS) do
         each(uri, function(e)
            if e.equipment_ilevel ~= level[1] then return false end
            e.equipment_ilevel = level[2]
            return true
         end)
      end
   end
   if enabled('v1748_fix') then
      local buff = assert(load_json(V.HEAT), 'no ' .. V.HEAT)
      for uri in pairs(V.VESTS) do
         each(uri, function(e)
            local list = {}
            for _, b in ipairs(e.injected_buffs or {}) do
               if b.uri == V.HEAT then return false end
               list[#list + 1] = b
            end
            list[#list + 1] = { uri = V.HEAT, axis = buff.axis, display_name = buff.display_name, description = buff.description,
               icon = buff.icon, stacks = 1, cooldown_buff = buff.cooldown_buff, invisible_to_player = buff.invisible_to_player,
               invisible_on_crafting = buff.invisible_on_crafting }
            e.injected_buffs = list
            return true
         end)
      end
   end
   return n
end

local function install_client()
   if not enabled('v1746_fix') and not enabled('v1748_fix') then
      log:always('PATCH v1746_client SKIPPED (kill switches mods.aoc.v1746_fix=false and v1748_fix=false)')
      return
   end
   local ok, r = pcall(function() return V._catalog(assert(stonehearth.catalog_client._sv.catalog, 'no catalog')) end)
   log:always('PATCH v1746_client %s', ok and string.format('INSTALLED (%d tooltips show the corrected gear)', r) or 'SKIPPED err=' .. tostring(r))
end

function V.install(ctx)
   if _installed then return end
   _installed = true
   if ctx == 'server' then return install_server() end
   install_client()
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 469c019e
