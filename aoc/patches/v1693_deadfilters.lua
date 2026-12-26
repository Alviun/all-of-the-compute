--[[
   V-1693 Fourteen boxes in the storage filters that nothing could ever pass (gate v1693_fix, default on; kill switch
   mods.aoc.v1693_fix=false; server; MPGate first; ACE only).

   The filter of an input crate, a serving counter or a gear rack is a grid of boxes, and each box is a list of material
   words that an item must have all of (ui/data/input_box_filters.json, gear_rack_*_filters.json; inventory.lua:1079-1190).
   Fourteen boxes show the name and the picture of an item that lacks one of the words: the pelt of rabbit, wolf and bear,
   wild honey, cooking oil, parasol, the vegetable tagine and the veggie stew; on the gear racks the bone mace and axe, the
   three scepters and the iron cleaver. A crate set to one of them stays empty, and nobody is told why.

   Fix: such an item passes its own box. The words of the item are left as they are, since recipes, meals and merchants read
   them: only the item's list of what it passes gets that one box, in a list of its own, and the game's list of what passes
   a box gets the item. A box that some item already
   passes is left alone, so a box that ACE mends itself is not touched.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1693'))
local _installed = false
local _c = { mended = 0, already = 0, absent = 0 }
V.counters = _c

V.BOXES = {
   ['pelt rabbit'] = 'stonehearth:resources:rabbit_pelt',
   ['pelt wolf'] = 'stonehearth:resources:wolf_pelt',
   ['pelt bear'] = 'stonehearth_ace:resources:bear_pelt',
   ['food_container parasol'] = 'stonehearth_ace:food:parasol:parasol_basket',
   ['cooking_ingredient honey_wild'] = 'stonehearth_ace:food:honey:wild',
   ['cooking_oil cooking_ingredient'] = 'stonehearth_ace:food:cooking_oil',
   ['prepared_food vegetable_tagine'] = 'stonehearth:food:vegetable_tagine',
   ['prepared_food veggie_stew'] = 'stonehearth:food:veggie_stew',
   ['stockpile_weapon mace twohanded melee_weapon legendary bone'] = 'stonehearth:weapons:ogos_bone_mace',
   ['stockpile_weapon axe twohanded melee_weapon legendary bone'] = 'stonehearth_ace:weapons:warchiefs_bone_axe',
   ['stockpile_magic_weapon cleric_scepter melee_weapon bronze'] = 'stonehearth_ace:weapons:bronze_scepter',
   ['stockpile_magic_weapon cleric_scepter melee_weapon silver'] = 'stonehearth_ace:weapons:silver_scepter',
   ['stockpile_magic_weapon cleric_scepter melee_weapon gold'] = 'stonehearth_ace:weapons:gold_scepter',
   ['stockpile_weapon sword twohanded melee_weapon iron ea_made'] = 'stonehearth_ace:weapons:ea_iron_cleaver',
}

-- the item's words in a table of its own: the catalog keeps one material object per table, so nobody shares this one
local function give(catalog, data, id)
   local words = data and rawget(data, 'materials')
   if not words or words == '' then return false end
   if radiant.util.is_string(words) then words = radiant.util.split_string(words) end
   local own = {}
   for i, word in ipairs(words) do own[i] = word end
   local material = catalog:get_material_object(own)
   local set, list = {}, {}
   for i, subset in ipairs(rawget(material, 'material_subsets_list')) do list[i] = subset end
   for subset in pairs(rawget(material, 'material_subsets')) do set[subset] = true end
   if not set[id] then
      set[id] = true
      list[#list + 1] = id
   end
   material.material_subsets, material.material_subsets_list = set, list
   rawset(data, 'materials', own)
   return true
end

function V._mend(catalog)
   for box, uri in pairs(V.BOXES) do
      local data = catalog:get_catalog_data(uri)
      if not data then
         _c.absent = _c.absent + 1
      else
         local id = catalog:get_material_object(box):get_id()
         if catalog:get_materials_to_matching_uris()[id] then
            _c.already = _c.already + 1
         elseif give(catalog, data, id) then
            local small = rawget(data, 'iconic_uri')   -- what lies in a storage is the small form
            if small then give(catalog, catalog:get_catalog_data(small), id) end
            -- the game's own list of which items pass a box says the same, as the catalog writes it (small form first):
            -- V-098 rebuilds that list from the items and keeps its hands off when the two differ
            local passes = {}
            if small then passes[small] = true end
            passes[uri] = true
            catalog:get_materials_to_matching_uris()[id] = passes
            _c.mended = _c.mended + 1
         end
      end
   end
   return _c.mended
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1693_fix', true) == false then
      log:always('PATCH v1693_fix SKIPPED (kill switch mods.aoc.v1693_fix=false)')
      return
   end
   if MPGate.latched() then
      log:always('PATCH v1693_fix SKIPPED (multiplayer)')
      return
   end
   if not rawget(_G, 'stonehearth_ace') then
      log:always('PATCH v1693_fix SKIPPED (needs ACE)')
      return
   end
   local ok, err = pcall(V._mend, stonehearth.catalog)
   if ok then pcall(function() require('lib.perf_counters').register('v1693', _c) end) end
   log:always('PATCH v1693_fix %s', ok and string.format('INSTALLED (%d filter boxes that nothing passed; %d pass already, %d items are not in this game)', _c.mended, _c.already, _c.absent)
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4b72f0eb
